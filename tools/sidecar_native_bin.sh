# Arr owns permanent expiry. Keep durable intents and private pre-handoff files
# outside the native bin so native cleanup cannot remove an incomplete move.
native_bin_policy() {
    local app="$1" base="$2" key="$3" container="$4" config native mapped root days api_root endpoint http verified=false
    config=$(mktemp "$RUNTIME_DIR/.native-bin.XXXXXX") || return 1
    api_root=$(mc_arr_contract_root "$app" "$base" "$key") || { rm -f "$config";return 1; }
    # Sonarr v5 advertises its media API while shared configuration can still
    # live at v3. Only an exact 404 permits this read-only compatibility route.
    for endpoint in "${api_root%/}/config/mediamanagement" "${base%/}/api/v3/config/mediamanagement";do
        http=$(curl --silent --show-error --connect-timeout "$HTTP_CONNECT_TIMEOUT" --max-time "$HTTP_MAX_TIME" \
          --max-filesize 1048576 -H "X-Api-Key: $key" -o "$config" -w '%{http_code}' "$endpoint") || break
        [[ "$http" != 404 ]] || continue
        if [[ "$http" == 200 ]] && jq -e \
          '(.recycleBin|type=="string" and startswith("/") and (test("[\\r\\n]")|not)) and
           (.recycleBinCleanupDays|type=="number" and .>0 and .==floor)' "$config" >/dev/null;then verified=true;fi
        break
    done
    [[ "$verified" == true ]] || { rm -f "$config";return 1; }
    native=$(jq -r .recycleBin "$config");days=$(jq -r .recycleBinCleanupDays "$config");rm -f "$config"
    mapped=$(pd_query arr "$container" "$(jq -nc --arg path "$native" '[{id:0,path:$path}]')") || return 1
    root=$(jq -er '.roots|select(length==1)|.[0].host' <<<"$mapped") || return 1
    [[ "$root" == /*/*/* && "$root" != *$'\n'* && "$root" != *$'\r'* &&
       "$root" != */../* && "$root" != */.. && ! -L "$root" ]] || return 1
    root=$(realpath -m -- "$root") || return 1
    mc_native_roots_safe "$root" || return 1
    jq -nc --arg app "$app" --arg native "$native" --arg root "$root" --argjson days "$days" \
      '{application:$app,nativePath:$native,hostRoot:$root,retentionDays:$days}'
}
native_bin_ready() {
    local now=$(date +%s) sonarr radarr active media stage
    case "$APP_CONTEXT" in SONARR|RADARR) ;; *) return 1;;esac
    if [[ "${NATIVE_BIN_APP:-}" == "$APP_CONTEXT" && -n "${SIDECAR_BIN_ROOT:-}" ]] &&
       ((now-${NATIVE_BIN_CHECKED_AT:-0}<60));then return 0;fi
    sonarr=$(native_bin_policy Sonarr "$SONARR_URL" "$SONARR_API_KEY" "${SONARR_CONTAINER:-sonarr}") &&
    radarr=$(native_bin_policy Radarr "$RADARR_URL" "$RADARR_API_KEY" "${RADARR_CONTAINER:-radarr}") || {
        log ERROR 'Native Arr recycle-bin mapping or positive retention unverified; sidecar handoff deferred';return 1;
    }
    if ! jq -en --argjson s "$sonarr" --argjson r "$radarr" '
      $s.hostRoot!=$r.hostRoot and
      ($s.hostRoot|startswith($r.hostRoot+"/")|not) and
      ($r.hostRoot|startswith($s.hostRoot+"/")|not)' >/dev/null;then
        log ERROR 'Sonarr and Radarr recycle bins overlap; independent native retention cannot be verified';return 1
    fi
    active=$radarr;media="$MOVIES_ROOT"
    if [[ "$APP_CONTEXT" == SONARR ]];then active=$sonarr;media="$SERIES_ROOT";fi
    # Stage alongside the library share, outside both application-owned bins.
    # App names isolate identical payload IDs across the two workflows.
    stage=$(realpath -m -- "${media%/*}/.sidecar_handoff/${APP_CONTEXT,,}") || return 1
    mc_native_roots_safe "$stage" || return 1
    if ! jq -en --arg stage "$stage" --argjson s "$sonarr" --argjson r "$radarr" '
      all([$s.hostRoot,$r.hostRoot][]; . as $root |
        $stage!=$root and ($stage|startswith($root+"/")|not) and ($root|startswith($stage+"/")|not))' >/dev/null;then return 1;fi
    SIDECAR_BIN_ROOT=$(jq -r .hostRoot <<<"$active");NATIVE_BIN_DAYS=$(jq -r .retentionDays <<<"$active")
    SIDECAR_STAGE_ROOT=$stage
    NATIVE_BIN_APP=$APP_CONTEXT;NATIVE_BIN_CHECKED_AT=$now
    log INFO "$APP_CONTEXT native recycle bin verified: $SIDECAR_BIN_ROOT; retention=$NATIVE_BIN_DAYS day(s)."
}
sidecar_stage_path() {
    [[ "$1" =~ ^[a-f0-9]{64}$ && -n "${SIDECAR_STAGE_ROOT:-}" ]] || return 1
    printf '%s/%s.payload\n' "$SIDECAR_STAGE_ROOT" "$1"
}
sidecar_publish_staged() {
    local id=$1 destination=$2 digest=$3 stage now chosen
    native_bin_ready || return 1
    stage=$(sidecar_stage_path "$id") || return 1
    SIDECAR_PUBLISHED_PATH=''
    [[ -f "$stage" && ! -L "$stage" ]] || return 1
    [[ $(sha256sum -- "$stage" | cut -d ' ' -f1) == "$digest" ]] || return 1
    native_bin_ready || return 1
    chosen=$(sidecar_bin_destination "$destination") || return 1
    if [[ "$chosen" != "$destination" ]];then
        sidecar_retarget_intent "$id" "$destination" "$chosen" || return 1
        destination=$chosen
    fi
    now=$(date +%s)
    touch -m -d "@$now" -- "$stage" && [[ $(stat -c %Y -- "$stage") == "$now" ]] || return 1
    ops_flush_file "$stage" || return 1
    mkdir -p -- "${destination%/*}" || return 1
    mv -T --no-clobber -- "$stage" "$destination" || return 1
    [[ ! -e "$stage" && -f "$destination" && ! -L "$destination" ]] || return 1
    normalize_quarantine_permissions "$destination" || return 1
    [[ $(stat -c %Y -- "$destination") == "$now" && $(sha256sum -- "$destination"|cut -d ' ' -f1) == "$digest" ]] || return 1
    ops_flush_file "$destination" && sync -- "${stage%/*}" "${destination%/*}" || return 1
    SIDECAR_PUBLISHED_PATH=$destination
}
sidecar_native_handoff() {
    local id=$1 source=$2 destination=$3 digest=$4 stage root
    native_bin_ready || return 1
    sidecar_bin_destination "$destination" >/dev/null || return 1
    stage=$(sidecar_stage_path "$id") || return 1;root=${stage%/*}
    [[ ! -L "$root" && ! -e "$stage" && ! -L "$stage" ]] || return 1
    mkdir -m 700 -p -- "$root" || return 1
    [[ $(realpath -m "$root") == "$root" && $(stat -c %u "$root") == "$(id -u)" && $(stat -c %a "$root") == 700 ]] || return 1
    mv -T --no-clobber -- "$source" "$stage" || return 1
    [[ ! -e "$source" && ! -L "$source" ]] || return 1
    sidecar_publish_staged "$id" "$destination" "$digest"
}

# Preserve existing native-bin content. Match Arr's _2, _3 naming only when
# needed; directory hierarchy still identifies the original media title.
sidecar_bin_destination() {
    local base=$1 root parent name stem extension='' candidate index
    root=$(realpath -m "$SIDECAR_BIN_ROOT") || return 1
    [[ "$base" == "$root"/* && $(realpath -m "$base") == "$base" && "$base" != *'/../'* ]] || return 1
    parent=${base%/*};name=${base##*/};stem=$name
    if [[ "$name" == *.* && "$name" != .* ]];then stem=${name%.*};extension=.${name##*.};fi
    candidate=$base
    for ((index=1;index<=1000;index++));do
        [[ ! -e "$candidate" && ! -L "$candidate" ]] && { printf '%s\n' "$candidate";return 0; }
        candidate="$parent/${stem}_$((index+1))$extension"
    done
    return 1
}
sidecar_retarget_intent() {
    local id=$1 old=$2 new=$3 tmp
    [[ -f "$PENDING_ACTIONS_FILE" && ! -L "$PENDING_ACTIONS_FILE" ]] || return 1
    tmp=$(mktemp "$RUNTIME_DIR/.sidecar-retarget.XXXXXX") || return 1
    if ! jq -e --arg id "$id" --arg old "$old" --arg new "$new" --argjson at "$(date +%s)" '
      select(.actions[$id].kind=="sidecar" and .actions[$id].destination==$old) |
      .actions[$id].previousDestinations=(((.actions[$id].previousDestinations // [])+[$old])|.[-4:]) |
      .actions[$id].destination=$new | .actions[$id].destinationReassignedAt=$at' "$PENDING_ACTIONS_FILE" >"$tmp" ||
      ! ops_publish_checkpoint "$tmp" "$PENDING_ACTIONS_FILE";then rm -f "$tmp";return 1;fi
}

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
# Public directories/files are born with the configured owner's primary group.
# No root mkdir/move fallback: interruption must not leave root-owned bin paths.
sidecar_as_owner() {
    local uid gid
    uid=$(id -u "$QUARANTINE_OWNER") && gid=$(id -g "$QUARANTINE_OWNER") || return 1
    if [[ $(id -u):$(id -g) == "$uid:$gid" ]];then "$@"
    elif ((EUID==0)) && command -v setpriv >/dev/null;then
        setpriv --reuid="$uid" --regid="$gid" --clear-groups -- "$@"
    else log ERROR 'Sidecar owner execution unavailable; handoff retained without root-created bin paths';return 1;fi
}
sidecar_directory_permissions() {
    local path=$1 mode=$2 uid gid
    [[ -d "$path" && ! -L "$path" && $(realpath -e -- "$path") == "$path" ]] || return 1
    uid=$(id -u "$QUARANTINE_OWNER") && gid=$(id -g "$QUARANTINE_OWNER") || return 1
    [[ $(stat -c '%u:%g' -- "$path") == "$uid:$gid" ]] || chown -- "$uid:$gid" "$path" || return 1
    [[ $(stat -c %a -- "$path") == "${mode#0}" ]] || chmod -- "$mode" "$path" || return 1
}
sidecar_prepare_bin_parent() {
    local target=$1 root parent current part
    root=$(realpath -m -- "$SIDECAR_BIN_ROOT") || return 1;parent=${target%/*}
    [[ -d "$root" && ! -L "$root" && "$root" == "$SIDECAR_BIN_ROOT" && "$target" == "$root"/* && $(realpath -m -- "$target") == "$target" ]] || return 1
    sidecar_directory_permissions "$root" "$QUARANTINE_DIRECTORY_MODE" || return 1
    current=$root
    while [[ "$current" != "$parent" ]];do
        part=${parent#"$current/"};part=${part%%/*}
        [[ -n "$part" && "$part" != . && "$part" != .. && "$parent" == "$current"/* ]] || return 1
        current="$current/$part"
        if [[ ! -e "$current" && ! -L "$current" ]];then
            sidecar_as_owner mkdir -m "$QUARANTINE_DIRECTORY_MODE" -- "$current" || return 1
        fi
        sidecar_directory_permissions "$current" "$QUARANTINE_DIRECTORY_MODE" || return 1
    done
}
sidecar_prepare_stage() {
    local parent=${SIDECAR_STAGE_ROOT%/*} path
    [[ "$SIDECAR_STAGE_ROOT" == /* && "$SIDECAR_STAGE_ROOT" == "$(realpath -m -- "$SIDECAR_STAGE_ROOT")" && "${parent##*/}" == .sidecar_handoff ]] || return 1
    # App-private 0700 staging remains outside native expiry. Legacy root-owned
    # staging is adapted only along this verified two-directory chain.
    for path in "$parent" "$SIDECAR_STAGE_ROOT";do
        if [[ ! -e "$path" && ! -L "$path" ]];then sidecar_as_owner mkdir -m 0700 -- "$path" || return 1;fi
        sidecar_directory_permissions "$path" 0700 || return 1
    done
}
sidecar_file_permissions() {
    local path=$1 uid gid
    [[ -f "$path" && ! -L "$path" && $(stat -c %h -- "$path") == 1 ]] || return 1
    uid=$(id -u "$QUARANTINE_OWNER") && gid=$(id -g "$QUARANTINE_OWNER") || return 1
    [[ $(stat -c '%u:%g' -- "$path") == "$uid:$gid" ]] || chown -- "$uid:$gid" "$path" || return 1
    [[ $(stat -c %a -- "$path") == "${QUARANTINE_FILE_MODE#0}" ]] || chmod -- "$QUARANTINE_FILE_MODE" "$path" || return 1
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
    [[ -f "$stage" && ! -L "$stage" && $(stat -c %h -- "$stage") == 1 ]] || return 1
    [[ $(sha256sum -- "$stage" | cut -d ' ' -f1) == "$digest" ]] || return 1
    native_bin_ready || return 1
    chosen=$(sidecar_bin_destination "$destination") || return 1
    if [[ "$chosen" != "$destination" ]];then
        sidecar_retarget_intent "$id" "$destination" "$chosen" || return 1
        destination=$chosen
    fi
    sidecar_prepare_stage && sidecar_file_permissions "$stage" && sidecar_prepare_bin_parent "$destination" || return 1
    now=$(date +%s)
    touch -m -d "@$now" -- "$stage" && [[ $(stat -c %Y -- "$stage") == "$now" ]] || return 1
    ops_flush_file "$stage" || return 1
    sidecar_as_owner mv -T --no-clobber -- "$stage" "$destination" || return 1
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
    [[ ! -L "$root" && ! -e "$stage" && ! -L "$stage" && -f "$source" && ! -L "$source" && $(stat -c %h -- "$source") == 1 ]] || return 1
    sidecar_prepare_stage || return 1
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

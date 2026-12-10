# Arr owns permanent expiry. Keep durable intents and private pre-handoff files
# outside the native bin so native cleanup cannot remove an incomplete move.
native_bin_ready() {
    local now=$(date +%s) config native mapped app container root
    if [[ "${NATIVE_BIN_APP:-}" == "$APP_CONTEXT" ]] && ((now-${NATIVE_BIN_CHECKED_AT:-0}<60));then return 0;fi
    config=$(mktemp "$RUNTIME_DIR/.native-bin.XXXXXX") || return 1
    if ! curl --silent --show-error --fail --connect-timeout "$HTTP_CONNECT_TIMEOUT" --max-time "$HTTP_MAX_TIME" \
      -H "X-Api-Key: $ARR_API_KEY" "${ARR_URL%/}/api/v3/config/mediamanagement" -o "$config" ||
      ! jq -e '(.recycleBin|type=="string" and startswith("/")) and (.recycleBinCleanupDays|type=="number" and .>0)' "$config" >/dev/null;then
      rm -f "$config";log ERROR 'Native Arr recycle-bin configuration/retention unverified; sidecar handoff deferred';return 1
    fi
    native=$(jq -r .recycleBin "$config");NATIVE_BIN_DAYS=$(jq -r .recycleBinCleanupDays "$config");rm -f "$config"
    app=Radarr;container=${RADARR_CONTAINER:-radarr};[[ "$APP_CONTEXT" != SONARR ]] || { app=Sonarr;container=${SONARR_CONTAINER:-sonarr}; }
    mapped=$(pd_query arr "$container" "$(jq -nc --arg path "$native" '[{id:0,path:$path}]')") || return 1
    root=$(jq -er '.roots|select(length==1)|.[0].host' <<<"$mapped") || return 1
    [[ $(realpath -m "$root") == "$(realpath -m "$SIDECAR_BIN_ROOT")" ]] || { log ERROR 'Native Arr recycle bin differs from the configured sidecar destination; no sidecar moved';return 1; }
    NATIVE_BIN_APP=$APP_CONTEXT;NATIVE_BIN_CHECKED_AT=$now
}
sidecar_stage_path() {
    [[ "$1" =~ ^[a-f0-9]{64}$ ]] || return 1
    printf '%s/.sidecar_handoff/%s.payload\n' "${SIDECAR_BIN_ROOT%/*}" "$1"
}
sidecar_publish_staged() {
    local id=$1 destination=$2 digest=$3 stage now
    stage=$(sidecar_stage_path "$id") || return 1
    [[ -f "$stage" && ! -L "$stage" && ! -e "$destination" && ! -L "$destination" ]] || return 1
    [[ $(sha256sum -- "$stage" | cut -d ' ' -f1) == "$digest" ]] || return 1
    native_bin_ready || return 1
    now=$(date +%s)
    touch -m -d "@$now" -- "$stage" && [[ $(stat -c %Y -- "$stage") == "$now" ]] || return 1
    ops_flush_file "$stage" || return 1
    mkdir -p -- "${destination%/*}" || return 1
    mv -T --no-clobber -- "$stage" "$destination" || return 1
    [[ ! -e "$stage" && -f "$destination" && ! -L "$destination" ]] || return 1
    normalize_quarantine_permissions "$destination" || return 1
    [[ $(stat -c %Y -- "$destination") == "$now" && $(sha256sum -- "$destination"|cut -d ' ' -f1) == "$digest" ]] || return 1
    ops_flush_file "$destination" && sync -- "${stage%/*}" "${destination%/*}"
}
sidecar_native_handoff() {
    local id=$1 source=$2 destination=$3 digest=$4 stage root
    native_bin_ready || return 1
    stage=$(sidecar_stage_path "$id") || return 1;root=${stage%/*}
    [[ ! -L "$root" && ! -e "$stage" && ! -L "$stage" ]] || return 1
    mkdir -m 700 -p -- "$root" || return 1
    [[ $(realpath -m "$root") == "$root" && $(stat -c %u "$root") == "$(id -u)" && $(stat -c %a "$root") == 700 ]] || return 1
    mv -T --no-clobber -- "$source" "$stage" || return 1
    [[ ! -e "$source" && ! -L "$source" ]] || return 1
    sidecar_publish_staged "$id" "$destination" "$digest"
}

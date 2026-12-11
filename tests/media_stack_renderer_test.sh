#!/usr/bin/env bash
# Synthetic workers only: no production Docker, updates, state or notification.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d /tmp/stack-renderer.XXXXXX);fixture=$(realpath "$fixture")
trap 'rm -rf -- "$fixture"' EXIT
export repo fixture
bash <<'REPORT'
set -euo pipefail
source "$repo/user_script/media_stack_report.sh"
KOMETA_CONTAINER=kometa;REPORT_FALLBACK_CONTAINER=imagemaid
STATE_DIR="$fixture/state";STACK_REPORT_RENDERER_LOCK_DIR="$fixture/renderers";mkdir -p "$STATE_DIR"
log(){ printf '%s\n' "$*" >>"$fixture/log"; }
app_update_requested(){ [[ "${handoff:-false}" == true && "$1" == report-renderer:kometa ]]; }
timeout(){ [[ ${1:-} != --kill-after=* ]] || shift;shift;"$@"; }
docker(){
    local renderer=$3
    cat >/dev/null # consume the framed stdin, as the real Python worker does
    printf '%s\n' "$renderer" >>"$fixture/calls"
    # This is the same shared lease the updater must acquire before stopping it.
    if flock -s -n "$STACK_REPORT_RENDERER_LOCK_DIR/$renderer.lock" -c true;then
        echo 'Renderer did not hold its coordination lease' >&2;return 99
    fi
    if [[ "$renderer" == kometa ]];then
        [[ "${failure:-none}" != transport ]] || return 125
        if [[ "${failure:-none}" == invalid ]];then printf 'invalid';return 0;fi
    fi
    [[ "${failure:-none}" != both ]] || return 125
    jq -n --arg renderer "${@: -1}" '{state:{schema:1},body:$renderer}'
}
program='import json,sys;json.dump({"state":{"schema":1},"body":sys.argv[8]},sys.stdout)'
printf '{}' >"$fixture/input"
stack_report_render "$program" 100 "$fixture/input" "$fixture/result" true
[[ "$STACK_REPORT_RENDERER" == kometa ]]
jq -e '.body=="kometa"' "$fixture/result" >/dev/null
# Execute a renderer larger than Linux MAX_ARG_STRLEN through the real bootstrap.
original_docker=$(declare -f docker)
docker(){ shift 3; "$@"; }
large=$(printf '%140000s' '' | tr ' ' '#')$'\n'
large+="$program"
stack_report_render "$large" 100 "$fixture/input" "$fixture/result" true
jq -e '.body=="kometa"' "$fixture/result" >/dev/null
eval "$original_docker"
failure=transport
stack_report_render "$program" 100 "$fixture/input" "$fixture/result" true
[[ "$STACK_REPORT_RENDERER" == imagemaid ]]
jq -e '.body=="imagemaid"' "$fixture/result" >/dev/null
failure=invalid
stack_report_render "$program" 100 "$fixture/input" "$fixture/result" true
jq -e '.body=="imagemaid"' "$fixture/result" >/dev/null
handoff=true;failure=none
stack_report_render "$program" 100 "$fixture/input" "$fixture/result" true
[[ "$STACK_REPORT_RENDERER" == imagemaid ]]
handoff=false
exec {updater}>"$STACK_REPORT_RENDERER_LOCK_DIR/kometa.lock";flock -s -n "$updater"
stack_report_render "$program" 100 "$fixture/input" "$fixture/result" true
[[ "$STACK_REPORT_RENDERER" == imagemaid ]]
exec {updater}>&-
before=$(sha256sum "$fixture/result");failure=both
if stack_report_render "$program" 100 "$fixture/input" "$fixture/result" true;then exit 1;fi
[[ "$before" == "$(sha256sum "$fixture/result")" ]]
for name in kometa imagemaid;do flock -s -n "$STACK_REPORT_RENDERER_LOCK_DIR/$name.lock" -c true;done
REPORT
bash <<'UPDATER'
set -euo pipefail
source "$repo/user_script/system_update_coordinator.sh"
STACK_REPORT_RENDERER_LOCK_DIR="$fixture/renderers"
target_coordination docker kometa kometateam/kometa
[[ "${COORD_LOCKS[*]}" == "$fixture/renderers/kometa.lock" && "$COORD_EXCLUSIVE" == false ]]
jq -e 'index("report-renderer:kometa")!=null' <<<"$COORD_SCOPES" >/dev/null
target_coordination docker metafusion ghcr.io/ray-cys/metafusion
[[ ${#COORD_LOCKS[@]} == 0 && "$COORD_SCOPES" == '[]' ]]
target_coordination docker plex-media plex
[[ "${COORD_LOCKS[*]}" == /run/media_plex_dbrepair.lock ]]
UPDATER
printf 'Primary/fallback rendering, invalid renderer output, update handoff, mutual renderer leases and independent app-update guards passed\n'

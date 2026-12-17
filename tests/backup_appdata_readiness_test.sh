#!/bin/bash
# Fixture Docker/readiness only. No containers, archive payloads or email touched.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d /tmp/appdata-readiness.XXXXXX)
trap 'rm -rf "$work"' EXIT
export DOCKER_MAINTENANCE_DIR="$work/maintenance" ARR_BACKUP_GATE="$work/arr.lock" ARR_BACKUP_GRACE="$work/grace" STATE_EXPORT_LOCK="$work/export.lock" APP_UPDATE_REQUEST_DIR="$work/requests"
export SYSTEM_DYNAMIC_TIMING_ROOT="$work/timing" USER_SCRIPT_DISCOVERY_CACHE_ENABLE=0
source "$root/user_script/backup_cache_appdata.sh"
mkdir -p "$DOCKER_MAINTENANCE_DIR"
log(){ printf '%s | %s | %s\n' "$1" "$2" "$3" >> "$work/log"; }
MOCK_RUNNING=false;MOCK_START=true
TARGET_CONTAINERS=(bazarr)
APP_CONTAINERS[bazarr]=bazarr
CONTAINER_PENDING_APPS[bazarr]=1
CONTAINER_STOPPED[bazarr]=true
CONTAINER_STOP_STARTED[bazarr]=$(date +%s)
docker(){
 case "$1" in
  start) printf 'start\n' >> "$work/starts";[[ "$MOCK_START" != true ]] || MOCK_RUNNING=true;;
  inspect) if [[ ${2:-} == -f ]];then printf '%s\n' "$MOCK_RUNNING";else printf '[{"Name":"/bazarr","Config":{"Image":"linuxserver/bazarr"},"State":{"Running":%s}}]\n' "$MOCK_RUNNING";fi;;
  *) printf 'Unexpected Docker command\n' >&2;return 1;;
 esac
}
# Production timeouts launch executable Docker, not the shell fixture. Route
# bounded fixture calls to the mock so CI never depends on a real daemon.
timeout(){ [[ ${1:-} != --kill-after=* ]] || shift;shift;"$@"; }
# Drive the timeout deterministically: a one-second wall-clock allowance can
# expire before the first probe when profiling crosses a second boundary.
MOCK_EPOCH=$(command date +%s)
date(){ if [[ "$*" == +%s ]];then printf '%s\n' "$MOCK_EPOCH";else command date "$@";fi; }
sleep(){ MOCK_EPOCH=$((MOCK_EPOCH+${1:-1})); }
DOCKER_WATCHDOG_SCRIPT="$work/provider.sh"
printf '#!/bin/bash\ncat "%s/readiness.json"\n' "$work" > "$DOCKER_WATCHDOG_SCRIPT"
APPDATA_READINESS_WAIT_SECONDS=1
printf '{"schema":1,"ready":false,"classification":"transport","detail":"Backend startup timeout"}\n' > "$work/readiness.json"
complete_container_scope_for_app bazarr
[[ "${CONTAINER_STOPPED[bazarr]}" == false && "$CONTAINERS_NEED_RESTART" == false ]]
[[ "${CONTAINER_READINESS_PENDING[bazarr]}" == 'transport: Backend startup timeout' ]]
[[ $(wc -l < "$work/starts") -eq 1 ]]
# Backend still pending: valid archives may finalize, but warning stays visible.
recheck_application_readiness
[[ -n "${CONTAINER_READINESS_PENDING[bazarr]}" && "$RESTART_FAILED" -eq 0 ]]
# Native startup later succeeds without issuing a second Docker start/restart.
printf '{"schema":1,"ready":true,"classification":"ready","detail":"Backend operational"}\n' > "$work/readiness.json"
recheck_application_readiness
[[ ${#CONTAINER_READINESS_PENDING[@]} -eq 0 && -n "${CONTAINER_READINESS_RECOVERED[bazarr]}" ]]
[[ $(wc -l < "$work/starts") -eq 1 ]]
# A genuinely stopped container still fails recovery and preserves restart intent.
CONTAINER_STOPPED[bazarr]=true;MOCK_START=false;MOCK_RUNNING=false
if start_container_with_retry bazarr;then echo 'Stopped container was accepted';exit 1;fi
[[ "${CONTAINER_STOPPED[bazarr]}" == true ]]
CONTAINER_READINESS_PENDING[bazarr]='Backend unavailable'
if recheck_application_readiness;then echo 'Final stopped state was accepted';exit 1;fi
[[ "$RESTART_FAILED" -gt 0 ]]
printf '[PASS] Delayed backend readiness preserves backup progress, records/rechecks warning and recovery, avoids extra restarts; real stopped containers remain failures\n'

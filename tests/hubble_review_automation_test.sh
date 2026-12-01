#!/bin/bash
# Isolated contract checks; no actual services, media mutations or notifications.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
export repo f
bash <<'INTEGRITY'
set -euo pipefail
source "$repo/user_script/media_integrity_audit.sh"
MODE=scan;MAX_RUNTIME_SECONDS=7200;GUARD_WAIT_SECONDS=100;GUARD_RETRY_SECONDS=1;invocation_started=$(date +%s);n=0
log(){ :; };sleep(){ :; };app_update_requested(){ return 1; }
workload_guard(){ n=$((n+1));if ((n<3));then GUARD_REASON='Plex transcoder active: fixture';return 1;fi;GUARD_REASON=''; }
wait_for_scan_slot
[[ $n == 3 && $GUARD_ATTEMPTS == 2 ]]
workload_guard(){ GUARD_REASON='Required user/vault mount unavailable';return 1; }
if wait_for_scan_slot;then exit 1;fi
workload_guard(){ GUARD_REASON='Plex transcoder active: fixture';return 1; }
GUARD_WAIT_SECONDS=0
if wait_for_scan_slot;then exit 1;fi
printf 'PASS: transient integrity retry, hard-failure veto and bounded deadline\n'
INTEGRITY
bash <<'MIRROR'
set -euo pipefail
source "$repo/user_script/backup_media_remote.sh"
BACKUP_TMP="$f";RSYNC_RSH=ssh;LOG_ITEMIZED_CHANGES=false;DRY_RUN=false;PRESERVE_HARD_LINKS=false;RSYNC_IO_TIMEOUT=10;DEFAULT_EXCLUDES=();PRIORITY_PREFIX=()
log(){ :; };rsync(){ printf '%s\n' 'Number of files: 1000 (reg: 999, dir: 1)'; }
mirror_deletion_guard fixture /source /dest '' 0
rsync(){ printf '%s\n' '*deleting  |12|movie.mkv' 'Number of files: 1000 (reg: 999, dir: 1)'; }
backup_ssh(){ printf '12\n'; }
mirror_deletion_guard fixture /source /dest '' 0
MAX_PLANNED_DELETE_FILES=0
if mirror_deletion_guard fixture /source /dest '' 0;then exit 1;fi
MAX_PLANNED_DELETE_FILES=500;MAX_PLANNED_DELETE_BYTES=10
if mirror_deletion_guard fixture /source /dest '' 0;then exit 1;fi
MAX_PLANNED_DELETE_BYTES=100;rsync(){ return 23; }
if mirror_deletion_guard fixture /source /dest '' 0;then exit 1;fi
# Large files on the configured media/secure destinations have no byte cap.
MAX_PLANNED_DELETE_FILES=500;MAX_PLANNED_DELETE_BYTES=1
rsync(){ printf '%s\n' '*deleting  |536870912000|large.mkv' 'Number of files: 1000 (reg: 999, dir: 1)'; }
backup_ssh(){ printf 'Unexpected remote size walk\n' >&2;return 1; }
mirror_deletion_guard Media /source /mnt/user/media '' 0
mirror_deletion_guard Secure /source /mnt/user/secure '' 0
# Each destination is independent and configured policy is unambiguous.
MIRROR_DELETION_POLICIES+=("/mnt/user/media|2000|20|0")
if mirror_deletion_guard Media /source /mnt/user/media '' 0;then exit 1;fi
MIRROR_DELETION_POLICIES=("/mnt/user/media|2000|20|0")
rsync(){ printf '%s\n' '*deleting  |0|large.mkv' 'Number of files: 1 (dir: 1)'; }
if mirror_deletion_guard Media /source /mnt/user/media '' 0;then exit 1;fi
printf 'PASS: per-destination policy, >100-GiB removals, no byte-size walk, count/percentage guards and ambiguous-plan veto\n'
MIRROR
bash <<'BUDGET'
set -euo pipefail
source "$repo/user_script/media_cleanup.sh"
MC_TMP="$f";MC_GUARDS_ACTIVE=true;MC_SONARR_MAX_RETIREMENTS=2;MC_RADARR_MAX_RETIREMENTS=1
mc_defer_work(){ :; }
APP_CONTEXT=SONARR;mc_arr_write_reserve DELETE /x;mc_arr_write_reserve DELETE /x
if mc_arr_write_reserve DELETE /x;then exit 1;fi
APP_CONTEXT=RADARR;mc_arr_write_reserve DELETE /x
if mc_arr_write_reserve DELETE /x;then exit 1;fi
printf 'PASS: independent Sonarr/Radarr retirement budgets\n'
BUDGET
bash <<'VIEW'
set -euo pipefail
source "$repo/tools/overdue_work_view.sh"
STATE_DIR="$f/view";STATUS_DIR="$f/status";mkdir -p "$STATE_DIR" "$STATUS_DIR/execution"
AUDIT_CATALOG_FILE="$f/catalog";NOW=1000
printf '{"jobs":[{"name":"fixture","role":"fixture","present":true,"enabled":true,"cron":"*/5 * * * *"}]}' >"$AUDIT_CATALOG_FILE"
printf '{"schema":1,"executionStatus":"COMPLETED","startedAt":900,"finishedAt":901}' >"$STATUS_DIR/execution/fixture.json"
printf '{"status":"DEFERRED","epoch":901,"summary":"Busy","consecutiveDeferrals":2}' >"$STATUS_DIR/fixture.json"
usr_scripts_due_window(){ printf '{"lastDue":900}'; }
audit_overdue_work_view
jq -e '.work[0].lastExecutionCompletedAt==901 and .work[0].lastUsefulProgressAt==0 and .work[0].producerStatus=="DEFERRED"' "$STATE_DIR/overdue-work.json" >/dev/null
printf 'PASS: completed invocation cannot certify deferred useful work\n'
VIEW

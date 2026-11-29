"""Exact false-positive classification, bounded retirement deferral and path maps."""
from pathlib import Path
import os,subprocess,tempfile
r=Path(__file__).resolve().parents[1]
s=(r/'user_script/media_cleanup.sh').read_text()
a=s.index('mc_arr() (\n')+len('mc_arr() (\n');b=s.index('\nmain "$@"\n',a)
with tempfile.TemporaryDirectory() as tmp:
 tmp=str(Path(tmp).resolve());t=Path(tmp);(t/'arr.sh').write_text(s[:s.index('\n# MODULE: ARR')]+'\n'+s[a:b])
 a=s.index('mc_sab() (\n')+len('mc_sab() (\n');b=s.index('\nmain "$@"\n',a);(t/'sab.sh').write_text(s[:s.index('\n# MODULE: ARR')]+'\n'+s[a:b])
 code=r'''
source "$1/arr.sh"
WORK_STATE="$1/state.json";SONARR_READ_STATE="$WORK_STATE";RUNTIME_DIR="$1";STATE_DIR="$1";VERIFY_RUNTIME_DIR="$1"
MC_TMP="$1";MC_GUARDS_ACTIVE=true;APP_CONTEXT=SONARR
printf 'Arr write budget reached' >"$MC_TMP/deferred-SONARR";mc_arr_deferred
printf 'Arr circuit breaker opened after transport failures' >"$MC_TMP/deferred-SONARR"
if mc_arr_deferred;then exit 1;fi
rm "$MC_TMP/deferred-SONARR";MC_GUARDS_ACTIVE=false
SONARR_RETIRE_FULLY_DELETED_SERIES=true;SONARR_QUEUE_AVAILABLE=true;DRY_RUN=false
sonarr_prepare_read_state(){ return 0; };sonarr_series_cleanup_eligible(){ printf true; }
tag_id_by_label(){ printf ''; };sonarr_touch_retirement(){ :; };age_at_least_days(){ return 0; };sonarr_queue_has_series(){ return 1; }
log(){ printf '%s %s\n' "$1" "$2" >>"$1-unused"; }
# No notifier or mutation-success journal is allowed on a no-dispatch result.
queue_attention_notification(){ return 99; }
api_delete(){ return 75; }
printf '{"seriesRetirements":{"1":{"startedAt":"2026-01-01","suppressed":false}}}' >"$WORK_STATE"
printf '[{"id":11,"monitored":false,"hasFile":false}]' >"$1/episodes"
rc=0;sonarr_process_full_retirement 1 Example '{"id":1,"status":"ended","monitored":false,"tags":[],"seasons":[{"monitored":false}]}' "$1/episodes" || rc=$?
[[ "$rc" == 75 ]]
# Same distinction applies to Radarr; no error notification is generated.
radarr_reconcile_lifecycle_tags(){ :; };radarr_touch_retirement(){ :; };radarr_queue_has_movie(){ return 1; }
RADARR_QUEUE_AVAILABLE=true;RADARR_RETIRE_ENABLED=true
printf '{"movieRetirements":{"2":{"startedAt":"2026-01-01","suppressed":false}}}' >"$WORK_STATE"
printf '[{"id":2,"title":"Example","monitored":false,"hasFile":false,"tags":[]}]' >"$1/movies"
rc=0;radarr_process_retirements "$1/movies" || rc=$?
[[ "$rc" == 75 ]]
source "$1/sab.sh"
[[ "$SONARR_IMPORT_PATH_MAPS" == *'/data/series|/mnt/user/media/series'* && "$RADARR_IMPORT_PATH_MAPS" == *'/data/movies|/mnt/user/media/movies'* ]]
printf '[PASS] Sonarr/Radarr retirement refusal returns deferral; production path mappings include /data/series and /data/movies\n'
'''
 # Suppress fixture log files by overriding log with a no-op instead.
 code=code.replace('log(){ printf \'%s %s\\n\' "$1" "$2" >>"$1-unused"; }','log(){ :; }')
 subprocess.run([os.environ.get('BASH_BIN','/opt/homebrew/bin/bash'),'-euo','pipefail','-c',code,'fixture',tmp,str(r)],check=True)
 host=r'''
source "$2/user_script/host_health_watchdog.sh"
STATE_DIR="$1/host";SYSLOG_INCIDENT_ROOT="$STATE_DIR";mkdir "$STATE_DIR"
log(){ :; };ram_present=true
mountpoint(){ [[ "${*: -1}" == /mnt/ramlogs && "$ram_present" == true ]]; }
findmnt(){ printf tmpfs; }
line='Nov 29 04:30:08 Hubble root: Fix Common Problems: Error: Invalid folder ramlogs contained within /mnt ** Ignored'
jq -n --arg line "$line" '{schema:1,incidents:{"WARNING:old":{severity:"WARNING",example:$line,observations:4,lastSeen:1,requiresAttention:false}}}' >"$STATE_DIR/incidents.json"
printf '%s\n' "$line" >"$STATE_DIR/input"
filter_matching_errors "$STATE_DIR/input" "$STATE_DIR/matches"
[[ ! -s "$STATE_DIR/matches" ]]
jq -e '.incidents["WARNING:old"].disposition=="ignored-by-fcp" and .incidents["WARNING:old"].observations==4' "$STATE_DIR/incidents.json" >/dev/null
ram_present=false
# A genuine FCP ignore remains respected without hardware-specific exceptions.
is_ignored_line "$line"
printf '%s\n' "${line% ** Ignored}" >"$STATE_DIR/input"
filter_matching_errors "$STATE_DIR/input" "$STATE_DIR/matches"
[[ $(wc -l <"$STATE_DIR/matches") == 1 ]]
# Alert body starts with actual evidence; critical events never use the exception.
printf 'Nov 29 05:00:00 Hubble kernel: Out of memory: Killed process 77\n' >"$STATE_DIR/input"
build_new_syslog_chunk(){ cp "$STATE_DIR/input" "$1"; };write_cursor(){ :; }
notify_unraid(){ printf '%s' "$3" >"$STATE_DIR/body"; }
check_syslog_errors
[[ $(grep -c 'Out of memory' "$STATE_DIR/body") == 1 ]]
jq -e 'any(.incidents[];.severity=="CRITICAL" and .requiresAttention==true)' "$STATE_DIR/incidents.json" >/dev/null
printf '[PASS] Verified ramlogs exception only; historical evidence retained; unverified mount and critical events alert with actual text\n'
'''
 subprocess.run([os.environ.get('BASH_BIN','/opt/homebrew/bin/bash'),'-euo','pipefail','-c',host,'fixture',tmp,str(r)],check=True)

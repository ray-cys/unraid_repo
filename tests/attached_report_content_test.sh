#!/usr/bin/env bash
# Isolated producer output; native delivery is replaced before any call.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d /tmp/attached-health-report.XXXXXX);trap 'rm -rf "$f"' EXIT
STATE_DIR=$f;STATE_FILE=$f/state.json;usr_ops_storage_prepare "$STATE_DIR"
SEND_NOTIFICATIONS=true;MONITOR_STATE_LEASE_HELD=false;MONITOR_NOTIFY_DURABLE_PAGE=false
# The production path selects the report renderer; dispatch is mocked below.
NOTIFY=/usr/local/emhttp/webGui/scripts/notify
[[ -x "$NOTIFY" ]] || { echo 'Requires native Unraid PHP/notify; no email is sent by this fixture';exit 77; }
media_ops_notify(){ cp "$USR_REPORT_FILE" "$f/delivered.txt"; }
log(){ :; }
jq -n '{issues:{in_batch:{active:true,app:"Sonarr",title:"Batch Title",classification:"IMPORT_BLOCKED",severity:"WARNING",normalizedMessage:"Current batch reason",ackId:"current-exact"},other_a:{active:true,app:"Sonarr",title:"Other A",classification:"PATH_UNAVAILABLE",severity:"WARNING",normalizedMessage:"Exact same storage blocker",ackId:"other-a-exact"},other_b:{active:true,app:"Sonarr",title:"Other B",classification:"PATH_UNAVAILABLE",severity:"WARNING",normalizedMessage:"Exact same storage blocker",ackId:"other-b-exact"},resolved:{active:false,app:"Sonarr",title:"Closed record",classification:"PATH_UNAVAILABLE",severity:"WARNING",normalizedMessage:"Resolved historical reason",ackId:"old-exact"}}}' >"$STATE_FILE"
notify warning 'One current delivery' $'- [Sonarr] Batch Title\n  Action taken: Payload retained.\n  Reference: current-exact'
jq -e '.sourceSha256 and (.text|contains("current-exact"))' "$STATE_DIR/reports/latest-notification-report.txt.details.json" >/dev/null
[[ $(jq -r .text "$STATE_DIR/reports/latest-notification-report.txt.details.json"|grep -c current-exact) == 1 ]]
[[ $(grep -c 'Exact same storage blocker' "$f/delivered.txt") == 2 ]]
for fact in 'Other A' 'Other B' 'Payload retained' 'Problem:' 'Action:' 'Result:' 'Next step:';do grep -q "$fact" "$f/delivered.txt";done
for ref in other-a-exact other-b-exact;do jq -r .text "$STATE_DIR/reports/latest-notification-report.txt.details.json"|grep -q "$ref";done
! grep -q 'Resolved historical reason\|Closed record' "$f/delivered.txt"
jq -e '.issues.resolved.active==false and .issues.other_a.active==true' "$STATE_FILE" >/dev/null
printf 'Current delivery emitted once, active reason grouped with distinct references, closed history omitted and state unchanged; no native delivery performed\n'

#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE="$f/state.json";START_TIME=$((100+19*86400));MEDIA_CLEANUP_BLOCKERS_FILE="$f/blockers.json"
printf '{"downloadLedger":{"abc":{"targets":{},"flowEnrolled":true,"reconciliationLastScanOk":true,"firstSeen":100}}}' >"$STATE_FILE"
record='{"issueKey":"FLOW:DOWNLOAD:abc","classification":"DOWNLOAD_FLOW_REVIEW_REQUIRED","severity":"WARNING","event":"new"}'
context=$(monitor_reporting_context "$record");jq -e '.reporting.status=="pending" and .reporting.eligibleAt==1728100' <<<"$context" >/dev/null
text=$(notification_record_text "$record");[[ "$text" == *WAITING* && "$text" == *'Earliest archival:'* ]]
resolved=$(jq '.event="resolved"' <<<"$context");context=$(monitor_reporting_context "$resolved");jq -e '.reporting==null' <<<"$context" >/dev/null
jq '.downloadLedger.abc.sabCompletedAt=200' "$STATE_FILE" >"$f/next";mv "$f/next" "$STATE_FILE"
context=$(monitor_reporting_context "$record");jq -e '.reporting==null' <<<"$context" >/dev/null
jq -n --argjson now "$START_TIME" '{schema:1,downloads:{abc:{reason:"Mapped library destination is missing",observedAt:$now}}}' >"$MEDIA_CLEANUP_BLOCKERS_FILE"
record='{"issueKey":"SAB:abc","classification":"SAB_STRANDED_MEDIA","severity":"WARNING","event":"new"}'
context=$(monitor_reporting_context "$record");jq -e '.reporting.status=="review" and (.reporting.finding|contains("destination is missing"))' <<<"$context" >/dev/null
record=$(jq '.event="resolved"' <<<"$context");context=$(monitor_reporting_context "$record");jq -e '.reporting==null' <<<"$context" >/dev/null
printf 'Waiting archival, terminal-evidence veto, exact cleanup blockers and resolved-outcome protection passed\n'

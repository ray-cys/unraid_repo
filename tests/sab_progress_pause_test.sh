#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE=$f/state;SAB_QUEUE=$f/queue;SAB_HISTORY=$f/history
SAB_PROGRESS_SEEN_FILE=$f/seen;SAB_PROGRESS_OBSERVATIONS_FILE=$f/observations
SAB_QUEUE_OK=true;SAB_HISTORY_OK=true
SAB_TV_CATEGORY=tv;SAB_IGNORED_CATEGORY=ignored
printf '{"history":{"slots":[]}}' >"$SAB_HISTORY"
printf '{"sabProgress":{},"monitor":{},"issues":{}}' >"$STATE_FILE"
save_state(){ mv "$1" "$STATE_FILE"; };mark_sab_primary_download(){ :; }
sab_correlated_title(){ printf '%s' "$3"; };record_normalized_issue(){ printf '%s\n' "$4" >>"$f/alerts"; }
scan(){ : >"$f/alerts";: >"$SAB_PROGRESS_SEEN_FILE";: >"$SAB_PROGRESS_OBSERVATIONS_FILE";process_sab_live_progress;evaluate_sab_progress; }
old_timer(){ jq --argjson past "$(( $(date +%s)-3600 ))" '.sabProgress.head.lastProgressAt=$past' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"; }
printf '{"queue":{"paused":true,"status":"Paused","kbpersec":"0","slots":[{"nzo_id":"head","index":0,"status":"Downloading","cat":"tv","filename":"Head","mb":"100","mbleft":"100","priority":"High"},{"nzo_id":"wait","index":1,"status":"Downloading","cat":"tv","filename":"Waiting","mb":"100","mbleft":"100","priority":"High"}]}}' >"$SAB_QUEUE"
scan;old_timer;scan
[[ ! -s "$f/alerts" ]]
jq -e 'all(.sabProgress[];.eligible==false and .eligibilityReason=="SAB queue globally paused")' "$STATE_FILE" >/dev/null
# Resume starts a fresh eligible-time baseline; waiting time never carries over.
jq '.queue.paused=false|.queue.status="Downloading"' "$SAB_QUEUE" >"$f/new";mv "$f/new" "$SAB_QUEUE"
scan;[[ ! -s "$f/alerts" ]]
jq -e '.sabProgress.head.eligible==true and .sabProgress.wait.eligible==false' "$STATE_FILE" >/dev/null
old_timer;scan
[[ $(wc -l <"$f/alerts") -eq 1 ]];grep -q SAB_STALLED_DOWNLOADING "$f/alerts"
# Any real queue throughput protects jobs that merely look active in the API.
jq '.queue.kbpersec="100"' "$SAB_QUEUE" >"$f/new";mv "$f/new" "$SAB_QUEUE"
old_timer;scan;[[ ! -s "$f/alerts" ]]
# Explicit force bypasses a global download pause; ordinary jobs remain waiting.
jq '.queue.paused=true|.queue.status="Paused"|.queue.kbpersec="0"|.queue.slots[0].priority="Force"' "$SAB_QUEUE" >"$f/new";mv "$f/new" "$SAB_QUEUE"
scan;old_timer;scan;grep -q SAB_STALLED_DOWNLOADING "$f/alerts"
jq -e '.sabProgress.wait.eligible==false' "$STATE_FILE" >/dev/null
# A held duplicate at queue index 0 does not hide the real runnable head.
jq '.queue.paused=false|.queue.status="Downloading"|.queue.slots[0].labels=["DUPLICATE"]' "$SAB_QUEUE" >"$f/new";mv "$f/new" "$SAB_QUEUE"
scan;[[ ! -s "$f/alerts" ]]
jq -e '.sabProgress.head.eligible==false and .sabProgress.wait.eligible==true' "$STATE_FILE" >/dev/null
# Long/unobserved maintenance gaps also start a new baseline.
jq --argjson past "$(( $(date +%s)-86400 ))" '.sabProgress.wait.lastSeen=$past|.sabProgress.wait.lastProgressAt=$past' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
scan;[[ ! -s "$f/alerts" ]]
START_TIME=$(date +%s)
text=$(notification_record_text '{"source":"SABnzbd","classification":"SAB_STALLED_DOWNLOADING","severity":"WARNING","detail":"Owner: Sonarr\nSAB stage: Downloading\nNo progress: 49 minute(s)\nRemaining: 100 MB"}')
[[ "$text" == *'no measured progress for 49 minute(s)'* && "$text" != *'Finding: Owner:'* && "$text" == *'Check SAB connections'* ]]
printf 'Global/per-job holds, resume grace, waiting queue entries, throughput, Force priority, duplicate head, maintenance gap and actionable stall wording passed\n'

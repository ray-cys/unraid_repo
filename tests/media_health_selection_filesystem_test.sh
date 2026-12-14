#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE=$f/state;AUTOMATION_STATE_FILE=$f/actions;START_TIME=$(date -u -d '2026-12-14 12:00' +%s)
printf '{"version":1,"actions":{},"missing":{"Radarr":{"baselineIds":[1],"assessed":{"2":{"checkedAt":100}}}}}' >"$AUTOMATION_STATE_FILE"
printf '{"records":[{"id":1},{"id":2},{"id":3,"digitalRelease":"2026-12-28T00:00:00Z"},{"id":4,"digitalRelease":"2026-12-13T00:00:00Z"},{"id":5},{"id":6},{"id":7}]}' >"$f/catalogue"
automation_select_missing Radarr "$f/catalogue" "$f/selection"
jq -e 'length==4 and all(.[];.id!=1 and .id!=3) and any(.[];.id==4)' "$f/selection" >/dev/null
# A recent real search remains protected by seven-day retry spacing.
jq --argjson now "$START_TIME" '.actions.s={app:"Radarr",kind:"missing-search",targetId:4,startedAt:$now}' "$AUTOMATION_STATE_FILE" >"$f/new";mv "$f/new" "$AUTOMATION_STATE_FILE"
automation_select_missing Radarr "$f/catalogue" "$f/selection";jq -e 'all(.[];.id!=4)' "$f/selection" >/dev/null
printf '{"monitor":{},"issues":{},"downloadLedger":{}}' >"$STATE_FILE"
printf '{"auditKey":"a","name":"one","storage":"/downloads/one","status":"Completed","completed":1,"category":"tv"}\n{"auditKey":"b","name":"two","storage":"/downloads/two","status":"Completed","completed":1,"category":"tv"}\n' >"$f/jobs"
monitor_filesystem_candidates "$f/jobs" "$f/out" z
jq -se 'length==2 and all(.[];._auditPriority==true)' "$f/out" >/dev/null
jq -s --argjson now "$START_TIME" '{monitor:{sabFilesystemObservations:(map({key:.auditKey,value:{signature:._auditSignature,checkedAt:$now}})|from_entries)},issues:{},downloadLedger:{}}' "$f/out" >"$STATE_FILE"
monitor_filesystem_candidates "$f/jobs" "$f/out" '';[[ ! -s "$f/out" ]]
# Active findings and changed jobs bypass the background cursor; periodic stable
# audits resume without making cached metadata a filesystem/cleanup proof.
jq '.issues["SAB:a"]={active:true}' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
monitor_filesystem_candidates "$f/jobs" "$f/out" z;jq -se 'length==1 and .[0].auditKey=="a"' "$f/out" >/dev/null
START_TIME=$((START_TIME+21600));monitor_filesystem_candidates "$f/jobs" "$f/out" '';jq -se 'length==2' "$f/out" >/dev/null
printf 'Baseline protection, bounded eligible rotation, search cooldown and changed/active/periodic filesystem scheduling passed\n'

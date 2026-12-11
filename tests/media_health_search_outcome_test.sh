#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;AUTOMATION_STATE_FILE=$f/actions;MEDIA_QUEUE_INDEX=$f/index;START_TIME=100000
printf '{"version":1,"actions":{"search":{"app":"Radarr","kind":"missing-search","status":"completed","outcome":"pending","targetId":1,"parentId":1,"startedAt":100,"command":{"name":"MoviesSearch","movieIds":[1]}}},"profiles":{},"missing":{},"events":{},"observations":{}}' >"$AUTOMATION_STATE_FILE"
printf '{"schema":1,"targets":{}}' >"$MEDIA_QUEUE_INDEX"
automation_publish_document(){ automation_document_valid "$1" "$3" && mv "$1" "$2"; }
automation_refresh_search_outcomes
jq -e '.actions.search.acquisitionState=="search_completed_waiting_acquisition" and .actions.search.outcome=="pending"' "$AUTOMATION_STATE_FILE" >/dev/null
cp "$AUTOMATION_STATE_FILE" "$f/before";START_TIME=$((START_TIME+300));automation_refresh_search_outcomes;cmp -s "$f/before" "$AUTOMATION_STATE_FILE"
jq '.targets["Radarr:1:1"]=[{downloadId:"new",app:"Radarr"}]' "$MEDIA_QUEUE_INDEX" >"$f/new";mv "$f/new" "$MEDIA_QUEUE_INDEX"
automation_refresh_search_outcomes
jq -e '.actions.search.acquisitionState=="download_tracked" and .actions.search.outcome!="import_verified"' "$AUTOMATION_STATE_FILE" >/dev/null
jq '.actions.search' "$AUTOMATION_STATE_FILE" >"$f/action"
text=$(automation_search_detail "$f/action");[[ "$text" == *'native download now covers the exact target'* && "$text" == *'Allow the tracked Arr/SAB job'* ]]
jq '.actions.search.outcome="import_verified"' "$AUTOMATION_STATE_FILE" >"$f/new";mv "$f/new" "$AUTOMATION_STATE_FILE"
automation_refresh_search_outcomes
jq -e '.actions.search.acquisitionState=="import_verified"' "$AUTOMATION_STATE_FILE" >/dev/null
# Waiting acquisition and command failure must never manufacture import success.
jq '.actions.search.outcome="pending"|.actions.search.status="failed"' "$AUTOMATION_STATE_FILE" >"$f/new";mv "$f/new" "$AUTOMATION_STATE_FILE"
automation_refresh_search_outcomes;jq -e '.actions.search.acquisitionState=="command_failed" and .actions.search.outcome=="pending"' "$AUTOMATION_STATE_FILE" >/dev/null
printf 'Search completion, tracked acquisition, no-write unchanged state and verified import separation passed\n'

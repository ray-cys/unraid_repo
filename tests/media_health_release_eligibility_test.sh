#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;START_TIME=$(date -u -d '2026-12-14 12:00:00' +%s)
object=$f/movie
printf '{"id":1,"tmdbId":10,"hasFile":false,"status":"announced","minimumAvailability":"announced","isAvailable":true,"digitalRelease":"2026-12-28T00:00:00Z","inCinemas":"2020-01-01T00:00:00Z","added":"2020-01-01T00:00:00Z"}' >"$object"
! automation_release_eligible movie "$object"
jq '.digitalRelease=null' "$object" >"$f/new";mv "$f/new" "$object";! automation_release_eligible movie "$object"
jq '.physicalRelease="2026-12-13T00:00:00Z"' "$object" >"$f/new";mv "$f/new" "$object";automation_release_eligible movie "$object"
jq '.isAvailable=false' "$object" >"$f/new";mv "$f/new" "$object";! automation_release_eligible movie "$object"
printf '{"airDateUtc":"2026-12-14T00:00:00Z"}' >"$object";! automation_release_eligible episode "$object"
printf '{"airDateUtc":"2026-12-13T12:00:00Z"}' >"$object";automation_release_eligible episode "$object"
printf '{"airDateUtc":null}' >"$object";! automation_release_eligible episode "$object"
printf '{"digitalRelease":"invalid","physicalRelease":null,"isAvailable":true}' >"$object";! automation_release_eligible movie "$object"
# Actual helper placement: both candidate selection and last-moment admission.
for fn in automation_build_missing_candidate automation_last_moment_guard;do declare -f "$fn" | grep -q 'automation_release_eligible';done
AUTOMATION_STATE_FILE=$f/actions;STATE_FILE=$f/state;MEDIA_QUEUE_INDEX=$f/index
printf '{"version":1,"actions":{"s":{"app":"Radarr","kind":"missing-search","status":"completed","outcome":"pending","targetId":1,"parentId":1,"startedAt":%s,"commandId":7,"command":{"name":"MoviesSearch","movieIds":[1]}}},"profiles":{},"missing":{},"events":{},"observations":{}}' "$((START_TIME-86400))" >"$AUTOMATION_STATE_FILE"
printf '{"targets":{}}' >"$MEDIA_QUEUE_INDEX"
automation_publish_document(){ automation_document_valid "$1" "$3" && mv "$1" "$2"; }
runtime_budget_allows_optional_phase(){ return 0; }
automation_api_ready(){ return 0; }
arr_reconciliation_connection(){ printf 'http://native/api/v3\tprivate\n'; }
api_get(){ cp "$f/movie" "$3"; }
printf '{"id":1,"tmdbId":10,"hasFile":false,"isAvailable":true,"digitalRelease":"2026-12-28T00:00:00Z"}' >"$object"
automation_refresh_release_holds;automation_refresh_search_outcomes
jq -e '.actions.s.acquisitionState=="awaiting_release" and .actions.s.status=="completed" and .actions.s.commandId==7 and .actions.s.outcome=="pending"' "$AUTOMATION_STATE_FILE" >/dev/null
# Held progress alone is retired. Failed commands and real completed outcomes survive.
printf '{"monitor":{"notification":{"outbox":{"old":{"issueKey":"AUTO:EVENT:s","classification":"ARR_AUTOMATION","event":"progress"},"failure":{"issueKey":"AUTO:EVENT:s","classification":"ARR_AUTOMATION_COMMAND_FAILED","event":"new"},"import":{"issueKey":"AUTO:EVENT:s","classification":"ARR_AUTOMATION","event":"completed"},"other":{"issueKey":"OTHER","classification":"ARR_AUTOMATION","event":"progress"}}}}}' >"$STATE_FILE"
validate_state_schema(){ jq -e '(.monitor.notification.outbox|type)=="object"' "$1" >/dev/null; }
automation_quiet_release_waits
jq -e '.monitor.notification.outbox|has("old")|not' "$STATE_FILE" >/dev/null
jq -e '.monitor.notification.outbox|length==3' "$STATE_FILE" >/dev/null
# A real download outranks release-wait presentation.
jq '.targets["Radarr:1:1"]=[{downloadId:"real"}]' "$MEDIA_QUEUE_INDEX" >"$f/new";mv "$f/new" "$MEDIA_QUEUE_INDEX"
automation_refresh_search_outcomes;jq -e '.actions.s.acquisitionState=="download_tracked"' "$AUTOMATION_STATE_FILE" >/dev/null
# A date correction is discovered after the bounded recheck; search not replayed.
START_TIME=$((START_TIME+21600));printf '{"id":1,"tmdbId":10,"hasFile":false,"isAvailable":true,"physicalRelease":"2026-12-10T00:00:00Z"}' >"$object"
automation_refresh_release_holds
jq -e '.actions.s.releaseEligibility=="released" and .actions.s.commandId==7' "$AUTOMATION_STATE_FILE" >/dev/null
# Future dates remain eligible for reassessment beyond the normal 30-day
# search-command follow-up; release holds are never permanent suppression.
jq '.actions.s.releaseEligibility="awaiting_release"' "$AUTOMATION_STATE_FILE" >"$f/new";mv "$f/new" "$AUTOMATION_STATE_FILE"
START_TIME=$((START_TIME+45*86400));automation_refresh_release_holds
jq -e '.actions.s.releaseEligibility=="released" and .actions.s.commandId==7' "$AUTOMATION_STATE_FILE" >/dev/null
# Normal acquisition/import evidence is not blocked by a prior release hold.
jq '.actions.s.releaseEligibility="awaiting_release"|.actions.s.outcome="import_verified"' "$AUTOMATION_STATE_FILE" >"$f/new";mv "$f/new" "$AUTOMATION_STATE_FILE"
automation_refresh_search_outcomes
jq -e '.actions.s.acquisitionState=="import_verified"' "$AUTOMATION_STATE_FILE" >/dev/null
jq '.actions.s.outcome="pending"|.actions.s.releaseEligibility="released"' "$AUTOMATION_STATE_FILE" >"$f/new";mv "$f/new" "$AUTOMATION_STATE_FILE"
# API uncertainty neither manufactures release nor erases retained proof.
START_TIME=$((START_TIME+21600))
jq --argjson now "$START_TIME" '.actions.s.startedAt=($now-86400)' "$AUTOMATION_STATE_FILE" >"$f/new";mv "$f/new" "$AUTOMATION_STATE_FILE"
api_get(){ printf 'checked\n' >"$f/api-failed";return 1; };automation_refresh_release_holds
[[ -s "$f/api-failed" ]]
jq -e '.actions.s.releaseEligibility=="released"' "$AUTOMATION_STATE_FILE" >/dev/null
printf 'Movie home-release gates, Sonarr air-date grace, preserved search history, quiet exact progress and tracked-download precedence passed\n'

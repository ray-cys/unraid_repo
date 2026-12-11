#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;SAB_TV_CATEGORY=tv;SAB_MOVIE_CATEGORY=movies;START_TIME=100000
printf '{"records":[{"id":1,"downloadId":"new","seriesId":7,"episodeIds":[11,12],"status":"downloading","trackedDownloadStatus":"ok","trackedDownloadState":"downloading","title":"Raw","series":{"title":"Series"},"episode":{"seasonNumber":1,"episodeNumber":2,"title":"Title"},"added":"2026-01-01"}]}' >"$f/s"
printf '{"records":[]}' >"$f/r";printf '{"queue":{"slots":[]}}' >"$f/b"
printf '{"targets":{"a":{"type":"episode","seriesId":7,"episodeId":11}}}' >"$f/d"
prepare_media_queue_index "$f/index" "$f/s" "$f/r" "$f/b"
missed_import_ownership Sonarr old "$f/d" "$f/index" "$f/owner"
jq -e '.status=="waiting" and .reasonCode=="target_owned" and .owners[0].downloadId=="new"' "$f/owner" >/dev/null
jq '.targets.a.episodeId=99' "$f/d" >"$f/other"
missed_import_ownership Sonarr old "$f/other" "$f/index" "$f/owner";jq -e '.status=="ready"' "$f/owner" >/dev/null
# Unknown pack scope cannot authorize a competing import, even in another season.
jq '.records[0].episodeIds=[]' "$f/s" >"$f/unknown"
prepare_media_queue_index "$f/index" "$f/unknown" "$f/r" "$f/b"
missed_import_ownership Sonarr old "$f/d" "$f/index" "$f/owner";jq -e '.reasonCode=="unknown_queue_scope" and .status=="review"' "$f/owner" >/dev/null
# An unmapped SAB job retains the existing conservative category guard.
printf '{"queue":{"slots":[{"nzo_id":"unmapped","cat":"tv","status":"Downloading"}]}}' >"$f/b"
prepare_media_queue_index "$f/index" "$f/r" "$f/r" "$f/b"
missed_import_ownership Sonarr old "$f/d" "$f/index" "$f/owner";jq -e '.reasonCode=="unknown_sab_owner"' "$f/owner" >/dev/null
prepare_arr_queue_rows Sonarr "$f/s" "$f/rows"
row=$(cat "$f/rows")
[[ $(jq -r '._monitorFields[2]' <<<"$row") == "$(friendly_media_name Sonarr "$row")" ]]
jq -e '._monitorFields[8]==true' "$f/rows" >/dev/null
[[ $(classify_issue ok downloading downloading '') == NONE ]]
# Warnings and unknown states always go through all original reason rules.
jq '.records[0].statusMessages=[{title:"Import",messages:["Permission denied"]}]' "$f/s" >"$f/messages"
prepare_arr_queue_rows Sonarr "$f/messages" "$f/rows";jq -e '._monitorFields[8]==false' "$f/rows" >/dev/null
jq '.records[0].trackedDownloadState="futureNativeState"' "$f/s" >"$f/messages"
prepare_arr_queue_rows Sonarr "$f/messages" "$f/rows";jq -e '._monitorFields[8]==false' "$f/rows" >/dev/null
# Classifier reuse is exact-input only; severity remains age-dependent.
for sample in 'Permission denied' 'Not a Custom Format upgrade' 'unknown native message';do
 direct=$(classify_issue warning importPending completed "$sample")
 cached=$(queue_cached_classification warning importPending completed "$sample")
 [[ "$direct" == "$cached" ]]
 [[ $(queue_cached_classification warning importPending completed "$sample") == "$direct" ]]
done
[[ $(classification_severity CF_REJECT_LOWER_SCORE 0) == INFO ]]
[[ $(classification_severity CF_REJECT_LOWER_SCORE "$POLICY_ESCALATE_AFTER_HOURS") == WARNING ]]
printf 'Exact ownership, unrelated targets, unknown pack/SAB holds and known-healthy queue projection passed\n'

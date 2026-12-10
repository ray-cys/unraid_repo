#!/usr/bin/env bash
# Exact native fixtures only; no application requests or library operations.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
awk '/^# MODULE: ARR/{common=1;next} /^mc_arr\(\) \(/{body=1;next} body&&/^main "\$@"$/{exit} !common||body{print}' "$repo/user_script/media_cleanup.sh" >"$f/module.sh"
source "$f/module.sh"
WORK_STATE="$f/state.json";SONARR_READ_STATE=$WORK_STATE;VERIFY_RUNTIME_DIR=$f
RUN_AT=2026-12-10T16:00:00+08:00;RETIREMENTS_CANCELLED=0;ARR_REMOVALS=0;DRY_RUN=false
SONARR_RETIRE_CONTINUING_SERIES=false;SONARR_QUEUE_AVAILABLE=true
printf '[{"id":11,"monitored":false,"hasFile":false}]' >"$f/episodes.json"
sonarr_prepare_read_state(){ :; };sonarr_series_cleanup_eligible(){ echo true; }
tag_id_by_label(){ case "$1" in keep-in-arr) echo 1;;retire-series) echo 2;;esac; }
queue_retirement_outcome(){ printf '%s\n' "$*" >>"$f/outcomes"; }
queue_stateful_attention_notification(){ :; };log(){ :; }
sonarr_touch_retirement(){ :; };age_at_least_days(){ return 0; };sonarr_queue_has_series(){ return 1; }
sonarr_mark_removed_from_arr(){ echo removed >>"$f/actions"; }
api_delete(){ echo DELETE >>"$f/actions"; }
api_get_json_uncached(){
 local n;n=$(cat "$f/count");n=$((n+1));echo "$n" >"$f/count"
 if ((n>1));then cat "$f/final.json";else cat "$f/initial.json";fi
}
reset_case(){
 printf '{"seriesRetirements":{"42":{"startedAt":"2026-12-01T00:00:00+08:00"}},"seriesActions":{}}' >"$WORK_STATE"
 : >"$f/actions";: >"$f/outcomes";echo 0 >"$f/count"
 jq -nc --arg status "$1" --argjson tags "$2" '{id:42,title:"Fixture",status:$status,tags:$tags,monitored:false,seasons:[{seasonNumber:1,monitored:false}]}' >"$f/initial.json"
 cp "$f/initial.json" "$f/final.json"
}
run_case(){ local rc=0;sonarr_process_full_retirement 42 Fixture '{}' "$f/episodes.json" || rc=$?;[[ $rc == 10 ]]; }
# Missing permission cancels an existing mature hold, without DELETE.
reset_case continuing '[9]';run_case
jq -e '.seriesRetirements["42"].startedAt==null and .seriesRetirements["42"].suppressed==false and (.seriesActions["42"].retirementHistory|length)==1' "$WORK_STATE" >/dev/null
! grep -q DELETE "$f/actions";grep -q 'permission absent' "$f/outcomes"
# Permission enables due retirement; unrelated tag 9 is not changed.
reset_case continuing '[2,9]';run_case;grep -q DELETE "$f/actions"
# Tag removed AFTER initial permission check still cancels before DELETE.
reset_case continuing '[2,9]';jq '.tags=[9]' "$f/initial.json" >"$f/final.json";run_case
! grep -q DELETE "$f/actions";jq -e '.seriesRetirements["42"].startedAt==null' "$WORK_STATE" >/dev/null
# Exemption overrides permission, including when added at the last check.
reset_case continuing '[2,9]';jq '.tags=[1,2,9]' "$f/initial.json" >"$f/final.json";run_case
! grep -q DELETE "$f/actions";grep -q keep-in-arr "$f/outcomes"
reset_case ended '[1,9]';run_case;! grep -q DELETE "$f/actions"
# Ended series need no explicit opt-in; unknown status is conservative.
reset_case ended '[9]';run_case;grep -q DELETE "$f/actions"
reset_case unknown '[9]';run_case;! grep -q DELETE "$f/actions"
# Re-granting permission starts a new timer rather than reviving the old one.
reset_case continuing '[9]';run_case
jq '.tags=[2,9]' "$f/initial.json" >"$f/final.json";cp "$f/final.json" "$f/initial.json";echo 0 >"$f/count"
sonarr_cleanup_complete_for_retirement(){ return 0; };api_put_json(){ :; }
ensure_tag_id(){ printf -v "$2" %s 3; };sonarr_mark_series_action(){ :; };queue_entity_action_notification(){ :; }
arr_lifecycle_payload(){ jq '.tags=((.tags-[3])+[3]|unique)' <<<"$1"; }
TAG_CATALOG='[]';RETIREMENTS_STARTED=0
run_case
jq -e --arg now "$RUN_AT" '.seriesRetirements["42"].startedAt==$now and .seriesRetirements["42"].suppressed==false and (.seriesActions["42"].retirementHistory|length)==1' "$WORK_STATE" >/dev/null
# Invalid native evidence fails closed; it does not cancel or delete.
reset_case continuing '[2]';echo '{"id":99,"status":"ended","tags":[]}' >"$f/initial.json"
rc=0;sonarr_process_full_retirement 42 Fixture '{}' "$f/episodes.json" || rc=$?;[[ $rc == 1 && ! -s "$f/actions" ]]
# No active hold and no permission cannot start retirement.
reset_case continuing '[9]';jq '.seriesRetirements={}' "$WORK_STATE" >"$f/next";mv "$f/next" "$WORK_STATE"
rc=0;sonarr_process_full_retirement 42 Fixture '{}' "$f/episodes.json" || rc=$?;[[ $rc == 0 ]];! grep -q DELETE "$f/actions"
printf 'Continuing-series permission, fresh pre-removal check, cancellation timer reset, exemption override, ended/unknown status and invalid evidence safeguards passed\n'

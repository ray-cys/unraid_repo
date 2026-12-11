#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATE_FILE=$f/state;AUTOMATION_STATE_FILE=$f/actions;SONARR_QUEUE=$f/s;RADARR_QUEUE=$f/r
START_TIME=100000;ARR_AUTOMATION_ENABLED=true;AUTOMATION_MISSING_CANDIDATES_PER_APP=4
printf '{"monitor":{"sabSchedule":{"mode":"batched","lastResumeAt":100000}},"downloadLedger":{}}' >"$STATE_FILE"
printf '{"version":1,"actions":{},"observations":{},"profiles":{},"events":{},"missing":{"Sonarr":{"baselineAt":1,"baselineIds":[1,2],"surveyedAt":1,"window":"old","cursor":0,"selected":[]}}}' >"$AUTOMATION_STATE_FILE"
printf '{"records":[]}' >"$SONARR_QUEUE";cp "$SONARR_QUEUE" "$RADARR_QUEUE"
automation_api_ready(){ return 0; };runtime_budget_allows_optional_phase(){ return 0; }
automation_publish_document(){ automation_document_valid "$1" "$3" && mv "$1" "$2"; }
arr_reconciliation_connection(){ printf 'http://%s/api/v3\tfixture\n' "$1"; }
log(){ :; };debug_log(){ :; };automation_event(){ :; }
api_get(){
 printf '%s\n' "$1" >>"$f/gets"
 if [[ "$1" == *Radarr* ]];then printf '{"records":[],"totalRecords":0}' >"$3";return;fi
 [[ "${api_fails:-false}" != true ]] || return 1
 if [[ "$1" == *page=1\&* ]];then jq -n '{records:[range(1;501)|{id:.,seriesId:7}],totalRecords:501}' >"$3"
 else jq -n --argjson id "${tail_id:-501}" --argjson total "${total_override:-501}" '{records:[{id:$id,seriesId:7}],totalRecords:$total}' >"$3";fi
}
automation_prepare_missing_surveys
jq -e '.missing.Sonarr.survey.page==2 and (.missing.Sonarr.survey.records|length)==500 and .missing.Sonarr.catalogue==null and .missing.Sonarr.baselineIds==[1,2]' "$AUTOMATION_STATE_FILE" >/dev/null
[[ $(wc -l <"$f/gets") -eq 2 ]]
if automation_missing_cache Sonarr "$f/cache";then exit 1;fi
api_fails=true;START_TIME=$((START_TIME+300));automation_prepare_missing_surveys
jq -e '.missing.Sonarr.survey.page==2 and (.missing.Sonarr.survey.records|length)==500 and (.missing.Sonarr.surveyError|length)>0' "$AUTOMATION_STATE_FILE" >/dev/null
api_fails=false;START_TIME=$((START_TIME+300));automation_prepare_missing_surveys
automation_missing_cache Sonarr "$f/cache"
jq -e '.totalRecords==501 and (.records|length)==501' "$f/cache" >/dev/null
jq -e '.missing.Sonarr.baselineIds==[1,2] and .missing.Sonarr.survey.status=="complete" and .missing.Sonarr.survey.records==null' "$AUTOMATION_STATE_FILE" >/dev/null
before=$(wc -l <"$f/gets");automation_prepare_missing_surveys;[[ $(wc -l <"$f/gets") -eq $before ]]
# A refreshed catalogue is assembled page-by-page without retaining duplicate payloads.
START_TIME=$((START_TIME+AUTOMATION_MISSING_SURVEY_HOURS*3600+1));automation_prepare_missing_surveys
jq -e '.missing.Sonarr.survey.page==2' "$AUTOMATION_STATE_FILE" >/dev/null
# Same totals with repeated IDs cannot masquerade as complete coverage.
tail_id=500;automation_prepare_missing_surveys
jq -e '.missing.Sonarr.survey.page==1 and (.missing.Sonarr.survey.records|length)==0 and (.missing.Sonarr.surveyError|contains("changed"))' "$AUTOMATION_STATE_FILE" >/dev/null
tail_id=501;automation_prepare_missing_surveys;total_override=502;automation_prepare_missing_surveys
jq -e '.missing.Sonarr.survey.page==1' "$AUTOMATION_STATE_FILE" >/dev/null
unset total_override;automation_prepare_missing_surveys;automation_prepare_missing_surveys
# No search from partial coverage, outside admission, or for baseline IDs.
window_open=false;automation_window_open(){ [[ "$window_open" == true ]]; }
automation_action_budget(){ return 0; };media_recovery_app_held(){ return 1; }
automation_build_missing_candidate(){ printf '%s\n' "$2" >>"$f/builds";jq -n --argjson target "$2" '{kind:"missing-search",targetId:$target,command:{name:"EpisodeSearch",episodeIds:[$target]}}' >"$7"; }
fetch_arr_queue(){ printf '{"records":[]}' >"$4"; }
automation_submit_command(){ [[ "$window_open" == true ]] || return 1;jq -r .targetId "$1" >>"$f/posts"; }
automation_missing_searches;[[ ! -e "$f/builds" ]]
window_open=true;automation_missing_searches;[[ ! -e "$f/posts" ]]
! grep -Eq '^(1|2)$' "$f/builds"
START_TIME=$((START_TIME+300));automation_missing_searches
[[ $(wc -l <"$f/posts") -eq 4 ]]
jq -e '(.missing.Sonarr.selected|length)==4 and .missing.Sonarr.baselineIds==[1,2]' "$AUTOMATION_STATE_FILE" >/dev/null
# A discovery error cannot bypass the weekly selection cadence now that page
# retries are independent of action admission.
automation_state_update '.missing.Sonarr.surveyError="retrying discovery"'
jq '.monitor.sabSchedule.lastResumeAt+=3600' "$STATE_FILE" >"$f/new-state";mv "$f/new-state" "$STATE_FILE"
START_TIME=$((START_TIME+3600));before=$(wc -l <"$f/posts")
automation_missing_searches
[[ $(wc -l <"$f/posts") -eq $before ]]
jq -e '.missing.Sonarr.cursor==4' "$AUTOMATION_STATE_FILE" >/dev/null
# Prewarming days before a selection must not replace fresh discovery near
# the next weekly selection deadline.
automation_state_update '.missing.Sonarr.surveyedAt=$now-$age+300 | .missing.Sonarr.catalogue.completedAt=$now-86400' --argjson now "$START_TIME" --argjson age "$((AUTOMATION_MISSING_SURVEY_HOURS*3600))"
if automation_missing_cache Sonarr "$f/stale-prewarm";then exit 1;fi
automation_prepare_missing_surveys
jq -e '.missing.Sonarr.survey.page==2 and .missing.Sonarr.survey.status=="collecting"' "$AUTOMATION_STATE_FILE" >/dev/null
printf 'Incremental native pages, restart/retry safety, fresh cache, protected baseline and four-target/two-scan admission passed\n'

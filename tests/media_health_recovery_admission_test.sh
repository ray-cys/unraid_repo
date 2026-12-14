#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATE_FILE=$f/state;AUTOMATION_STATE_FILE=$f/actions
SONARR_QUEUE=$f/s;RADARR_QUEUE=$f/r;SAB_QUEUE=$f/b;SAB_TV_CATEGORY=tv;SAB_MOVIE_CATEGORY=movies
START_TIME=100000;AUTOMATION_CONTROLS_OK=true;AUTOMATION_MISSED_IMPORT_MAX_CHECKS=2;window_test=false
POLICY_STATE_FILE=$f/absent;PACK_STATE_FILE=$f/absent
jq -n --argjson now "$START_TIME" '{monitor:{sabSchedule:{valid:true,mode:"batched",observedAt:$now,nextResumeAt:($now+600)}},downloadLedger:([range(11;14)|{key:("job"+tostring),value:{id:("job"+tostring),app:"Sonarr",flowEnrolled:true,sabCompletedAt:10000,
 targets:{("episode:"+tostring):{type:"episode",seriesId:7,episodeId:.,seasonNumber:1,episodeNumber:(.-10),preFileKnown:true,preFileId:0}}}}]|from_entries)}' >"$STATE_FILE"
printf '{"records":[{"id":8,"downloadId":"owner","seriesId":7,"episodeId":11,"status":"completed","trackedDownloadStatus":"warning","trackedDownloadState":"importPending"}]}' >"$SONARR_QUEUE"
printf '{"records":[]}' >"$RADARR_QUEUE";printf '{"queue":{"slots":[]}}' >"$SAB_QUEUE"
printf '{"version":1,"actions":{},"observations":{},"profiles":{},"events":{},"missing":{}}' >"$AUTOMATION_STATE_FILE"
save_state(){ mv "$1" "$STATE_FILE"; };automation_api_ready(){ return 0; };automation_app_controls_ready(){ return 0; };runtime_budget_allows_optional_phase(){ return 0; }
automation_publish_document(){ automation_document_valid "$1" "$3" && mv "$1" "$2"; }
automation_window_open(){ [[ "$window_test" == true ]]; };automation_action_budget(){ return 0; }
arr_reconciliation_connection(){ printf 'http://test/api/v5\ttest\n'; }
missed_import_snapshot(){
 printf '%s\n' "$2" >>"$f/assessed"
 if [[ "${racing_owner:-false}" == true ]];then
  MISSED_IMPORT_NOTE_PENDING=true;MISSED_IMPORT_REASON_CODE=target_owned;MISSED_IMPORT_OWNERS='[]';MISSED_IMPORT_REASON='Tracked native job appeared during assessment';return 1
 fi
 jq -n --arg id "$2" --slurpfile s "$STATE_FILE" '{schema:1,app:"Sonarr",downloadId:$id,folder:"/downloads/job",parentId:7,parentExternalId:70,title:"Series",targets:$s[0].downloadLedger[$id].targets}' >"$3"
}
automation_submit_command(){ [[ "$window_test" == true ]] || return 1; jq -r '.downloadId+":"+.command.importMode' "$1" >>"$f/posts"; }
automation_missed_import_retries
[[ $(wc -l <"$f/assessed") -eq 2 && ! -e "$f/posts" ]]
! grep -q job11 "$f/assessed"
jq -e '.monitor.missedImports.job11.pending==true and .monitor.missedImports.job11.reasonCode=="target_owned" and .monitor.missedImports.job11.status=="waiting"' "$STATE_FILE" >/dev/null
jq -e '.observations["missed:Sonarr:job12"].runs==1' "$AUTOMATION_STATE_FILE" >/dev/null
START_TIME=$((START_TIME+300));automation_missed_import_retries
[[ ! -e "$f/posts" ]]
jq -e '.monitor.missedImports.job12.status=="ready_waiting_window" and .monitor.missedImports.job13.status=="ready_waiting_window"' "$STATE_FILE" >/dev/null
window_test=true;START_TIME=$((START_TIME+300));automation_missed_import_retries
[[ $(wc -l <"$f/posts") -eq 2 ]];grep -q 'job12:Auto' "$f/posts";grep -q 'job13:Auto' "$f/posts"
# A known owner appearing after the collection frame remains waiting, not review.
racing_owner=true;START_TIME=$((START_TIME+300));automation_missed_import_retries
jq -e '.monitor.missedImports.job12.pending==true and .monitor.missedImports.job12.status=="waiting"' "$STATE_FILE" >/dev/null
[[ $(wc -l <"$f/posts") -eq 2 ]]
# Unknown parent/pack scope is still a real guard, never guessed away.
jq '.records[0].episodeId=0' "$SONARR_QUEUE" >"$f/new";mv "$f/new" "$SONARR_QUEUE";rm -f "$TMP_DIR/native-queue-index.json"
before=$(wc -l <"$f/assessed");automation_missed_import_retries
[[ $(wc -l <"$f/assessed") -eq $before ]]
jq -e '.monitor.missedImports.job12.pending==false and .monitor.missedImports.job12.reasonCode=="unknown_queue_scope"' "$STATE_FILE" >/dev/null
# Retry-exhausted and spacing-ineligible jobs are bulk-classified before the expensive quota.
printf '{"records":[]}' >"$SONARR_QUEUE"
prepare_media_queue_index "$f/eligibility-index" "$SONARR_QUEUE" "$RADARR_QUEUE" "$SAB_QUEUE"
jq '.actions={a:{app:"Sonarr",kind:"import-retry",downloadId:"job12",startedAt:100000},b:{app:"Sonarr",kind:"import-retry",downloadId:"job12",startedAt:100000},c:{app:"Sonarr",kind:"import-retry",downloadId:"job12",startedAt:100000},d:{app:"Sonarr",kind:"import-retry",downloadId:"job13",startedAt:100000}}' "$AUTOMATION_STATE_FILE" >"$f/eligibility-actions"
cp "$f/eligibility-actions" "$AUTOMATION_STATE_FILE"
missed_import_preflight "$f/eligibility-index" "$f/eligibility-rows"
jq -se 'any(.[];.id=="job12" and .reasonCode=="retries_exhausted") and any(.[];.id=="job13" and .reasonCode=="retry_spacing") and any(.[];.id=="job11" and .status=="ready")' "$f/eligibility-rows" >/dev/null
printf 'Owned-target waiting, free assessment slots, off-window stable proof, window-only Auto submission and unknown/racing ownership holds passed\n'

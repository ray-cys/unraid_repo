#!/usr/bin/env bash
# Synthetic APIs/files only. Never reads production configuration or submits HTTP.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATE_FILE=$f/state;AUTOMATION_STATE_FILE=$f/actions
SONARR_API_ROOT=http://sonarr/api/v5;RADARR_API_ROOT=http://radarr/api/v3
SONARR_API_KEY=test;RADARR_API_KEY=test;SAB_HISTORY=$f/sab;SAB_QUEUE=$f/bq
AUTOMATION_SONARR_COMPLETE_ROOT=/downloads;AUTOMATION_RADARR_COMPLETE_ROOT=/downloads
SAB_TV_CATEGORY=tv;SAB_MOVIE_CATEGORY=movies;START_TIME=100000
SONARR_QUEUE=$f/sq;RADARR_QUEUE=$f/rq;AUTOMATION_CONTROLS_OK=true
AUTOMATION_MISSED_IMPORT_MAX_CHECKS=2;POLICY_STATE_FILE=$f/policy;PACK_STATE_FILE=$f/pack
log(){ :; };runtime_budget_allows_optional_phase(){ return 0; };automation_api_ready(){ return 0; }
media_control_tags_allow(){ [[ ${protected:-false} != true ]]; };media_recovery_app_held(){ [[ ${held:-false} == true ]]; }
folder_impl=$(declare -f missed_import_folder)
missed_import_folder(){ printf '/downloads/job\n'; };pack_source_inventory(){ cp "$f/source" "$3"; }
fetch_arr_history_by_download_id(){ cp "$f/history" "$3"; };automation_target_history(){ cp "$f/prior" "$5"; }
fetch_arr_queue(){ if [[ "$1" == Sonarr ]];then cp "$f/sq" "$4";else cp "$f/rq" "$4";fi; }
fetch_sab_queue(){ cp "$f/bq" "$1"; };fetch_sab_history(){ cp "$f/sab" "$1"; }
save_state(){ mv "$1" "$STATE_FILE"; }
automation_publish_document(){ automation_document_valid "$1" "$3" && mv "$1" "$2"; }
automation_window_open(){ [[ ${window:-true} == true ]]; };automation_action_budget(){ [[ ${budget:-true} == true ]]; }
monitor_mutation_gate(){ [[ ${maintenance:-false} != true ]]; };usr_ops_arr_reserve(){ return 0; }
usr_ops_arr_release_undispatched(){ :; };validate_arr_payload(){ return 0; }
date_to_epoch(){ if [[ "$1" =~ ^[0-9]+$ ]];then printf '%s' "$1";else printf 0;fi; }
policy_mutate(){ printf '%s' "$4" >"$f/request";printf 'POST\n' >>"$f/posts";printf '{"id":77}' >"$5"; }
api_get(){
 local url=$1 out=$3
 case "$url" in
 */qualityprofile) cp "$f/profiles" "$out";;*/customformat) printf '[]' >"$out";;
 */series/30|*/movie/30) cp "$f/owner" "$out";;
 */episode/11) cp "$f/ep11" "$out";;*/episode/12) cp "$f/ep12" "$out";;
 */episodefile/*|*/moviefile/*) cp "$f/media" "$out";;
 */manualimport*) cp "$f/preview" "$out";;
 */command/77) jq '{id:77,name:.name,body:.,status:"queued"}' "$f/request" >"$out";;
 */command) printf '[]' >"$out";;*) printf 'Unexpected fixture URL: %s\n' "$url" >&2;return 1;;esac
}
setup_case(){
 local app=$1 size=${2:-1}
 printf '{"records":[]}' >"$f/sq";cp "$f/sq" "$f/rq";printf '{"queue":{"slots":[]}}' >"$f/bq"
 printf '{"records":[],"totalRecords":0}' >"$f/prior"
 printf '[{"id":1,"minFormatScore":1000,"items":[{"allowed":true,"quality":{"id":3}}]}]' >"$f/profiles"
 printf '{"id":30,"monitored":true,"tvdbId":300,"tmdbId":300,"qualityProfileId":1,"title":"Example","seasons":[{"seasonNumber":1,"monitored":true}]}' >"$f/owner"
 for id in 11 12;do jq -nc --argjson id "$id" '{id:$id,seriesId:30,seasonNumber:1,episodeNumber:($id-10),hasFile:false,episodeFileId:0,monitored:true}' >"$f/ep$id";done
 if [[ "$app" == Radarr ]];then jq '.+{hasFile:false,movieFileId:0}' "$f/owner" >"$f/new";mv "$f/new" "$f/owner";fi
 jq -n --arg app "$app" --argjson size "$size" '{downloadLedger:{job1:{id:"job1",app:$app,flowEnrolled:true,arrGrabbedAt:1000,sabCompletedAt:10000,targets:(if $app=="Sonarr" then [range(11;11+$size)|{key:("episode:"+tostring),value:{type:"episode",seriesId:30,episodeId:.,seasonNumber:1,episodeNumber:(.-10),preFileKnown:true,preFileId:0}}]|from_entries else {"movie:30":{type:"movie",movieId:30,preFileKnown:true,preFileId:0}} end)}}}' >"$STATE_FILE"
 local category=tv;[[ "$app" != Radarr ]] || category=movies
 jq -n --arg cat "$category" '{history:{slots:[{nzo_id:"job1",status:"Completed",name:"Example",storage:"/downloads/job/video.mkv",completed:10000,category:$cat}]}}' >"$f/sab"
 jq -n --arg app "$app" --argjson size "$size" '{records:([range(11;11+$size)|{downloadId:"job1",sourceTitle:"Exact release",quality:{quality:{id:3}},eventType:"grabbed",seriesId:30,episodeId:.,movieId:30}]),totalRecords:$size}' >"$f/history"
 jq -n --argjson size "$size" '{schema:1,complete:true,folder:"/downloads/job",fingerprint:"stable",directories:[],files:[range(11;11+$size)|{relative:(tostring+".mkv"),video:true,size:10,identity:"1:2:10:4:5"}]}' >"$f/source"
 jq -n --arg app "$app" --argjson size "$size" '[range(11;11+$size)|{id:.,path:("/downloads/job/"+tostring+".mkv"),size:10,series:{id:30},movie:{id:30},episodes:[{id:.,seriesId:30,seasonNumber:1,episodeNumber:(.-10)}],quality:{quality:{id:3}},customFormatScore:1700,rejections:[]}]' >"$f/preview"
 local signature;printf '[]' >"$f/formats";signature=$(pack_profile_signature "$f/profiles" "$f/formats")
 jq -n --arg app "$app" --arg sig "$signature" --argjson now "$START_TIME" '{version:1,actions:{},observations:{},profiles:{($app):{signature:$sig,checkedAt:$now,holdUntil:0}},events:{},missing:{}}' >"$AUTOMATION_STATE_FILE"
}
setup_case Sonarr 2
missed_import_snapshot Sonarr job1 "$f/plan"
jq -e '.targets|length==2' "$f/plan" >/dev/null
# All pack videos must map once, with matching series/season/episode and no rejection.
cp "$f/preview" "$f/good-preview"
for edit in '.[0].series.id=99' '.[0].episodes[0].seasonNumber=2' '.[0].episodes[0].id=99' '.[0].rejections=[{reason:"CF rejected"}]' '.[0].customFormatScore=0' '.[0].quality.quality.id=null' '.[0].size=11' '.+ [.[0]]' '.[0].downloadId="other"' '.[0].path="/library/unowned.mkv"' '.[0:1]';do
 jq "$edit" "$f/good-preview" >"$f/preview"
 if missed_import_snapshot Sonarr job1 "$f/plan";then printf 'Unsafe preview accepted: %s\n' "$edit";exit 1;fi
done
cp "$f/good-preview" "$f/preview"
# Other active episodes are fine; exact-target/unmapped packs remain protected.
printf '{"records":[{"downloadId":"new","seriesId":30,"episodeIds":[99]}]}' >"$f/sq"
missed_import_snapshot Sonarr job1 "$f/plan"
printf '{"records":[{"downloadId":"new","seriesId":30,"episodeIds":[11]}]}' >"$f/sq"
if missed_import_snapshot Sonarr job1 "$f/plan";then exit 1;fi
printf '{"records":[]}' >"$f/sq"
printf '{"records":[{"eventType":"episodeFileDeleted"}],"totalRecords":1}' >"$f/prior"
if missed_import_snapshot Sonarr job1 "$f/plan";then exit 1;fi
printf '{"records":[],"totalRecords":0}' >"$f/prior"
jq '.downloadLedger.prior={app:"Sonarr",arrImportedAt:1,targets:{"episode:11":{seriesId:30,episodeId:11}}}' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
if missed_import_snapshot Sonarr job1 "$f/plan";then exit 1;fi
jq 'del(.downloadLedger.prior)' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
protected=true;if missed_import_snapshot Sonarr job1 "$f/plan";then exit 1;fi;protected=false
held=true;if missed_import_snapshot Sonarr job1 "$f/plan";then exit 1;fi;held=false
jq '.downloadLedger.job1.targets["episode:12"].seriesId=31' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
if missed_import_snapshot Sonarr job1 "$f/plan";then exit 1;fi
setup_case Radarr
missed_import_snapshot Radarr job1 "$f/plan"
jq -e '.app=="Radarr" and (.targets|length)==1' "$f/plan" >/dev/null
# Two independent stable observations, the real intent journal and final guard.
setup_case Sonarr 2
printf '{"schema":1,"jobs":{"job1":{"app":"Sonarr","downloadId":"job1","createdAt":1,"status":"blocked"}}}' >"$PACK_STATE_FILE"
missed_import_snapshot Sonarr job1 "$f/plan"
jq '.jobs.job1.status="manual_hold"' "$PACK_STATE_FILE" >"$f/new";mv "$f/new" "$PACK_STATE_FILE"
if missed_import_snapshot Sonarr job1 "$f/plan";then exit 1;fi
jq '.jobs.job1.status="blocked"|.jobs.job1.queueIntentAt=10' "$PACK_STATE_FILE" >"$f/new";mv "$f/new" "$PACK_STATE_FILE"
if missed_import_snapshot Sonarr job1 "$f/plan";then exit 1;fi
jq 'del(.jobs.job1.queueIntentAt)' "$PACK_STATE_FILE" >"$f/new";mv "$f/new" "$PACK_STATE_FILE"
window=false;automation_missed_import_retries;[[ ! -f "$f/posts" ]];window=true
automation_missed_import_retries
[[ ! -f "$f/posts" ]]
START_TIME=$((START_TIME+300))
automation_missed_import_retries
[[ $(wc -l <"$f/posts") -eq 1 ]]
jq -e '.jobs.job1.missedImportDelegated==true' "$PACK_STATE_FILE" >/dev/null
jq -e 'any(.actions[];.status=="accepted" and .kind=="import-retry" and .command.importMode=="Auto" and (.missedImport.targets|length)==2)' "$AUTOMATION_STATE_FILE" >/dev/null
queue_group_notification(){ printf '%s\n' "${9:-}" >>"$f/events";printf '%s\n' "$8" >>"$f/event-details"; }
record_normalized_issue(){ :; }
automation_report
[[ $(tail -n 1 "$f/events") == progress ]]
notice=$(notification_record_text '{"source":"Sonarr","issueKey":"FLOW:DOWNLOAD:job1","classification":"DOWNLOAD_FLOW_IMPORT_MISSING","severity":"INFO","title":"Example","detail":"Download ID: job1"}')
[[ "$notice" == *'WAITING'* && "$notice" == *'Recovery pending:'* && "$notice" != *'archival'* ]]
# A last-moment changed source cannot dispatch another HTTP request.
key_before=$(jq -r '.actions|keys[0]' "$AUTOMATION_STATE_FILE")
jq --arg id "$key_before" '.actions[$id]' "$AUTOMATION_STATE_FILE" >"$f/guard-action"
jq '.fingerprint="changed"' "$f/source" >"$f/new";mv "$f/new" "$f/source"
if automation_last_moment_guard "$f/guard-action" "$SONARR_API_ROOT" test;then exit 1;fi
jq '.fingerprint="stable"' "$f/source" >"$f/new";mv "$f/new" "$f/source"
# The retry shares the same per-download three-attempt count and four-hour gap.
START_TIME=$((START_TIME+300));automation_missed_import_retries
[[ $(wc -l <"$f/posts") -eq 1 ]]
# Even a completed command does not establish import. Fresh files and two scans do.
action_key=$(jq -r '.actions|keys[0]' "$AUTOMATION_STATE_FILE")
jq --arg id "$action_key" '.actions[$id]' "$AUTOMATION_STATE_FILE" >"$f/action"
START_TIME=$((START_TIME+300))
automation_followup_imports
jq -e 'all(.actions[];.outcome=="pending")' "$AUTOMATION_STATE_FILE" >/dev/null
for id in 11 12;do jq '.hasFile=true|.episodeFileId=22' "$f/ep$id" >"$f/new";mv "$f/new" "$f/ep$id";done
START_TIME=$((START_TIME+300))
jq -nc --arg added "$((START_TIME-10))" '{id:22,seriesId:30,seasonNumber:1,path:"/library/file.mkv",size:10,dateAdded:$added}' >"$f/media"
automation_followup_imports
jq -e 'all(.actions[];.outcome=="pending" and .proofRuns==1)' "$AUTOMATION_STATE_FILE" >/dev/null
jq --arg id "$action_key" '.actions[$id]' "$AUTOMATION_STATE_FILE" >"$f/action"
START_TIME=$((START_TIME+300));automation_followup_imports
jq -e 'all(.actions[];.outcome=="import_verified" and .status=="accepted" and .proofRuns==2)' "$AUTOMATION_STATE_FILE" >/dev/null
jq -e '.jobs.job1.status=="resolved"' "$PACK_STATE_FILE" >/dev/null
automation_report
[[ $(tail -n 1 "$f/events") == completed ]]
grep -q 'every 2 exact target(s)' "$f/event-details"
printf 'Missed Sonarr single/pack and Radarr import proof, source/preview/profile/identity/deletion/queue protection, stable intent submission, retry spacing and truthful two-scan completion passed\n'

# Radarr uses its native scan, with the same journal and exact movie-file proof.
rm -f "$PACK_STATE_FILE";setup_case Radarr
before_posts=$(wc -l <"$f/posts")
automation_missed_import_retries;START_TIME=$((START_TIME+300));automation_missed_import_retries
[[ $(wc -l <"$f/posts") -eq $((before_posts+1)) ]]
jq -e '.name=="DownloadedMoviesScan" and .importMode=="Auto"' "$f/request" >/dev/null
jq '.hasFile=true|.movieFileId=31' "$f/owner" >"$f/new";mv "$f/new" "$f/owner"
jq -nc --arg added "$START_TIME" '{id:31,movieId:30,path:"/library/movie.mkv",size:10,dateAdded:$added}' >"$f/media"
START_TIME=$((START_TIME+300));automation_followup_imports
jq -e 'all(.actions[];.proofRuns==1 and .outcome=="pending")' "$AUTOMATION_STATE_FILE" >/dev/null
jq '.tmdbId=999' "$f/owner" >"$f/new";mv "$f/new" "$f/owner"
START_TIME=$((START_TIME+300));automation_followup_imports
jq -e 'all(.actions[];.proofRuns==0 and .outcome=="pending")' "$AUTOMATION_STATE_FILE" >/dev/null
jq '.tmdbId=300' "$f/owner" >"$f/new";mv "$f/new" "$f/owner"
START_TIME=$((START_TIME+300));automation_followup_imports
START_TIME=$((START_TIME+300));automation_followup_imports
jq -e 'all(.actions[];.outcome=="import_verified" and .verifiedFileIds==[31])' "$AUTOMATION_STATE_FILE" >/dev/null
printf 'Radarr native Auto dispatch, two-scan file verification and changed external-identity veto passed\n'

# The real path resolver accepts a job folder or its file, never a share root,
# symlink, traversal or source outside the configured completed-download root.
if command -v python3 >/dev/null 2>&1;then
eval "$folder_impl"
timeout(){ [[ "$1" != --kill-after=* ]] || shift;shift;"$@"; }
docker(){ while [[ "$1" != python3 ]];do shift;done;"$@"; }
real_root=$(realpath "$f")/downloads
mkdir -p "$real_root/job";printf x >"$real_root/job/video.mkv"
[[ $(missed_import_folder "$real_root/job/video.mkv" "$real_root") == "$real_root/job" ]]
[[ $(missed_import_folder "$real_root/job" "$real_root") == "$real_root/job" ]]
ln -s "$real_root/job" "$real_root/alias"
for bad in "$real_root" "$real_root/alias/video.mkv" "$real_root/job/../job/video.mkv" "$f/source";do
 if missed_import_folder "$bad" "$real_root" >/dev/null;then printf 'Unsafe storage accepted: %s\n' "$bad";exit 1;fi
done
printf 'SAB file/folder storage normalization and root/symlink/traversal/outside-root protections passed\n'
else printf 'Local Python path-resolver fixture skipped; native Docker worker is checked separately\n';fi

#!/bin/bash
# Disposable folders, saved receipts and API snapshots only; no live service calls.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/tools/sab_empty_release_folders.sh"
f=$(mktemp -d /tmp/sab-empty-release.XXXXXX);f=$(realpath "$f");trap 'rm -rf "$f"' EXIT
MC_ROOT="$f/state";TMP_DIR="$f/work";SAB_COMPLETE_ROOT="$f/complete";SAB_CONTAINER_COMPLETE_ROOT=/downloads
mkdir -p "$MC_ROOT/receipts/sab" "$TMP_DIR" "$SAB_COMPLETE_ROOT/series" "$SAB_COMPLETE_ROOT/movies"
SONARR_QUEUE_FILE="$f/sonarr.json";RADARR_QUEUE_FILE="$f/radarr.json";SAB_QUEUE_FILE="$f/queue.json";SAB_HISTORY_FILE="$f/history.json"
DRY_RUN=false;SAB_EMPTY_FOLDERS_REMOVED=0;RECOVERY_DETAILS=();mover=false;API_OK=true;RACE=false
clear_refs(){ printf '{"records":[],"totalRecords":0}' >"$SONARR_QUEUE_FILE";cp "$SONARR_QUEUE_FILE" "$RADARR_QUEUE_FILE";printf '{"queue":{"slots":[]}}' >"$SAB_QUEUE_FILE";printf '[]' >"$SAB_HISTORY_FILE"; }
clear_refs
root_for_owner(){ case "$1" in Sonarr) printf '%s' "$SAB_COMPLETE_ROOT/series";;Radarr) printf '%s' "$SAB_COMPLETE_ROOT/movies";;esac; }
is_true(){ [[ "$1" == true ]]; }
mc_work_allowed(){ return 0; }
fetch_sab_history(){ [[ "$API_OK" == true ]]; }
refresh_active_state(){ [[ "$API_OK" == true ]]; }
check_mover_guard(){ [[ "$mover" == false ]] || return 20; if [[ "$RACE" == true ]];then printf new >"$race_folder/new.mkv";fi; }
log(){ printf '%s\n' "$*" >>"$f/log"; }
ops_publish_checkpoint(){ chmod 600 "$1";mv "$1" "$2"; }
receipt="$MC_ROOT/receipts/sab/source-removals.json"
add(){
 local folder="$SAB_COMPLETE_ROOT/$1" action=${2:-quarantined} source
 mkdir -p "$folder";source="$folder/video.mkv"
 [[ -e "$receipt" ]] || printf '{"schema":1,"records":{}}' >"$receipt"
 jq --arg source "$source" --arg action "$action" --argjson at "$(date +%s)" '.records[$source]={originalPath:$source,app:"Sonarr",downloadId:"abc-123",sourceAbsent:true,at:$at,action:$action}' "$receipt" >"$f/next";mv "$f/next" "$receipt"
}
add series/empty;add series/nonempty;printf keep >"$SAB_COMPLETE_ROOT/series/nonempty/file.mkv"
mkdir "$SAB_COMPLETE_ROOT/series/unregistered"
add series/nested;mkdir "$SAB_COMPLETE_ROOT/series/nested/subdir"
add series/restored restored
add series/symlink; rmdir "$SAB_COMPLETE_ROOT/series/symlink";ln -s "$SAB_COMPLETE_ROOT/series/unregistered" "$SAB_COMPLETE_ROOT/series/symlink"
DRY_RUN=true;process_empty_release_folders
[[ -d "$SAB_COMPLETE_ROOT/series/empty" && "$SAB_EMPTY_FOLDERS_REMOVED" == 0 ]]
DRY_RUN=false;process_empty_release_folders
[[ ! -e "$SAB_COMPLETE_ROOT/series/empty" && -d "$SAB_COMPLETE_ROOT/series" && "$SAB_EMPTY_FOLDERS_REMOVED" == 1 ]]
for keep in nonempty unregistered nested restored symlink;do [[ -d "$SAB_COMPLETE_ROOT/series/$keep" ]];done
jq -e --arg key "$SAB_COMPLETE_ROOT/series/empty/video.mkv" '.records[$key].emptyFolder.status=="removed"' "$receipt" >/dev/null
add series/active
printf '{"records":[{"downloadId":"other-id","outputPath":"/downloads/series/active/new.mkv"}],"totalRecords":1}' >"$SONARR_QUEUE_FILE"
process_empty_release_folders;[[ -d "$SAB_COMPLETE_ROOT/series/active" ]]
clear_refs
printf '[{"nzo_id":"abc-123","status":"Queued"}]' >"$SAB_HISTORY_FILE"
process_empty_release_folders;[[ -d "$SAB_COMPLETE_ROOT/series/active" ]]
clear_refs
printf '{"records":[],"totalRecords":1}' >"$SONARR_QUEUE_FILE"
! process_empty_release_folders;[[ -d "$SAB_COMPLETE_ROOT/series/active" ]]
clear_refs
mover=true;rc=0;process_empty_release_folders || rc=$?;[[ "$rc" == 20 && -d "$SAB_COMPLETE_ROOT/series/active" ]];mover=false
API_OK=false;! process_empty_release_folders;[[ -d "$SAB_COMPLETE_ROOT/series/active" ]];API_OK=true
race_folder="$SAB_COMPLETE_ROOT/series/active";RACE=true
process_empty_release_folders
[[ -s "$race_folder/new.mkv" && -d "$race_folder" ]];RACE=false
# Native completed-job paths authorize rmdir only after ordinary age guards.
mkdir "$SAB_COMPLETE_ROOT/series/native-history" "$SAB_COMPLETE_ROOT/series/recent"
touch -m -d '2 days ago' "$SAB_COMPLETE_ROOT/series/native-history"
epoch=$(( $(date +%s)-172800 ))
jq -n --argjson at "$epoch" '[{nzo_id:"native-123",status:"Completed",category:"tv",name:"native-history",storage:"/downloads/series/native-history/video.mkv",completed:$at},
 {nzo_id:"native-456",status:"Completed",category:"tv",name:"recent",storage:"/downloads/series/recent/video.mkv",completed:$at},
 {nzo_id:"native-restored",status:"Completed",category:"tv",name:"restored",storage:"/downloads/series/restored/video.mkv",completed:$at}]' >"$SAB_HISTORY_FILE"
process_empty_release_folders
[[ ! -e "$SAB_COMPLETE_ROOT/series/native-history" && -d "$SAB_COMPLETE_ROOT/series/recent" && -d "$SAB_COMPLETE_ROOT/series/restored" ]]
jq -e --arg path "$SAB_COMPLETE_ROOT/series/native-history" '.records[$path].status=="removed" and .records[$path].proofKind=="native-completed-job"' "$MC_ROOT/receipts/sab/empty-release-folders.json" >/dev/null
clear_refs
# Exact receipt closure must match job tuple, policy generation, target and source.
POLICY_CLEANUP_MATCHED=true
item='{"nzo_id":"abc-123","name":"Title","storage":"/downloads/series/old/video.mkv","completed":123,"category":"tv"}'
mkdir "$SAB_COMPLETE_ROOT/series/old"
jq -n --arg source "$SAB_COMPLETE_ROOT/series/old/video.mkv" --argjson item "$item" '{schema:1,records:{($source):{originalPath:$source,destination:"/quarantine/payload",action:"quarantined",sourceAbsent:true,app:"Sonarr",downloadId:"abc-123",policyStartedAt:12,targetId:34,sab:$item}}}' >"$receipt"
printf '{"startedAt":12,"targetId":34}' >"$TMP_DIR/policy-cleanup-match.json"
policy_cleanup_record(){ [[ "$1" == quarantined ]]; }
sab_cleanup_blocker(){ [[ "$4" == resolved ]]; }
sab_reconcile_quarantined_source Sonarr abc-123 "$item"
! sab_reconcile_quarantined_source Sonarr abc-123 "$(jq '.completed=124' <<<"$item")"
printf restored >"$SAB_COMPLETE_ROOT/series/old/video.mkv"
! sab_reconcile_quarantined_source Sonarr abc-123 "$item"
# Narrow CLI cannot refresh full/module production coverage.
source "$repo/user_script/media_cleanup.sh"
mc_parse_cli sab --empty-folders-only --dry-run
[[ "$MC_ROUTE" == sab && " ${MC_ARGS[*]} " == *' --empty-folders-only '* && "$MC_EFFECTIVE_DRY" == true ]]
MC_ROOT="$f/state"
printf '{"schema":1,"modules":{"sab":{"module":"sab","status":"COMPLETED","epoch":123}}}' >"$MC_ROOT/receipts/latest-module-results.json"
cp "$MC_ROOT/receipts/latest-module-results.json" "$f/prior-module.json"
printf '{"mode":"sab-empty-folders","dryRun":false,"modules":[{"module":"sab","status":"COMPLETED"}]}' >"$f/scoped.json"
mc_publish(){ mv "$1" "$2"; }
mc_publish_scoped_receipts "$f/scoped.json"
[[ $(jq -Sc . "$f/prior-module.json") == "$(jq -Sc . "$MC_ROOT/receipts/latest-module-results.json")" ]]
echo 'PASS: receipt-backed rmdir; category/nonempty/unregistered/restored/symlink protection; live refs, incomplete APIs, Mover, races and exact receipt closure'

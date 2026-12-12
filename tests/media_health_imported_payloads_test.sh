#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATE_FILE=$f/state;START_TIME=100000
mkdir "$f/receipts"
log(){ :; };prepare_sab_history_index(){ return 0; };save_state(){ mv "$1" "$STATE_FILE"; }
queue_group_notification(){ printf '%s\n' "$1" >>"$f/events"; }
SAB_HISTORY_OK=true;SONARR_QUEUE_OK=true;RADARR_QUEUE_OK=true
jq -n '{downloadLedger:{job:{app:"Sonarr",targets:{episode:{type:"episode",episodeId:11,seriesId:7,seasonNumber:1,episodeNumber:1}}}},issues:{"SAB:job":{active:true,signature:"old",notifiedSignature:"old",classification:"SAB_STRANDED_MEDIA",severity:"WARNING",firstSeen:500,lastSeen:900}},monitor:{notification:{outbox:{one:{issueKey:"SAB:job",event:"new"},two:{issueKey:"unrelated",event:"new"}}}}}' >"$STATE_FILE"
jq -n '[{nzo_id:"job",status:"Completed",name:"Release",storage:"/complete/Release",completed:1000,category:"tv"},{nzo_id:"unknown",status:"Completed",name:"Unknown",storage:"/complete/Unknown",completed:1000,category:"tv"}]' >"$f/sab-normalized-history.json"
jq -n '{version:1,receipts:{"Sonarr:job":{app:"Sonarr",downloadId:"job",conflict:false,lastImportAt:1100,sab:{nzo_id:"job",name:"Release",storage:"/complete/Release",completed:1000,category:"tv"},targets:{one:{kind:"episode",targetId:11,parentId:7,parentExternalId:70,fileId:21,pathAtImport:"/series/file.mkv",importedAt:1100,seasonNumber:1,episodeNumber:1}}}}}' >"$f/receipts/import-receipts.json"
prepare_imported_payload_index
jq -e '.job.proof=="exact-native-import-receipt" and .unknown==null' "$IMPORTED_PAYLOAD_INDEX" >/dev/null
reconcile_imported_payload_alerts
jq -e '.issues["SAB:job"].classification=="SAB_IMPORTED_PAYLOAD_PENDING" and .issues["SAB:job"].severity=="INFO" and .issues["SAB:job"].active==true and .issues["SAB:job"].notifiedSignature=="old" and .monitor.notification.outbox.one==null and .monitor.notification.outbox.two!=null and .downloadLedger.job.arrReconciledAt==null' "$STATE_FILE" >/dev/null
[[ $(wc -l <"$f/events") -eq 1 ]]
reconcile_imported_payload_alerts;[[ $(wc -l <"$f/events") -eq 1 ]]
# Source changes, conflicting receipts and partially imported packs remain unproven.
cp "$f/receipts/import-receipts.json" "$f/good"
jq '.receipts["Sonarr:job"].sab.storage="/different-source"' "$f/good" >"$f/receipts/import-receipts.json";prepare_imported_payload_index;jq -e 'length==0' "$IMPORTED_PAYLOAD_INDEX" >/dev/null
jq '.receipts["Sonarr:job"].conflict=true' "$f/good" >"$f/receipts/import-receipts.json";prepare_imported_payload_index;jq -e 'length==0' "$IMPORTED_PAYLOAD_INDEX" >/dev/null
cp "$f/good" "$f/receipts/import-receipts.json"
jq '.downloadLedger.job.targets.second={type:"episode",seriesId:7,episodeId:12,seasonNumber:1,episodeNumber:2}' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE";prepare_imported_payload_index;jq -e 'length==0' "$IMPORTED_PAYLOAD_INDEX" >/dev/null
# Prior two-scan file proof is not relabelled as an import receipt or disposal proof.
printf '{"version":1,"receipts":{}}' >"$f/receipts/import-receipts.json"
jq '.downloadLedger.job += {release:"Release",sabCompletedAt:1000,arrReconciledAt:1200,reconciliationKind:"verified-arr-file-record",reconciliationCandidateRuns:2,reconciliationLastScanOk:true,reconciliationCandidateFingerprint:("a"*64)} | .issues["SAB:job"].classification="SAB_STRANDED_MEDIA"' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
prepare_imported_payload_index
jq -e '.job.proof=="previous-two-scan-file-record" and .job.importedAt==null' "$IMPORTED_PAYLOAD_INDEX" >/dev/null
reconcile_imported_payload_alerts
jq -e '.issues["SAB:job"].classification=="SAB_RECONCILED_SOURCE_PENDING" and (.issues["SAB:job"].message|contains("does not prove this download imported"))' "$STATE_FILE" >/dev/null
jq '.downloadLedger.job.reconciliationCandidateRuns=1' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE";prepare_imported_payload_index;jq -e 'length==0' "$IMPORTED_PAYLOAD_INDEX" >/dev/null
printf 'Exact source-bound import classification, preserved delivery truth, obsolete attention removal and conflicting/partial-pack protection passed\n'

#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE=$f/state;SONARR_QUEUE=$f/sonarr;RADARR_QUEUE=$f/radarr
printf '{"downloadLedger":{"new":{"arrGrabbedAt":200}}}' >"$STATE_FILE"
printf '{"records":[{"downloadId":"new","seriesId":2,"episodeIds":[10],"status":"downloading","trackedDownloadStatus":"ok"}]}' >"$SONARR_QUEUE"
old='{"id":"old","app":"Sonarr","arrGrabbedAt":100,"targets":{"episode:10":{"type":"episode","seriesId":2,"episodeId":10}}}'
download_ledger_target_retry_active Sonarr "$old"
for bad in '.targets["episode:10"].seriesId=3' '.targets["episode:10"].episodeId=11' '.targets["episode:11"]={type:"episode",seriesId:2,episodeId:11}' '.arrGrabbedAt=300' '.targets={}';do
 record=$(jq -c "$bad" <<<"$old");if download_ledger_target_retry_active Sonarr "$record";then exit 1;fi
done
jq '.records[0].trackedDownloadStatus="warning"' "$SONARR_QUEUE" >"$f/next";mv "$f/next" "$SONARR_QUEUE"
if download_ledger_target_retry_active Sonarr "$old";then exit 1;fi
printf '{"records":[{"downloadId":"new","movieId":7,"status":"queued","trackedDownloadStatus":"ok"}]}' >"$RADARR_QUEUE"
download_ledger_target_retry_active Radarr '{"id":"old","app":"Radarr","arrGrabbedAt":100,"targets":{"movie:7":{"type":"movie","movieId":7}}}'
START_TIME=400;HISTORICAL_REVIEW_ARCHIVE_DAYS=20
record='{"source":"Sonarr","title":"Episode","classification":"DOWNLOAD_FLOW_IMPORT_MISSING","severity":"ERROR","detail":"Exact flow age: 720 minute(s)\nLast Arr queue status: downloading/ok/downloading\nReconciliation: Exact episode has no valid file"}'
text=$(notification_record_text "$record")
[[ "$text" == *'no matching import or failure'* && "$text" == *'Exact episode has no valid file'* && "$text" != *'Finding: Exact flow age'* ]]
printf 'Newer exact-target queue coverage, pack completeness, parent isolation, queue warning protection and truthful missing-import presentation passed\n'

# Partial optional work cannot retain an exact, already-proven terminal flow.
DOWNLOAD_LEDGER_SCAN_OK=false;SONARR_AUDIT_OK=true;SONARR_QUEUE_OK=true
RADARR_AUDIT_OK=true;RADARR_QUEUE_OK=true;SAB_HISTORY_OK=true;SAB_QUEUE_OK=true
printf '{"downloadLedger":{"s":{"app":"Sonarr","arrImportedAt":200},"r":{"app":"Radarr","arrReconciledAt":200,"reconciliationLastScanOk":true,"reconciliationCandidateRuns":2,"reconciliationPolicyRevision":3,"reconciliationKind":"verified-arr-file-record"},"unknown":{"app":"Sonarr"}}}' >"$STATE_FILE"
source_can_resolve Sonarr FLOW:DOWNLOAD:s
source_can_resolve Radarr FLOW:DOWNLOAD:r
if source_can_resolve Sonarr FLOW:DOWNLOAD:unknown;then exit 1;fi
if source_can_resolve Sonarr FLOW:DOWNLOAD:r;then exit 1;fi
SONARR_QUEUE_OK=false
if source_can_resolve Sonarr FLOW:DOWNLOAD:s;then exit 1;fi
SONARR_QUEUE_OK=true;SAB_HISTORY_OK=false
if source_can_resolve Radarr FLOW:DOWNLOAD:r;then exit 1;fi
printf 'Partial ledger work accepts exact terminal proof only; unknown attempts, wrong owners and unhealthy required collectors remain unresolved\n'

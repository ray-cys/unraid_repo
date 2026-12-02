#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
fixture=$(mktemp -d /tmp/pack-native-test.XXXXXX);trap 'rm -rf "$fixture"' EXIT
TMP_DIR=$fixture;STATE_DIR=$fixture;PACK_STATE_FILE=$fixture/packs
SONARR_QUEUE=$fixture/queue;SAB_QUEUE=$fixture/sab
SONARR_API_ROOT=http://fixture;SONARR_API_KEY=fixture
SONARR_QUEUE_OK=true
printf '{"schema":1,"jobs":{"job-1":{"app":"Sonarr","downloadId":"job-1","createdAt":1,"status":"blocked"}}}' >"$PACK_STATE_FILE"
printf '{"records":[]}' >"$SONARR_QUEUE";printf '{"queue":{"slots":[]}}' >"$SAB_QUEUE"
runtime_budget_allows_optional_phase(){ return 0; }
fetch_arr_history_by_download_id(){ printf '%s' '{"totalRecords":2,"records":[{"eventType":"grabbed","downloadId":"job-1","seriesId":1,"episodeId":11,"sourceTitle":"Pack"},{"eventType":"downloadFolderImported","downloadId":"job-1","seriesId":1,"episodeId":11,"data":{"fileId":"21","importedPath":"/library/video.mkv"}}]}' >"$3"; }
api_get(){ case "$1" in
*/episode/11) printf '%s' '{"id":11,"seriesId":1,"seasonNumber":1,"episodeNumber":1,"hasFile":true,"episodeFileId":21}' >"$3";;
*/episodefile/21) jq -n --argjson id "${file_id:-21}" '{id:$id,seriesId:1,seasonNumber:1,size:10,path:"/library/video.mkv"}' >"$3";;
*) return 1;;esac; }
START_TIME=1000;pack_reconcile_native_import job-1
jq -e '.jobs["job-1"].status=="observing" and .jobs["job-1"].nativeImport.runs==1' "$PACK_STATE_FILE" >/dev/null
if source_can_resolve Sonarr PACK:REVIEW:job-1;then echo "unconfirmed pack resolved";exit 1;fi
START_TIME=1100;pack_reconcile_native_import job-1
jq -e '.jobs["job-1"].nativeImport.runs==1 and .jobs["job-1"].nativeImport.at==1000' "$PACK_STATE_FILE" >/dev/null
file_id=99;START_TIME=1300
if pack_reconcile_native_import job-1;then echo 'wrong file admitted';exit 1;fi
file_id=21;pack_reconcile_native_import job-1
jq -e '.jobs["job-1"].status=="resolved" and .jobs["job-1"].nativeImport.runs==2 and (.jobs["job-1"].cleanup==null)' "$PACK_STATE_FILE" >/dev/null
source_can_resolve Sonarr PACK:REVIEW:job-1
printf '{"records":[{"downloadId":"job-1"}]}' >"$SONARR_QUEUE"
if pack_reconcile_native_import job-1;then echo 'active queue admitted';exit 1;fi
printf 'Exact native pack reconciliation: two spaced scans, wrong-file and active-queue vetoes; no fabricated cleanup passed\n'

# A committed cleanup receipt can close a stale notice without a full filesystem
# scan; invalid/unread or manually restored evidence cannot.
POLICY_STATE_FILE=$fixture/policy
printf '{"actions":{"job-1":{"status":"done","cleanup":{"status":"quarantined"}}}}' >"$POLICY_STATE_FILE"
POLICY_CLEANUP_RECEIPT_OK=false
if source_can_resolve SABnzbd SABnzbd:policy-cleanup:job-1;then exit 1;fi
POLICY_CLEANUP_RECEIPT_OK=true
source_can_resolve SABnzbd SABnzbd:policy-cleanup:job-1
jq '.actions["job-1"].cleanup.status="manual_restore"' "$POLICY_STATE_FILE" >"$fixture/next";mv "$fixture/next" "$POLICY_STATE_FILE"
if source_can_resolve SABnzbd SABnzbd:policy-cleanup:job-1;then exit 1;fi
printf 'Receipt-based resolution is independent of filesystem scan cadence; unread/restored proof stays held\n'

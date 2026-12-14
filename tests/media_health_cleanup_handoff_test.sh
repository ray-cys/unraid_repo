#!/bin/bash
# Exact native read-only preview fixture. No import or cleanup authority granted.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATE_FILE=$f/state;SAB_HISTORY=$f/history;START_TIME=100000
mkdir -p "$f/receipts";AUTOMATION_SONARR_COMPLETE_ROOT=/data/complete
printf '{"monitor":{},"issues":{"SAB:exact":{"active":true,"classification":"SAB_RECONCILED_SOURCE_PENDING"}},"downloadLedger":{"exact":{"id":"exact","app":"Sonarr","release":"Exact release","sabCompletedAt":100,"reconciliationKind":"verified-arr-file-record","reconciliationCandidateRuns":2,"reconciliationLastScanOk":true,"targets":{"episode:11":{"seriesId":2,"episodeId":11,"seasonNumber":20,"episodeNumber":7}}}}}' >"$STATE_FILE"
printf '{"history":{"slots":[{"nzo_id":"exact","name":"Exact release","completed":100,"storage":"/data/complete/job/video.mkv","category":"tv","status":"Completed"}]}}' >"$SAB_HISTORY"
preview_json='[{"path":"/data/complete/job/video.mkv","size":10,"series":{"id":2,"tvdbId":20},"episodes":[{"id":11}],"rejections":[]}]'
save_state(){ mv "$1" "$STATE_FILE"; };runtime_budget_allows_optional_phase(){ return 0; };automation_api_ready(){ return 0; }
arr_reconciliation_connection(){ printf 'http://fixture\tprivate\n'; }
api_get(){
 case "$1" in
 */episode/11) printf '{"id":11,"seriesId":2,"seasonNumber":20,"episodeNumber":7,"hasFile":true,"episodeFileId":3}' >"$3";;
 */episodefile/3) printf '{"id":3,"seriesId":2,"path":"/library/current.mkv","size":10,"dateAdded":"1970-01-01T01:00:00Z"}' >"$3";;
 */series/2) printf '{"id":2,"tvdbId":20}' >"$3";;
 */manualimport\?*) printf '%s' "$preview_json" >"$3";;*) return 1;;esac
}
monitor_refresh_cleanup_handoffs
jq -e '.monitor.cleanupHandoffs.exact|.status=="preserved_importable" and .authority=="report-only" and .targets[0].targetId==11' "$STATE_FILE" >/dev/null
jq -e '.authority=="report-only" and .downloads.exact.sab.nzo_id=="exact"' "$STATE_DIR/receipts/cleanup-handoffs.json" >/dev/null
before=$(sha256sum "$STATE_DIR/receipts/cleanup-handoffs.json");monitor_refresh_cleanup_handoffs
[[ "$before" == "$(sha256sum "$STATE_DIR/receipts/cleanup-handoffs.json")" ]]
START_TIME=$((START_TIME+21600));preview_json=$(jq '.[0].rejections=[{reason:"notCustomFormatUpgrade"}]' <<<"$preview_json")
monitor_refresh_cleanup_handoffs;jq -e '.monitor.cleanupHandoffs.exact.status=="native_nonupgrade_review" and .monitor.cleanupHandoffs.exact.authority=="report-only"' "$STATE_FILE" >/dev/null
# Wrong native identity cannot refresh or replace the earlier exact advisory.
START_TIME=$((START_TIME+21600));preview_json=$(jq '.[0].episodes[0].id=12' <<<"$preview_json")
monitor_refresh_cleanup_handoffs;jq -e '.monitor.cleanupHandoffs.exact.checkedAt==121600' "$STATE_FILE" >/dev/null
printf 'Exact target/SAB binding, importable-source preservation, non-upgrade report-only scope, unchanged receipt reuse and wrong-identity refusal passed\n'

MEDIA_CLEANUP_BLOCKERS_FILE="$f/absent"
START_TIME=100000
# Use the real rendering snapshot: advisory context survives projection and does
# not collapse into generic owner/size text or a manual-review instruction.
jq '.monitor.cleanupHandoffs.exact.status="preserved_importable" | .monitor.cleanupHandoffs.exact.checkedAt=100000' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
prepare_monitor_reporting_snapshot
record=$(monitor_reporting_context '{"issueKey":"SAB:exact","source":"SABnzbd","title":"Exact episode","classification":"SAB_RECONCILED_SOURCE_PENDING","severity":"INFO","event":"new","detail":"Owner: Sonarr\nRemaining: 1 GB"}')
rendered=$(notification_record_text "$record")
[[ "$rendered" == *'not proven redundant'* && "$rendered" == *'no forced import, quarantine or library deletion'* && "$rendered" != *'Review the stated finding'* ]]
printf 'Retained-copy advisory remains concise and explicit through the real reporting snapshot and mail formatter\n'

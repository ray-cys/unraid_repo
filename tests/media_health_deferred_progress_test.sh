#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE=$f/state;DOWNLOAD_LEDGER_RECONCILIATION_RESULTS_FILE=$f/results
START_TIME=$(date +%s)
save_state(){ mv "$1" "$STATE_FILE"; }
log(){ :; };download_ledger_can_evaluate(){ return 0; }
collect_targeted_history_identities(){ :; };update_download_ledger_state(){ :; }
record_exact_history_reconciliation(){ return 1; };record_inactive_target_reconciliation(){ return 1; }
queue_download_reconciliation_notifications(){ :; }
fetch_arr_history_by_download_id(){ printf '%s\n' "$2" >>"$f/checked";printf '{"records":[]}' >"$3"; }
record_arr_database_file_reconciliation(){
  # A subsequent stronger proof overrides an intermediate negative check;
  # replaying that negative must not reset a prior confirmation.
  write_download_reconciliation_result "$1" "$2" true false "" "" INFO "" 'Intermediate negative' ''
  write_download_reconciliation_result "$1" "$2" true true verified-arr-file-record DOWNLOAD_FLOW_RECONCILED_FILE INFO "file:$1" 'Exact file proof' 'Fixture only'
}
checks=0;limit=2
runtime_budget_allows_optional_phase(){ checks=$((checks+1));((checks<=limit)); }
jq -n --argjson now "$START_TIME" '{monitor:{},issues:{},downloadLedger:(["a","b","c"]|map({key:.,value:{id:.,app:"Sonarr",flowEnrolled:true,sabCompletedAt:($now-86400),reconciliationCandidateRuns:0}})|from_entries)}' >"$STATE_FILE"
rc=0;perform_download_ledger_reconciliation || rc=$?
[[ $rc == 75 && $(cat "$f/checked") == $'a\nb' ]]
jq -e '.downloadLedger.a.reconciliationCandidateRuns==1 and .downloadLedger.b.reconciliationCandidateRuns==1 and .downloadLedger.c.reconciliationCandidateRuns==0 and .monitor.workProgress.reconciliation.checked==2' "$STATE_FILE" >/dev/null
# Confirmation results are not lost or applied twice when the budget ends.
START_TIME=$((START_TIME+300));checks=0;: >"$f/checked";rc=0
perform_download_ledger_reconciliation || rc=$?
[[ $rc == 75 && $(cat "$f/checked") == $'a\nb' ]]
jq -e '.downloadLedger.a.arrReconciledAt>0 and .downloadLedger.b.arrReconciledAt>0' "$STATE_FILE" >/dev/null
START_TIME=$((START_TIME+300));checks=0;: >"$f/checked"
perform_download_ledger_reconciliation
[[ $(cat "$f/checked") == c ]]
jq -e '.downloadLedger.c.reconciliationCandidateRuns==1' "$STATE_FILE" >/dev/null
# Failed API checks also advance attempt age, preventing oldest failures starving
# untouched downloads. They never become positive proof or clear an issue.
START_TIME=$((START_TIME+300));checks=0;limit=1
jq '.downloadLedger|=with_entries(.value|=del(.arrReconciledAt,.reconciliationLastAttemptAt,.reconciliationLastCheckedAt,.reconciliationCandidateRuns))' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
fetch_arr_history_by_download_id(){ printf '%s\n' "$2" >>"$f/checked";return 1; }
: >"$f/checked";rc=0;perform_download_ledger_reconciliation || rc=$?;[[ $rc == 75 ]]
START_TIME=$((START_TIME+300));checks=0;: >"$f/checked";rc=0
perform_download_ledger_reconciliation || rc=$?
[[ $rc == 75 && $(cat "$f/checked") == b ]]
jq -e '.downloadLedger.a.reconciliationLastScanOk==false and (.downloadLedger.a.arrReconciledAt // 0)==0' "$STATE_FILE" >/dev/null
# A newly recorded native import for the same exact target wakes an older
# attempt before its hourly retry. The receipt only prioritizes checking;
# failed API proof still cannot reconcile it.
START_TIME=$((START_TIME+300));checks=0;limit=1;: >"$f/checked"
jq --argjson now "$START_TIME" '.downloadLedger.a.targets={x:{type:"episode",seriesId:7,episodeId:9}}|
 .downloadLedger.a.reconciliationLastCheckedAt=($now-600)|.downloadLedger.a.reconciliationLastAttemptAt=($now-600)|.downloadLedger.a.reconciliationLastScanOk=true|
 .downloadLedger.b|=del(.reconciliationLastAttemptAt,.reconciliationLastCheckedAt)|
 .downloadLedger.c={id:"c",app:"Sonarr",flowEnrolled:true,arrImportedAt:($now-1),targets:{x:{type:"episode",seriesId:7,episodeId:9}}}' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
rc=0;perform_download_ledger_reconciliation || rc=$?
[[ $(cat "$f/checked") == a ]]
jq -e '(.downloadLedger.a.arrReconciledAt // 0)==0 and .downloadLedger.a.reconciliationLastScanOk==false' "$STATE_FILE" >/dev/null
# A partial scan cannot omit retained errors from health totals.
jq --argjson now "$START_TIME" '.issues={old:{active:true,severity:"ERROR",classification:"DOWNLOAD_FLOW_IMPORT_MISSING",lastSeen:($now-300)},event:{active:true,severity:"ERROR",classification:"ARR_DOWNLOAD_FAILED_HISTORY",lastSeen:$now},cleared:{active:false,severity:"ERROR",classification:"DOWNLOAD_FLOW_IMPORT_MISSING"}}' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
refresh_active_issue_totals
[[ $TOTAL_ISSUES == 2 && $ERROR_COUNT == 2 && $EVENT_ONLY_ERROR_COUNT == 1 && $RETAINED_UNCHECKED_ISSUE_COUNT == 1 ]]
printf 'Deferred proof checkpointing, separate-scan confirmations, later-candidate completion and failed-API fairness passed\n'

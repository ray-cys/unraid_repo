#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE=$f/state;SEEN_ISSUES_FILE=$f/seen;: >"$SEEN_ISSUES_FILE"
save_state(){ mv "$1" "$STATE_FILE"; }
printf '{"monitor":{},"downloadLedger":{"a":{"id":"a","app":"Sonarr","flowEnrolled":true},"b":{"id":"b","app":"Radarr","flowEnrolled":true},"c":{"id":"c","app":"Sonarr","flowEnrolled":true}}}' >"$STATE_FILE"
# Simulate a partial scan with no application mutation or notification.
checks=0;limit=2
runtime_budget_allows_optional_phase(){ checks=$((checks+1)); ((checks<=limit)); }
download_ledger_can_evaluate(){ printf '%s\n' "$record_id" >>"$f/visited";return 1; }
rc=0;process_download_ledger_issues || rc=$?
[[ $rc == 75 && $(cat "$f/visited") == $'a\nb' ]]
jq -e '.monitor.downloadLedgerIssueCursor=="b"' "$STATE_FILE" >/dev/null
# Next invocation completes the remaining record; unchanged reviewed rows are
# carried seen without repeating the expensive presentation work.
checks=0;limit=20;: >"$f/visited"
process_download_ledger_issues
[[ $(cat "$f/visited") == c ]]
jq -e '.monitor.downloadLedgerIssueCursor==""' "$STATE_FILE" >/dev/null
# Changes bypass the stable-issue cache immediately; unchanged native checks
# are not replayed just to reproduce the same historical notice.
jq '.downloadLedger.a.reconciliationLastReason="Changed proof"' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
checks=0;limit=20;: >"$f/visited";process_download_ledger_issues
[[ $(cat "$f/visited") == a ]]
# Zero budget retains the last checkpoint rather than resetting to the first ID.
jq '.monitor.downloadLedgerIssueCursor="b"' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
START_TIME=$((START_TIME+MONITOR_EXPECTED_INTERVAL_MINUTES*180+1))
checks=0;limit=0;rc=0;process_download_ledger_issues || rc=$?
[[ $rc == 75 ]];jq -e '.monitor.downloadLedgerIssueCursor=="b"' "$STATE_FILE" >/dev/null
# Fresh SAB/Arr queue observations belong to live queue monitoring, not the
# historical missed-import/vanished workflow. Cosmetic title changes do not
# invalidate a stable historical evaluation.
START_TIME=$((START_TIME+300));checks=0;limit=20
jq --argjson now "$START_TIME" '.downloadLedger.a.title="Friendly title"|.downloadLedger.a.sabQueueLastSeen=$now|.downloadLedger.b.arrQueueLastSeen=$now' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
: >"$f/visited";process_download_ledger_issues
[[ $(cat "$f/visited") == c ]]
jq '.downloadLedger.c.title="Updated display title"' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
: >"$f/visited";checks=0;process_download_ledger_issues
[[ ! -s "$f/visited" ]]
# Empty ledgers complete normally without requiring a preexisting cache object.
printf '{"monitor":{},"downloadLedger":{}}' >"$STATE_FILE"
process_download_ledger_issues
jq -e '.monitor.workProgress.ledgerIssues.checked==0 and .monitor.workProgress.ledgerIssues.deferred==false' "$STATE_FILE" >/dev/null
# Actual invalid evidence remains a failure, not a successful/deferred scan.
printf 'invalid json' >"$STATE_FILE"
rc=0;process_download_ledger_issues 2>"$f/error" || rc=$?
[[ $rc == 1 ]]
printf 'Ledger budget deferral, resumable fairness, empty-budget checkpoint and genuine failure separation passed\n'

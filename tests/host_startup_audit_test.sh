#!/bin/bash
# Isolated contracts: no Docker, real schedule edits, host emails or boot markers.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d);trap 'rm -rf "$fixture"' EXIT
source "$repo/user_script/host_startup_audit.sh"
RAM_DIR="$fixture/ram";STATE_DIR="$fixture/durable";STATUS_DIR="$fixture/status";VAULT_MOUNT="$fixture"
STATE_EXPORT_LOCK="$fixture/export.lock";USR_OPS_EXECUTION_ROOT="$fixture/execution";USR_OPS_EXECUTION_PERSISTENT_ROOT="$fixture/execution-copy";USR_OPS_VAULT_MOUNT="$fixture"
export STATE_EXPORT_LOCK USR_OPS_EXECUTION_ROOT USR_OPS_EXECUTION_PERSISTENT_ROOT USR_OPS_VAULT_MOUNT
mountpoint(){ [[ "${FIXTURE_MOUNTED:-true}" == true ]]; }
WORK="$fixture/work";mkdir -p "$WORK" "$RAM_DIR" "$STATE_DIR" "$STATUS_DIR"
REPORT_ROOT="$STATE_DIR";BOOT=fixture-1;START=$SECONDS
for condition in READY FAILED PENDING UNVERIFIED DEFERRED;do
 sa_row sample "$condition" 'fixture evidence' >"$WORK/rows"
 jq -s . "$WORK/rows" >"$WORK/checks.json"
 sa_report
 case "$condition" in READY) wanted=READY;;FAILED) wanted=ATTENTION;;*) wanted=INCOMPLETE;;esac
 jq -e --arg wanted "$wanted" '.status==$wanted' "$WORK/report.json" >/dev/null
done
export STARTUP_FIXTURE_ROOT="$fixture"
cat >"$fixture/notify" <<'NOTIFY'
#!/bin/bash
[[ ! -f "$STARTUP_FIXTURE_ROOT/fail-notification" ]] || exit 1
printf 'accepted\n' >>"$STARTUP_FIXTURE_ROOT/mail-count"
NOTIFY
chmod +x "$fixture/notify";NOTIFY_BIN="$fixture/notify"
sa_store "$WORK/report.json" true
sa_deliver;sa_deliver
[[ $(wc -l <"$fixture/mail-count") == 1 ]]
jq -e '.notification.status=="accepted"' "$STATE_DIR/receipts/report-latest.json" >/dev/null
# A new boot preserves the previous report and queues unsuccessful delivery.
BOOT=fixture-2;sa_report;sa_store "$WORK/report.json" true
touch "$fixture/fail-notification"
if sa_deliver;then exit 1;fi
jq -e '.notification.status=="pending"' "$RAM_DIR/report-latest.json" >/dev/null
jq -e '.bootId=="fixture-1"' "$STATE_DIR/receipts/report-previous.json" >/dev/null
rm "$fixture/fail-notification"
jq '.notification.lastAttemptAt=0' "$RAM_DIR/report-latest.json" >"$fixture/reset"
sa_store "$fixture/reset";sa_deliver
[[ $(wc -l <"$fixture/mail-count") == 2 ]]
# Export exclusion protects persistent evidence; the current result survives in RAM.
exec {export_fd}>"$STATE_EXPORT_LOCK";flock -x "$export_fd"
BOOT=fixture-3;sa_report;sa_store "$WORK/report.json" true
jq -e '.bootId=="fixture-3"' "$RAM_DIR/report-latest.json" >/dev/null
jq -e '.bootId=="fixture-2"' "$STATE_DIR/receipts/report-latest.json" >/dev/null
exec {export_fd}>&-
sa_store "$RAM_DIR/report-latest.json"
jq -e '.bootId=="fixture-3"' "$STATE_DIR/receipts/report-latest.json" >/dev/null
[[ $(find "$STATE_DIR/receipts" -maxdepth 1 -name 'report-*.json'|wc -l) == 2 ]]
FIXTURE_MOUNTED=false;STATE_DIR="$fixture/absent-pool/state";sa_store "$RAM_DIR/report-latest.json"
[[ ! -e "$STATE_DIR" ]];FIXTURE_MOUNTED=true
# Missing collector inventory is uncertainty, not a proven broken RAM mount.
RAM_BINDINGS="$fixture/no-bindings.json"
sa_ram >"$fixture/ram-unknown.json"
jq -e '.status=="UNVERIFIED"' "$fixture/ram-unknown.json" >/dev/null
# A stuck worker is stopped and becomes unverified rather than blocking the run.
cat >"$fixture/slow.sh" <<'SLOW'
#!/bin/bash
sleep 30 & child=$!
printf '%s\n' "$child" >"$STARTUP_FIXTURE_ROOT/slow-child"
wait "$child"
SLOW
SA_SCRIPT="$fixture/slow.sh";PROBE_SECONDS=1;MAX_PROBE_WORKERS=1;DEADLINE=$((SECONDS+5))
sa_launch bounded
jq -e '.status=="UNVERIFIED"' "$WORK/bounded.jsonl" >/dev/null
[[ -s "$fixture/slow-child" ]]
if kill -0 "$(cat "$fixture/slow-child")" 2>/dev/null;then
 sleep .2
 ! kill -0 "$(cat "$fixture/slow-child")" 2>/dev/null
fi
printf 'Outcome, delivery dedup/retry, two-report retention, export exclusion, missing-pool and bounded-worker fixtures passed\n'
# Entire startup flow: stable observations finish early; a second invocation skips.
export STARTUP_REPO="$repo"
bash <<'FLOW'
 set -euo pipefail
 fixture="$STARTUP_FIXTURE_ROOT"
 source "$STARTUP_REPO/user_script/host_startup_audit.sh"
 STATE_EXPORT_LOCK="$fixture/export.lock"
 RAM_DIR="$fixture/flow-ram";STATE_DIR="$fixture/flow-vault";STATUS_DIR="$fixture/flow-status";VAULT_MOUNT="$fixture"
 NOTIFY_BIN="$fixture/notify";INITIAL_SETTLE_SECONDS=0;POLL_SECONDS=1;DECISION_SECONDS=30
 mountpoint(){ return 0; }
 sa_round(){ printf '[]' >"$WORK/inventory.json";printf '[]' >"$WORK/expected.json";printf 'observed\n' >>"$fixture/rounds";printf '[{"id":"sample","status":"READY","detail":"verified","source":"fixture"}]' >"$WORK/checks.json"; }
 main
 [[ $(wc -l <"$fixture/rounds") == 2 ]]
 jq -e '.status=="READY" and .duration_seconds<10 and .notification.status=="accepted"' "$STATE_DIR/receipts/report-latest.json" >/dev/null
 main
 [[ $(wc -l <"$fixture/rounds") == 2 ]]
FLOW
printf 'Two stable observations, early finish, per-boot deduplication and execution receipts passed\n'

# The real native parser stops at the first executable line: metadata must be
# leading comment directives, before the side-effect-free release lookup.
if [[ -r /usr/local/emhttp/plugins/user.scripts/helpers.php ]];then
 php -r 'require "/usr/local/emhttp/plugins/user.scripts/helpers.php";echo json_encode(getScriptVariables($argv[1]));' "$repo/user_script/host_startup_audit.sh" >"$fixture/native-flags.json"
 jq -e '.arrayStarted==true and .backgroundOnly==true and .clearLog==true' "$fixture/native-flags.json" >/dev/null
 printf 'Native User Scripts startup/background/log flags recognised before release lookup\n'
fi

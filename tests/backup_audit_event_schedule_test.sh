#!/usr/bin/env bash
# Event-clock fixtures; no native schedule edits, producer runs or notifications.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/backup_health_audit.sh"
f=$(mktemp -d /tmp/audit-event-clock.XXXXXX);trap 'rm -rf -- "$f"' EXIT
AUDIT_CATALOG_FILE="$f/catalog.json";AUDIT_USER_SCRIPTS_RUNTIME_ROOT="$f/native";mkdir -p "$f/native"
fixture_boot_at=1000;NOW=5000
audit_execution_boot_epoch(){ printf '%s\n' "$fixture_boot_at"; }
job(){ jq -n --arg frequency "$1" --argjson event "$2" '{valid:true,jobs:{one:{name:"host_startup_audit",role:"host_startup_audit",present:true,enabled:true,event:$event,frequency:$frequency,cron:"*/5 * * * *"}}}' >"$AUDIT_CATALOG_FILE"; }
job boot true;printf booted >"$f/native/booted";touch -d @2000 "$f/native/booted"
# Installation after first array start is prospective, even days later.
[[ $(audit_execution_window host_startup_audit 3000 600|jq -r .cutoff) == 0 ]]
# A genuinely observed trigger becomes due only after its finish grace.
[[ $(audit_execution_window host_startup_audit 1500 600|jq -r .cutoff) == 2000 ]]
NOW=2500
[[ $(audit_execution_window host_startup_audit 1500 600|jq -r .cutoff) == 0 ]]
NOW=11000;fixture_boot_at=9000
[[ $(audit_execution_window host_startup_audit 1500 600|jq -r .cutoff) == 0 ]]
touch -d @10000 "$f/native/booted"
[[ $(audit_execution_window host_startup_audit 1500 600|jq -r .cutoff) == 10000 ]]
# A schedule newly changed to boot must not inherit earlier trigger debt.
[[ $(audit_execution_window host_startup_audit 10500 600|jq -r .cutoff) == 0 ]]
# No repeat deadline is invented for start/stop jobs without launcher evidence.
for frequency in start stop;do job "$frequency" true;[[ $(audit_execution_window host_startup_audit 1500 600|jq -r .cutoff) == 0 ]];done
mkdir -p "$f/native/tmpScripts/host_startup_audit";printf script >"$f/native/tmpScripts/host_startup_audit/script";touch -d @10000 "$f/native/tmpScripts/host_startup_audit/script"
[[ $(audit_execution_window host_startup_audit 1500 600|jq -r .cutoff) == 10000 ]]
job custom true
[[ $(audit_execution_window host_startup_audit 1500 600|jq -r .cutoff) == 9000 ]]
# Ordinary cron jobs keep the existing two-occurrence calculation.
job custom false
usr_scripts_due_window(){ [[ "$5" == 288000 ]] && printf '{"cutoff":4500,"lastDue":4800}\n'; }
[[ $(audit_execution_window host_startup_audit 1500 600|jq -r .cutoff) == 4500 ]]
printf 'Prospective boot/event eligibility, finish grace, reboot, schedule change and cron delegation passed\n'
# Exercise the complete receipt checker on Linux, including preserved real faults.
if [[ -r /proc/sys/kernel/random/boot_id ]];then
    STATE_DIR="$f/state";STATUS_DIR="$f/status";mkdir -p "$STATE_DIR/receipts" "$STATUS_DIR"
    USR_OPS_EXECUTION_ROOT="$f/execution";USR_OPS_DELIVERY_ROOT="$f/outbox";USR_OPS_DELIVERY_RAM_ROOT="$f/ram-outbox";mkdir -p "$USR_OPS_EXECUTION_ROOT"
    MEDIA_HEALTH_STATE_DIR="$f/no-health";audit_script_active(){ return 1; };audit_log(){ :; };sleep(){ :; }
    execution_finding(){ FINDINGS+=("$2"); }
    job boot true;NOW=5000;fixture_boot_at=1000;touch -d @2000 "$f/native/booted"
    jq -n '{schema:1,scripts:{host_startup_audit:{firstSeen:3000}}}' >"$STATE_DIR/receipts/execution-inventory.json"
    FINDINGS=();audit_script_executions;[[ ${#FINDINGS[@]} == 0 ]]
    # Native trigger after enrollment, with grace elapsed, really is overdue.
    touch -d @4000 "$f/native/booted"
    FINDINGS=();audit_script_executions;[[ "${FINDINGS[*]}" == *'no completion receipt after its observed native startup/array event'* ]]
    boot=$(cat /proc/sys/kernel/random/boot_id)
    jq -n --arg boot "$boot" '{schema:1,boot:$boot,executionStatus:"COMPLETED",startedAt:4000,lastCompletedAt:4001,finishedAt:4001,lastExitCode:0}' >"$USR_OPS_EXECUTION_ROOT/host_startup_audit.json"
    FINDINGS=();audit_script_executions;[[ ${#FINDINGS[@]} == 0 ]]
    jq '.executionStatus="FAILED"|.lastExitCode=2' "$USR_OPS_EXECUTION_ROOT/host_startup_audit.json" >"$f/next";mv "$f/next" "$USR_OPS_EXECUTION_ROOT/host_startup_audit.json"
    FINDINGS=();audit_script_executions;[[ "${FINDINGS[*]}" == *'latest execution failed (exit=2)'* ]]
    jq '.executionStatus="RUNNING"|.pid=999999999|.processStart="not-live"' "$USR_OPS_EXECUTION_ROOT/host_startup_audit.json" >"$f/next";mv "$f/next" "$USR_OPS_EXECUTION_ROOT/host_startup_audit.json"
    FINDINGS=();audit_script_executions;[[ "${FINDINGS[*]}" == *'recorded execution ended without a completion receipt'* ]]
    rm "$USR_OPS_EXECUTION_ROOT/host_startup_audit.json"
    jq '.scripts.host_startup_audit.scheduleIdentity=["changed"]' "$STATE_DIR/receipts/execution-inventory.json" >"$f/next";mv "$f/next" "$STATE_DIR/receipts/execution-inventory.json"
    FINDINGS=();audit_script_executions;[[ ${#FINDINGS[@]} == 0 ]]
    [[ $(jq -r '.scripts.host_startup_audit.scheduleSeenAt' "$STATE_DIR/receipts/execution-inventory.json") == "$NOW" ]]
    printf 'Native event absence, completed/failed/interrupted receipts and changed schedule enrollment passed\n'
fi

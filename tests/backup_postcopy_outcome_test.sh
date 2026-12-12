#!/usr/bin/env bash
# Isolated filesystem/receipt fixtures; no SSH, backup, media or notification.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d /tmp/backup-postcopy.XXXXXX);fixture=$(realpath "$fixture")
trap 'rm -rf -- "$fixture"' EXIT
export repo fixture
bash <<'CALLER'
set -euo pipefail
source "$repo/user_script/backup_media_remote.sh"
mkdir -p "$fixture/pool/receipts" "$fixture/work"
ln -s "$fixture/pool" "$fixture/share"
LOG_DIR="$fixture/share";LOG_FILE="$fixture/caller.log";BACKUP_TMP="$fixture/work"
MEDIA_RESTORE_DRILL_ENABLED=true;MEDIA_DRILL_SCRIPT="$fixture/worker"
BACKUP_JOBS=('Media|/mnt/user/media/|/mnt/user/media/||')
TRANSPORT_OPTIONS=(-o BatchMode=yes);REMOTE=root@iss;LEASE_TOKEN=fixture;RUN_STAMP=fixture
backup_lease_alive(){ return 0; };backup_phase(){ :; };log(){ :; }
cat >"$MEDIA_DRILL_SCRIPT" <<'WORKER'
#!/bin/bash
set -euo pipefail
[[ "$1" == --media-mirror-plan && "$3" == "$(realpath -m "$3")" ]]
jq -n --arg run "$(jq -r .run "$2")" '{schema:1,run:$run,status:"OK",verified:1,bytes:12,reason:"Sample verified",files:[]}' >"$3"
[[ "${WORKER_FAIL:-false}" != true ]]
WORKER
media_mirror_drill
[[ "$MD_STATUS" == OK && -f "$fixture/pool/receipts/media-restore-latest.json" ]]
# Successful JSON cannot override a failed worker exit.
export WORKER_FAIL=true
if media_mirror_drill;then echo 'Worker failure accepted';exit 1;fi
[[ "$MD_STATUS" == UNVERIFIED ]]
CALLER
bash <<'AUDIT'
set -euo pipefail
source "$repo/user_script/backup_health_audit.sh"
STATUS_DIR="$fixture/status";mkdir -p "$STATUS_DIR"
record="$fixture/execution.json"
printf '{"executionStatus":"FAILED","lastExitCode":1,"startedAt":1000,"lastCompletedAt":2000}' >"$record"
printf '{"name":"backup_media_remote","status":"WARNING","phase":"notification","epoch":2000,"copy":"OK","verification":"rsync_transfer_verified","retention":"OK","notification":"sent","shutdown":"offline_observed","mediaRestore":{"status":"UNVERIFIED"},"summary":"verbose performance and CPU diagnostics"}' >"$STATUS_DIR/backup_media_remote.json"
printf '{"schema":2,"name":"backup_media_remote","status":"OK","epoch":1900,"startedAt":1000,"copy":"OK","verification":"rsync_transfer_verified","jobs":[{"exitCode":0}]}' >"$STATUS_DIR/backup_media_remote.last-success.json"
message=$(audit_media_postcopy_outcome "$record")
[[ "$message" == *'Backup copied and transfer-verified'* && "$message" == *'restore sample was not completed'* && "$message" == *'ISS shutdown observed'* ]]
[[ "$message" != *'CPU'* && ${#message} -lt 350 ]]
# Identical unverified-sample reminders wait for the next actual native slot.
mkdir -p "$STATUS_DIR/execution";cp "$record" "$STATUS_DIR/execution/backup_media_remote.json"
AUDIT_CATALOG_FILE="$fixture/catalog.json"
printf '{"jobs":[{"name":"backup_media_remote","role":"backup_media_remote","present":true,"enabled":true,"event":false}]}' >"$AUDIT_CATALOG_FILE"
NOW=2500;LAST_DUE=1000;REMINDER_SECONDS=1000
usr_scripts_due_window(){ jq -nc --argjson due "$LAST_DUE" '{lastDue:$due}'; }
audit_log(){ :; }
message=$(audit_media_postcopy_outcome "$record")
[[ "$message" == 'WAITING FOR SCHEDULED RETRY'* ]]
FINDINGS=("backup_media_remote: $message")
if audit_notification_due WARNING same same 0;then echo 'Premature daily reminder';exit 1;fi
audit_notification_due WARNING new old "$NOW"
LAST_DUE=2100
[[ $(audit_media_postcopy_outcome "$record") == 'SCHEDULED RETRY DUE'* ]]
audit_notification_due WARNING same same 0
LAST_DUE=1000
FINDINGS+=("Another protection failure")
audit_notification_due WARNING same same 0
FINDINGS=("backup_media_remote: $message")
jq '.jobs[0].enabled=false' "$AUDIT_CATALOG_FILE" >"$fixture/next";mv "$fixture/next" "$AUDIT_CATALOG_FILE"
audit_notification_due WARNING same same 0
for mutation in '.epoch=900' '.startedAt=9990' '.jobs[0].exitCode=23' '.copy="FAILED"';do
 cp "$STATUS_DIR/backup_media_remote.last-success.json" "$fixture/original"
 jq "$mutation" "$fixture/original" >"$STATUS_DIR/backup_media_remote.last-success.json"
 if audit_media_postcopy_outcome "$record";then echo 'Unrelated/failed copy evidence accepted';exit 1;fi
 cp "$fixture/original" "$STATUS_DIR/backup_media_remote.last-success.json"
done
# A later verified restore is a resolved condition, never stdout finding text.
jq '.+{runId:"copy-1",policySha256:"policy-1"}' "$STATUS_DIR/backup_media_remote.last-success.json" >"$fixture/next";mv "$fixture/next" "$STATUS_DIR/backup_media_remote.last-success.json"
jq '.mediaRestore={status:"OK",epoch:2400,sourceRunId:"copy-1",policySha256:"policy-1",opportunistic:true,resolvedPreviousUnverified:true}' "$STATUS_DIR/backup_media_remote.json" >"$fixture/next";mv "$fixture/next" "$STATUS_DIR/backup_media_remote.json"
audit_log(){ printf 'LOG: %s\n' "$*"; }
message=$(audit_media_postcopy_outcome "$record")
[[ -z "$message" ]]
# Exercise the caller: resolved proof must not become a blank/log-line finding.
STATE_DIR="$fixture/audit";mkdir -p "$STATE_DIR/receipts" "$fixture/pending"
USR_OPS_EXECUTION_ROOT="$STATUS_DIR/execution"
USR_OPS_DELIVERY_ROOT="$fixture/pending";USR_OPS_DELIVERY_RAM_ROOT="$fixture/pending"
MEDIA_HEALTH_STATE_DIR="$fixture/monitor"
jq '.schema=1' "$record" >"$USR_OPS_EXECUTION_ROOT/backup_media_remote.json"
jq '.jobs[0].enabled=true' "$AUDIT_CATALOG_FILE" >"$fixture/next";mv "$fixture/next" "$AUDIT_CATALOG_FILE"
usr_scripts_due_window(){ printf '{"cutoff":0,"lastDue":1000}'; }
audit_script_active(){ return 1; }
FINDINGS=()
audit_script_executions >"$fixture/resolved-audit.log"
[[ ${#FINDINGS[@]} == 0 ]]
grep -q 'Later restore sample verified' "$fixture/resolved-audit.log"
# Matching an older copy must not hide a newer failed invocation.
printf '{"executionStatus":"FAILED","lastExitCode":1,"startedAt":3000,"lastCompletedAt":4000}' >"$fixture/new-execution.json"
if audit_media_postcopy_outcome "$fixture/new-execution.json";then echo 'Older restore hid a newer failure';exit 1;fi
for mutation in '.mediaRestore.policySha256="other"' '.mediaRestore.sourceRunId="other"' '.mediaRestore.epoch=9999' '.mediaRestore.resolvedPreviousUnverified=false';do
 cp "$STATUS_DIR/backup_media_remote.json" "$fixture/native-original"
 jq "$mutation" "$fixture/native-original" >"$STATUS_DIR/backup_media_remote.json"
 if audit_media_postcopy_outcome "$record";then echo 'Unproven restore accepted';exit 1;fi
 cp "$fixture/native-original" "$STATUS_DIR/backup_media_remote.json"
done
jq '.copy="FAILED"' "$STATUS_DIR/backup_media_remote.json" >"$fixture/next";mv "$fixture/next" "$STATUS_DIR/backup_media_remote.json"
if audit_media_postcopy_outcome "$record";then echo 'Actual copy failure hidden';exit 1;fi
AUDIT
printf 'Canonical receipt handoff, failed worker preservation, concise post-copy audit and exact-execution evidence checks passed\n'

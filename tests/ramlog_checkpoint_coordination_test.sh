#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/backup_health_audit.sh"
f=$(mktemp -d /tmp/ram-checkpoint-proof.XXXXXX);trap 'rm -rf "$f"' EXIT
STATE_DIR=$f/audit;STATUS_DIR=$f/status;RAMLOG_ARCHIVE_ROOT=$f/archives;RAMLOG_CHECKPOINT_LOCK=$f/coordination.lock
RAMLOG_BOOT_ID_FILE=$f/boot;printf 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' >"$RAMLOG_BOOT_ID_FILE"
mkdir -p "$STATE_DIR" "$STATUS_DIR" "$RAMLOG_ARCHIVE_ROOT"
NOW=$(date +%s);AUDIT_CATALOG_FILE=$f/catalog
usr_scripts_due_window(){ jq -nc --argjson cutoff "$((NOW-3600))" '{cutoff:$cutoff}'; }
export RAMLOG_CHECKPOINT_LOCK STATUS_DIR
make_generation(){
 local d=$1;mkdir "$d";printf ramlog_archive >"$d/.owner";printf payload >"$d/payload.tar.gz"
 jq -n --arg boot "$(cat "$RAMLOG_BOOT_ID_FILE")" '{schema:1,bootId:$boot}' >"$d/manifest.json"
 jq -n --arg path "$d" --arg boot "$(cat "$RAMLOG_BOOT_ID_FILE")" --arg digest "$(sha256sum "$d/manifest.json"|cut -d ' ' -f1)" --argjson bytes "$(stat -c %s "$d/payload.tar.gz")" --argjson at "$NOW" '{name:"ram_logs_watchdog",epoch:$at,status:"OK",checkpoint:{schema:1,bootId:$boot,checkedAt:$at,path:$path,manifestSha256:$digest,payloadBytes:$bytes}}' >"$STATUS_DIR/ram_logs_watchdog.json"
}
old=$RAMLOG_ARCHIVE_ROOT/ramlogs_old;make_generation "$old"
audit_ram_checkpoint_read
# Simulate the exact old-path-deleted -> new receipt window under the real writer lock.
cat >"$f/writer" <<'WRITER'
source "$1/user_script/ram_logs_watchdog.sh"
STATE_DIR=$2/writer-state;mkdir -p "$STATE_DIR";VAULT_MOUNT=$2;ARCHIVE_ROOT=$2/archives;BOOT_ID_FILE=$2/boot
mountpoint(){ return 0; }
run_ramlog_archive(){
 rm -rf "$ARCHIVE_ROOT/ramlogs_old"
 touch "$VAULT_MOUNT/in-flight";sleep 0.3
 local d=$ARCHIVE_ROOT/ramlogs_new;mkdir "$d";printf ramlog_archive >"$d/.owner";printf payload >"$d/payload.tar.gz"
 jq -n --arg boot "$(cat "$BOOT_ID_FILE")" '{schema:1,bootId:$boot}' >"$d/manifest.json"
 jq -n --arg path "$d" --arg boot "$(cat "$BOOT_ID_FILE")" --arg digest "$(sha256sum "$d/manifest.json"|cut -d ' ' -f1)" --argjson at "$(date +%s)" '{schema:1,bootId:$boot,checkedAt:$at,path:$path,manifestSha256:$digest,payloadBytes:7}' >"$STATE_DIR/checkpoint.json"
}
coordinated_ramlog_capture manual false
WRITER
bash "$f/writer" "$repo" "$f" & writer=$!
for ((i=0;i<200;i++));do [[ ! -e "$f/in-flight" ]] || break;sleep .01;done
[[ -e "$f/in-flight" && ! -e "$old" ]]
audit_ram_checkpoint_read;wait "$writer"
[[ $(jq -r .checkpoint.path "$STATUS_DIR/ram_logs_watchdog.json") == "$RAMLOG_ARCHIVE_ROOT/ramlogs_new" ]]
# Busy publication is not a false mismatch; overdue evidence still warns.
flock -x "$RAMLOG_CHECKPOINT_LOCK" sleep 2 & holder=$!;sleep .1
RAMLOG_AUDIT_WAIT_SECONDS=0.01;rc=0;message=$(audit_ram_checkpoint_read) || rc=$?
[[ $rc == 75 && "$message" == *'currently being written'* ]]
jq --argjson old "$((NOW-7200))" '.checkpoint.checkedAt=$old' "$STATUS_DIR/ram_logs_watchdog.json" >"$f/next";mv "$f/next" "$STATUS_DIR/ram_logs_watchdog.json"
rc=0;message=$(audit_ram_checkpoint_read) || rc=$?;[[ $rc == 1 && "$message" == *'overdue'* ]]
wait "$holder"
# Distinct failures retain their real cause, rather than the old combined warning.
rc=0;message=$(audit_ram_checkpoint_read) || rc=$?;[[ $rc == 1 && "$message" == *'checkpoint overdue'* ]]
jq --argjson at "$NOW" '.checkpoint.checkedAt=$at|.checkpoint.manifestSha256="wrong"' "$STATUS_DIR/ram_logs_watchdog.json" >"$f/next";mv "$f/next" "$STATUS_DIR/ram_logs_watchdog.json"
rc=0;message=$(audit_ram_checkpoint_read) || rc=$?;[[ $rc == 1 && "$message" == *'manifest hash mismatch'* ]]
printf 'Shared capture/publication lock prevents old-path read races; bounded in-progress handling, overdue and hash failures remain distinct\n'

#!/bin/bash
# Mock-owned lease and sample only: no SSH, wake, rsync, email or media access.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd);f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
source "$repo/user_script/backup_media_remote.sh"
STATUS_DIR="$f/status";LOG_DIR="$f/log";LOCK_FILE="$f/mirror.lock";STATE_EXPORT_LOCK="$f/export.lock"
mkdir -p "$STATUS_DIR" "$LOG_DIR/state" "$LOG_DIR/receipts"
REMOTE=root@iss;BACKUP_JOBS=('Media|/source/media|/mnt/user/media||0');DRY_RUN=false;MEDIA_RESTORE_DRILL_ENABLED=true
MEDIA_RESTORE_DRILL_SECONDS=600;MEDIA_DRILL_SCRIPT="$f/drill";touch "$MEDIA_DRILL_SCRIPT"
ISS_PARENT_LEASE_TOKEN=fixture_lease;ISS_PARENT_REMOTE=$REMOTE
mountpoint(){ return 0; }
sd_pressure_workers(){ printf 2; }
backup_transport_init(){ BACKUP_TMP=$(mktemp -d "$f/transport.XXXXXX");TRANSPORT_OPTIONS=(); }
backup_ssh(){ [[ "$*" == *fixture_lease* ]]; }
media_mirror_drill(){
 jq -n --arg run "$RUN_STAMP" --argjson at "$(date +%s)" '{schema:1,run:$run,epoch:$at,status:"OK",verified:1,bytes:100,files:[]}' >"$LOG_DIR/receipts/media-restore-latest.json"
 MD_STATUS=OK;MD_SUMMARY='One sample verified; no new backup copy.'
}
policy=$(printf '%s\0' "$REMOTE" "${BACKUP_JOBS[@]}" "${MIRROR_PROTECTED_PATHS[@]}" "${DEFAULT_EXCLUDES[@]}" "${RSYNC_BASE_ARGS[@]}"|sha256sum|cut -d ' ' -f1)
jq -n --arg policy "$policy" --arg remote "$REMOTE" --argjson at "$(date +%s)" '{schema:2,name:"backup_media_remote",runId:"copy_1",remote:$remote,status:"OK",copy:"OK",verification:"rsync_transfer_verified",epoch:$at,policySha256:$policy,jobs:[{exitCode:0}]}' >"$STATUS_DIR/backup_media_remote.last-success.json"
printf '{"status":"WARNING","copy":"OK","verification":"rsync_transfer_verified","retention":"OK","notification":"sent","shutdown":"offline_observed","epoch":100,"mediaRestore":{"status":"UNVERIFIED"}}' >"$STATUS_DIR/backup_media_remote.json"
old_epoch=$(date +%s);jq --argjson at "$old_epoch" '.epoch=$at' "$STATUS_DIR/backup_media_remote.json" >"$f/status-next";mv "$f/status-next" "$STATUS_DIR/backup_media_remote.json"
media_retry_under_lease >"$f/result"
jq -e '.attempted==true and .status=="OK"' "$f/result" >/dev/null
jq -e --argjson old "$old_epoch" '.epoch==$old and .status=="WARNING" and .mediaRestore.resolvedPreviousUnverified==true and .mediaRestore.sourceRunId=="copy_1"' "$STATUS_DIR/backup_media_remote.json" >/dev/null
if media_retry_under_lease;then echo 'Repeated a passed sample';exit 1;else [[ $? == 75 ]];fi
ISS_PARENT_LEASE_TOKEN='';if media_retry_under_lease;then exit 1;else [[ $? == 75 ]];fi
printf 'Owned-lease sample retry, no copy replay, unchanged copy timestamp and already-passed/no-lease holds passed\n'

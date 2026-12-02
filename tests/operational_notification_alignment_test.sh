#!/bin/bash
# Pure report fixtures. No SSH, real email, rsync, deletion, or container actions.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
(
 source "$repo/user_script/backup_media_remote.sh"
 BACKUP_JOBS=('healthy|/source/healthy|/dest/healthy||' 'failed|/source/failed|/dest/failed||')
 RESULT_CODE[healthy]=0;RESULT_CODE[failed]=23
 RESULT_REASON[failed]='Read failed; original retained'
 MD_STATUS=FAILED;MD_SUMMARY='Extraction verification failed; copy evidence retained'
 MP_SUMMARY='Measured transfer rate recorded';BA_SUMMARY='Controller returned to prior state'
 RETENTION_RESULT=OK;REMOTE_SHUTDOWN_REQUESTED=0;REMOTE_SHUTDOWN_FAILED=0;REMOTE_SHUTDOWN_SKIPPED_REASON='';SHUTDOWN_RESULT=not_requested
 DRY_RUN=false;SRC_NAS=Hubble;DEST_NAS=ISS;LOG_FILE="$f/mirror.log"
 notify_unraid(){ printf '%s' "$1" >"$f/mirror-level";printf '%s' "$3" >"$f/mirror-mail"; }
 send_final_notification 1 10m
 [[ $(cat "$f/mirror-level") == alert ]]
 grep -q 'Media mirror: FAILED' "$f/mirror-mail"
 [[ $(grep -n '\[FAILED\] failed' "$f/mirror-mail"|cut -d: -f1) -lt $(grep -n '\[OK\] healthy' "$f/mirror-mail"|cut -d: -f1) ]]
 ! grep -q 'Total source:\|Estimated change:\|Network sent:' "$f/mirror-mail"
 [[ $(backup_shutdown_text offline_observed) == *'Physical power state is unverified'* ]]
)
(
 source "$repo/user_script/backup_vault_remote.sh"
 GENERATION_NAME=verified-generation;FILES_VERIFIED=42;BYTES_TRANSFERRED=1048576;RETENTION_RESULT=OK
 RESTORE_DRILL_RESULT=FAILED;RESTORE_DRILL_SUMMARY='Database extraction failed; verified generation retained'
 RECOVERY_CAPTURE_WARNING=false;RECOVERY_SUMMARY='Runtime inventory captured'
 REMOTE_SHUTDOWN_SKIPPED_REASON='';REMOTE_SHUTDOWN_FAILED=0;SHUTDOWN_RESULT=offline_observed
 VAULT_PROFILE_MANIFEST_MS=1000;VAULT_PROFILE_TRANSFER_MS=5000;VAULT_PROFILE_VERIFY_MS=2000
 REMOTE_FINAL='/remote/verified-generation'
 vault_completion_message >"$f/vault-mail"
 head -1 "$f/vault-mail" | grep -q 'NEEDS ATTENTION: backup copy verified'
 grep -q 'Copied and SHA-256 verified: 42 file(s)' "$f/vault-mail"
 grep -q 'Restore check: FAILED' "$f/vault-mail"
 grep -q 'ISS became unreachable' "$f/vault-mail"
 grep -q 'Physical power state is unverified' "$f/vault-mail"
 RESTORE_DRILL_RESULT=OK;RESTORE_DRILL_SUMMARY='Verified extraction and database checks passed'
 vault_completion_message >"$f/vault-ok"
 ! grep -q 'NEEDS ATTENTION:\|Recommended next step:' "$f/vault-ok"
)
(
 source "$repo/user_script/docker_service_watchdog.sh"
 STATE_WORK="$f/watchdog.json";NOW=1000
 printf '{"observations":{"one:availability":{"active":true,"severity":"CRITICAL","message":"Container unavailable"},"two:job-errors":{"active":true,"severity":"WARNING","message":"unchanged verbose processing details"},"one:recovery-action":{"active":true,"severity":"WARNING","message":"Container restart completed; verification passed; awaiting stable scans"}}}' >"$STATE_WORK"
 watchdog_notification_body '{"one:availability":"CRITICAL","one:recovery-action":"WARNING","two:job-errors":"WARNING"}' '{"two:job-errors":"WARNING"}' >"$f/watchdog-mail"
 [[ $(grep -c '^\- one$' "$f/watchdog-mail") == 1 ]]
 grep -q 'NEEDS ATTENTION: availability' "$f/watchdog-mail"
 grep -q 'Recovery verifying:' "$f/watchdog-mail"
 grep -q 'Unchanged findings still active: two (1)' "$f/watchdog-mail"
 ! grep -q 'unchanged verbose processing details' "$f/watchdog-mail"
)
printf 'Copy failure severity, failed-first mirror jobs, verified-copy/restore separation, truthful ISS shutdown and exact-container change grouping passed\n'

#!/bin/bash
# Captured notifications and synthetic backup helper; no Docker or real mail.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d /tmp/watchdog-backup-recovery.XXXXXX);trap 'rm -rf "$f"' EXIT
source "$repo/user_script/docker_service_watchdog.sh"
TMP_DIR="$f";STATE_DIR="$f";STATE_FILE="$f/state.json";STATE_WORK="$STATE_FILE";LOG_FILE="$f/log";NOW=2000000
KOMETA_WEEKLY_REPORTING=false;STACK_WEEKLY_REPORTING=false
NOTIFY_BIN="$f/notify";export CAPTURE="$f/mail" BACKUP_FIXTURE_STATUS="$f/status.json"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" >>"$CAPTURE"\n' >"$NOTIFY_BIN";chmod +x "$NOTIFY_BIN"
cat >"$f/helper" <<'HELPER'
#!/bin/bash
ad_status() { :; }
case "$1" in
 --recovery-status) cat "$BACKUP_FIXTURE_STATUS";;
 --recover-containers) jq '.status="complete"|.recoverable=false|.interruptedRecovery=true|.restored=["plex-main","kometa"]|.pending=[]|.holds={}' "$BACKUP_FIXTURE_STATUS" >"$BACKUP_FIXTURE_STATUS.next";mv "$BACKUP_FIXTURE_STATUS.next" "$BACKUP_FIXTURE_STATUS";cat "$BACKUP_FIXTURE_STATUS";;
 *) exit 99;;
esac
HELPER
APPDATA_BACKUP_SCRIPT="$f/helper"
printf '{"version":2,"observations":{"other:availability":{"active":true,"severity":"CRITICAL","message":"Other existing failure","first":1900000,"bad":4,"good":0}},"notification":{"issues":{"other:availability":"CRITICAL"}},"inventoryOutbox":{"old":{"message":"Unrelated old inventory"}}}' >"$STATE_WORK"
printf '{"schema":1,"present":true,"runId":"fixture","status":"active","ownerAlive":true,"overdue":true,"recoverable":false,"holds":{"plex-main":"exact-id"}}' >"$BACKUP_FIXTURE_STATUS"
watchdog_appdata_recovery
[[ "$BACKUP_EXCEPTION_NOTIFY" == true ]]
jq -e '.["plex-main"]=="exact-id"' <<<"$APPDATA_RECOVERY_HOLDS" >/dev/null
notify_changes 'monitor:backup-'
grep -q 'exceeded its configured recovery target' "$CAPTURE"
! grep -q 'Other existing failure\|Unrelated old inventory' "$CAPTURE"
jq -e '.notification.issues["other:availability"]=="CRITICAL" and .inventoryOutbox.old.message!=null' "$STATE_WORK" >/dev/null
count=$(wc -l <"$CAPTURE")
watchdog_appdata_recovery;notify_changes 'monitor:backup-'
[[ "$count" == "$(wc -l <"$CAPTURE")" ]]
# Normal active maintenance never requests delivery.
jq '.overdue=false' "$BACKUP_FIXTURE_STATUS" >"$f/next";mv "$f/next" "$BACKUP_FIXTURE_STATUS"
watchdog_appdata_recovery;[[ "$BACKUP_EXCEPTION_NOTIFY" == false ]]
# A completed orphan rescue is retained exactly once even before mail delivery.
printf '{"schema":1,"present":true,"runId":"fixture","status":"pending","ownerAlive":false,"overdue":true,"recoverable":true}' >"$BACKUP_FIXTURE_STATUS"
watchdog_appdata_recovery
jq -e '.backupRecoveryReported.fixture!=null and .inventoryOutbox["backup-recovery:fixture"].kind=="recovery"' "$STATE_WORK" >/dev/null
jq 'del(.inventoryOutbox["backup-recovery:fixture"])' "$STATE_WORK" >"$f/next";mv "$f/next" "$STATE_WORK"
watchdog_appdata_recovery
jq -e '.inventoryOutbox["backup-recovery:fixture"]==null' "$STATE_WORK" >/dev/null
# An older backup script must never receive an unsupported flag that runs a backup.
printf '#!/bin/sh\necho unsafe >"%s/unsafe"\n' "$f" >"$f/old-helper";APPDATA_BACKUP_SCRIPT="$f/old-helper"
watchdog_appdata_recovery
[[ ! -e "$f/unsafe" ]]
printf 'Scoped overrun delivery, unchanged dedup, blanket suppression, orphan recovery outcome and old-helper capability guard passed\n'

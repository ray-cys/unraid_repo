#!/usr/bin/env bash
# Isolated mail transport and state; no SSH, wake, backup or native notification.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/tools/backup_start_notification.sh"
root=$(mktemp -d);trap 'rm -rf "$root"' EXIT
LOG_DIR="$root/log";mkdir "$LOG_DIR" "$root/one" "$root/two" "$root/three" "$root/four"
mkdir -p "$LOG_DIR/state"
LOG_FILE="$LOG_DIR/run.log";NOTIFY_BIN=/usr/bin/true;NOTIFY_SUBJECT='Backup test';DEST_NAS=ISS;REMOTE=root@fixture
OPS_SCRIPT_ID=backup_fixture;DRY_RUN=false;BACKUP_NOTIFIED=false;BACKUP_READY_AT=$(date +%s);BACKUP_WAKE_STARTED_AT=$((BACKUP_READY_AT-9))
BACKUP_WAKE_STATE='ISS was already reachable; no wake packet needed'
BACKUP_JOBS=('First|/source with spaces|/target' 'Second|/another|/elsewhere')
backup_start_log(){ printf '%s\n' "$1" >>"$root/warnings"; }
usr_ops_notify(){
 printf 'attempt\n' >>"$root/attempts"
 [[ "${mail_fails:-false}" != true ]] || return 1
 printf '%s\n' "$*" >>"$root/delivery"
}
backup_start_prepare request-one "$root/one"
backup_start_notify First '/source with spaces' /target &
backup_start_notify Second /another /elsewhere &
wait
[[ $(wc -l <"$root/attempts") == 1 && "$BACKUP_NOTIFIED" == false ]]
jq -e '.deliveryStatus=="sent" and .readinessWaitSeconds==9 and .identity=="request-one"' "$BACKUP_START_STATE" >/dev/null
grep -q 'ISS was already reachable' "$root/delivery"
grep -q '/source with spaces' "$root/delivery"
for heading in READINESS TRANSFER 'BACKUP SCOPE' 'NEXT UPDATE';do grep -q "$heading" "$root/delivery";done
! grep -q 'Current path:\|Log:' "$root/delivery"
backup_start_notify First /source /target
[[ $(wc -l <"$root/attempts") == 1 ]]
backup_start_prepare request-one "$root/two";backup_start_notify First /source /target
[[ $(wc -l <"$root/attempts") == 1 ]]
# New appdata request is independent of the previous request's cooldown.
backup_start_prepare request-two "$root/three";backup_start_notify First /source /target
[[ $(wc -l <"$root/attempts") == 2 ]]
DRY_RUN=true;backup_start_prepare dry "$root/four";backup_start_notify First /source /target
[[ $(wc -l <"$root/attempts") == 2 ]]
DRY_RUN=false;mail_fails=true;backup_start_prepare request-three "$root/four"
backup_start_notify First /source /target;backup_start_notify Second /else /other
[[ $(wc -l <"$root/attempts") == 3 && "$BACKUP_NOTIFIED" == false ]]
jq -e '.deliveryStatus=="failed" and .lastAcceptedAt==0' "$BACKUP_START_STATE" >/dev/null
[[ -s "$root/warnings" ]]
printf 'Concurrent workers/retries send once; same-request cooldown, new request, dry-run silence and failure-latch independence passed\n'
# Existing WoL senders remain in use; online peers need no redundant packet.
for script in backup_media_remote backup_vault_remote;do
 (
  source "$repo/user_script/$script.sh"
  log(){ :; };ssh_raw(){ return 0; };ssh_exec(){ return 0; }
  etherwake(){ printf 'packet\n' >>"$root/$script-wake"; }
  ENABLE_WOL=true
  wake_fn=wake_remote;[[ "$script" != backup_vault_remote ]] || wake_fn=send_wol
  "$wake_fn"
  [[ "$BACKUP_WAKE_STATE" == *'already reachable'* && ! -f "$root/$script-wake" ]]
  ssh_raw(){ return 1; };ssh_exec(){ return 1; }
  "$wake_fn"
  [[ "$BACKUP_WAKE_STATE" == *'Wake packet sent'* && $(wc -l <"$root/$script-wake") == 1 ]]
 )
done
printf 'Both producers retain existing WoL senders and report online/wake outcomes accurately\n'

#!/usr/bin/env bash
# Merged control-plane state and receipts survive restore export; no live calls.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/backup_vault_remote.sh"
fixture=$(mktemp -d /tmp/media-cleanup-export.XXXXXX); fixture=$(realpath "$fixture")
trap 'rm -rf -- "$fixture"' EXIT
OPERATIONS_STATE_MOUNT_ROOT="$fixture/vault"
OPERATIONS_STATE_ROOT="$OPERATIONS_STATE_MOUNT_ROOT/backup/operations_state"
OPERATIONS_SCRIPT_ROOT="$fixture/live"
STATE_EXPORT_LOCK="$fixture/export.lock"
STATUS_DIR="$fixture/status";mkdir -p "$STATUS_DIR"
OPERATIONS_REQUIRED_STATE_FILES=(media_cleanup/state/arr/sonarr-state.json media_cleanup/state/arr/radarr-state.json)
mkdir -p "${OPERATIONS_STATE_ROOT%/*}" "$OPERATIONS_SCRIPT_ROOT/media_cleanup/state/arr" "$OPERATIONS_SCRIPT_ROOT/media_cleanup/receipts/sab/purge-receipts" "$OPERATIONS_SCRIPT_ROOT/media_cleanup/receipts/quarantine/purge-receipts"
for file in state/arr/sonarr-state.json state/arr/radarr-state.json state/arr/pending-actions.json state/sab/pending-operations.json state/quarantine/pending-operations.json state/notification-outbox.json receipts/latest-run.json; do
 mkdir -p "${OPERATIONS_SCRIPT_ROOT}/media_cleanup/${file%/*}"
 printf '{"preserved":true}' >"$OPERATIONS_SCRIPT_ROOT/media_cleanup/$file"
done
printf '{"proof":"exact payload"}\n' >"$OPERATIONS_SCRIPT_ROOT/media_cleanup/receipts/sab/purge-receipts/run.jsonl"
printf 'path\tbytes\nExample/poster.jpg\t1024\n' >"$OPERATIONS_SCRIPT_ROOT/media_cleanup/receipts/quarantine/purge-receipts/run.tsv"
mkdir -p "$OPERATIONS_SCRIPT_ROOT/backup_vault_remote/state" "$OPERATIONS_SCRIPT_ROOT/media_cleanup/logs"
printf '{"schema":1,"activeFailure":{"signature":"preserved"}}' >"$OPERATIONS_SCRIPT_ROOT/backup_vault_remote/state/notification-state.json"
printf 'not exported' >"$OPERATIONS_SCRIPT_ROOT/media_cleanup/logs/media-cleanup.log"
vault_capture_recovery() { mkdir "$1";printf '{}' >"$1/inventory.json"; }
log() { :; }
vault_export_operations_state
for file in state/arr/sonarr-state.json state/arr/radarr-state.json state/arr/pending-actions.json state/sab/pending-operations.json state/quarantine/pending-operations.json state/notification-outbox.json receipts/latest-run.json receipts/sab/purge-receipts/run.jsonl receipts/quarantine/purge-receipts/run.tsv; do
 cmp "$OPERATIONS_SCRIPT_ROOT/media_cleanup/$file" "$OPERATIONS_STATE_ROOT/media_cleanup/$file"
done
[[ ! -e "$OPERATIONS_STATE_ROOT/media_cleanup/logs/media-cleanup.log" ]]
[[ ! -e "$OPERATIONS_STATE_ROOT/arr_delete_sync_tag" ]]
cmp "$OPERATIONS_SCRIPT_ROOT/backup_vault_remote/state/notification-state.json" "$OPERATIONS_STATE_ROOT/backup_vault_remote/state/notification-state.json"
printf 'Merged nested state, pending operations, unsent notification and purge receipts exported; logs excluded\n'

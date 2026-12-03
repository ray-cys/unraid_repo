#!/bin/bash
# Shared recovery helpers retain the calling module's journal; no media/API work.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/media_cleanup.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
MC_ROOT="$f/root";usr_ops_storage_prepare "$MC_ROOT"
for module in sab quarantine;do
 LOG_DIR="$MC_ROOT/state/$module"
 unset OPS_PENDING_OPERATIONS_FILE OPS_OPERATION_AUDIT_FILE
 printf '{"version":1,"operations":{"old":{"phase":"pending","owner":"%s"}}}' "$module" >"$LOG_DIR/pending-operations.json"
 ops_operation_state
 [[ "$OPS_PENDING_OPERATIONS_FILE" == "$LOG_DIR/pending-operations.json" && "$OPS_OPERATION_AUDIT_FILE" == "$LOG_DIR/operation-recovery.jsonl" ]]
 jq -e --arg owner "$module" '.operations.old.owner==$owner and .operations.old.phase=="pending"' "$OPS_PENDING_OPERATIONS_FILE" >/dev/null
 [[ ! -f "$MC_ROOT/state/arr/pending-operations.json" ]]
done
printf 'SAB and quarantine retain their separate pending-operation journals without resets or replay\n'

#!/usr/bin/env bash
# One proven workflow outcome, one mail entry; no native APIs or media moves.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d /tmp/cleanup-outcomes.XXXXXX);f=$(realpath "$f");trap 'rm -rf "$f"' EXIT
{
 awk '/^# MODULE: ARR/{exit}{print}' "$repo/user_script/media_cleanup.sh"
 awk '/^mc_arr\(\) \($/{body=1;next} body && /^main "\$@"$/{exit} body{print}' "$repo/user_script/media_cleanup.sh"
} >"$f/arr.sh"
source "$f/arr.sh"
MC_ROOT="$f/state";RUNTIME_DIR="$f/arr";mkdir "$MC_ROOT" "$RUNTIME_DIR"
STATE_EXPORT_LOCK="$f/export.lock";MC_NOTIFY_LOCK="$f/notify.lock";MC_LOG_LOCK="$f/log.lock";MC_LOCK="$f/run.lock"
MC_RUN_ID=fixture;RUN_ID=fixture;MC_OUTCOMES='arr=COMPLETED';MC_MAIL_MAX_BYTES=12000
mc_state_ready(){ usr_ops_storage_prepare "$MC_ROOT"; }
NOTIFICATION_BATCH="$f/arr/batch";: >"$NOTIFICATION_BATCH"
NOTIFICATION_STATE_FILE="$f/arr/state.json"
printf '{"version":1,"attention":{"retirement:radarr:12519:upcoming":{"signature":"pending"}}}' >"$NOTIFICATION_STATE_FILE"
SEND_GROUPED_NOTIFICATIONS=true;DRY_RUN=false;ARR_RETIREMENT_DAYS=7;NOTIFICATION_ITEM_MAX_CHARS=128
queue_retirement_outcome Radarr 12519 'Ballad of a Small Player' completed 'The fully deleted movie completed its hold; files were not deleted and an exclusion was added.'
[[ $(wc -l <"$NOTIFICATION_BATCH") == 1 ]]
jq -e '.event=="resolved" and .key=="retirement:radarr:12519:upcoming" and .presentation.entity.id==12519 and .presentation.outcome=="completed" and .presentation.disposition.nativeArrBin=="not_used"' "$NOTIFICATION_BATCH" >/dev/null
mc_handoff_arr "$NOTIFICATION_BATCH"
jq -e '(.events|length)==1 and .events[0].presentation.entity.id==12519 and .topics["arr:retirement:radarr:12519:upcoming"].status=="healthy"' "$MC_ROOT/state/notification-outbox.json" >/dev/null
mc_email_events <"$MC_ROOT/state/notification-outbox.json" >"$f/rendered"
jq -er '.[0].message' "$f/rendered" >"$f/email"
grep -q 'Stage: Removed from Arr; import-list excluded' "$f/email"
grep -q 'Arr entry removed; import-list exclusion added' "$f/email"
jq -e '.[0].presentation.disposition.nativeArrBin=="not_used"' "$f/rendered" >/dev/null
! grep -q 'historical report' "$f/email"
MC_NOTIFY_BIN="$f/notify"
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >>%q\n' "$f/mail" >"$MC_NOTIFY_BIN";chmod +x "$MC_NOTIFY_BIN"
mc_flush
jq -e '.events==[] and (.delivered|length)==1' "$MC_ROOT/state/notification-outbox.json" >/dev/null
jq -e '(.events|length)==1 and .events[0].presentation.entity.id==12519 and (.events[0].originalMessage|contains("fully deleted"))' "$MC_ROOT/reports/notification-latest.json" >/dev/null
cp "$f/mail" "$f/mail-before"
mc_flush;cmp "$f/mail" "$f/mail-before"

cp "$NOTIFICATION_BATCH" "$f/delivered"
mark_notification_batch_delivered "$f/delivered"
jq -e '.attention["retirement:radarr:12519:upcoming"]==null' "$NOTIFICATION_STATE_FILE" >/dev/null
# Same title is not identity: both applications and distinct IDs remain separate.
: >"$NOTIFICATION_BATCH"
queue_retirement_outcome Sonarr 1 'Identical title' cancelled 'Media returned; retirement cancelled.'
queue_retirement_outcome Radarr 1 'Identical title' cancelled 'Monitoring returned; retirement cancelled.'
queue_retirement_outcome Radarr 2 'Identical title' completed 'Verified removal.'
jq -se 'length==3 and ([.[].presentation.entity|[.app,.id]]|unique|length)==3' "$NOTIFICATION_BATCH" >/dev/null
# Completed folder cleanup closes its blocker in the same action record.
: >"$NOTIFICATION_BATCH"
CLEANUP_QUARANTINED=4;CLEANUP_FOLDERS_REMOVED=1;CLEANUP_COMPLETE=true;CLEANUP_LATE_CONFIRMED_COUNT=0
CLEANUP_OPERATION_DETAILS='Quarantined poster.jpg -> fixture metadata quarantine';SIDECAR_BIN_ROOT="$f/metadata-bin";NATIVE_BIN_DAYS=2
queue_cleanup_action_notification Sonarr 'Series' "$f/Series" 7
queue_folder_resolution_notification Sonarr 7 'Series folder cleanup' "$f/Series"
[[ $(wc -l <"$NOTIFICATION_BATCH") == 1 ]]
jq -e '.event=="resolved" and .key=="folder:sonarr:7" and .presentation.disposition.movedFiles==4 and .presentation.disposition.manager=="Sonarr/Radarr" and .presentation.disposition.nativeArrBin=="handoff_verified"' "$NOTIFICATION_BATCH" >/dev/null
# Partial work does not resolve the outstanding blocker.
: >"$NOTIFICATION_BATCH";CLEANUP_COMPLETE=false;CLEANUP_FOLDERS_REMOVED=0
queue_cleanup_action_notification Sonarr 'Series' "$f/Series" 7
jq -e '.event=="action" and .presentation.outcome=="partial"' "$NOTIFICATION_BATCH" >/dev/null
# Preview cannot close attention or claim actual file moves.
: >"$NOTIFICATION_BATCH";DRY_RUN=true;NOTIFY_DRY_RUN=true
queue_retirement_outcome Radarr 9 'Preview' completed 'Proposed removal'
queue_cleanup_action_notification Sonarr 'Preview' "$f/Preview" 8
queue_folder_resolution_notification Sonarr 8 'Preview' "$f/Preview"
jq -se 'length==2 and all(.[];.event=="action" and .key=="" and .presentation.outcome=="preview")' "$NOTIFICATION_BATCH" >/dev/null
DRY_RUN=false
# Full sidecar evidence uses file-backed JSON and is not split into mail items.
: >"$NOTIFICATION_BATCH"
large=$(jq -nr '[range(0;180000)|"x"]|join("")')
append_notification_record action INFO Sonarr folder:sonarr:8 '' 'Large evidence' "$large" '{"schema":1,"workflow":"folder-cleanup"}'
[[ $(wc -l <"$NOTIFICATION_BATCH") == 1 ]]
jq -e '.detail|length==180000' "$NOTIFICATION_BATCH" >/dev/null
# SAB download quarantine is explicitly script-managed, never a native SAB bin.
OPS_NOTIFICATION_STATE="$f/ops.json";QUARANTINE_DIR="$f/download-quarantine"
printf '{"topics":{},"outbox":[{"id":"fixture","eventId":"fixture","queuedAt":"2026-12-01T00:00:00+08:00","kind":"action","topic":"download","importance":"normal","subject":"Download cleanup","description":"Action","message":"Quarantined 1 payload"}]}' >"$OPS_NOTIFICATION_STATE"
mc_handoff_ops sab
jq -e 'any(.events[];.module=="sab" and .fileDisposition.manager=="media_cleanup" and (.fileDisposition.text|contains("SABnzbd has no native recycle bin")))' "$MC_ROOT/state/notification-outbox.json" >/dev/null
# Exact native context keeps item-specific failures under the same title.
: >"$NOTIFICATION_BATCH"
queue_attention_notification ERROR Sonarr 'Fixture retirement processing failed' 'Native verification pending; catalogue retained.' 42 Fixture
jq -e '.presentation.entity.id==42 and .presentation.entity.app=="Sonarr" and .presentation.workflow=="workflow-attention" and .presentation.outcome=="partial"' "$NOTIFICATION_BATCH" >/dev/null
printf 'Single completion/cancellation, exact identity, blocker closure, truthful partial/preview outcomes, full evidence and SAB quarantine labels passed\n'

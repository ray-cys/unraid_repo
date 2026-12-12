#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE="$f/state";DOWNLOAD_LEDGER_OBSERVATIONS_FILE="$f/rows";DOWNLOAD_LEDGER_ENROLLED_IDS_FILE="$f/enrolled"
: >"$f/rows";: >"$f/enrolled"
printf '[{"downloadId":"UPPER-ID","eventType":"grabbed","date":"2026-12-12T10:00:00.000Z","sourceTitle":"Release","seriesId":7,"episodeId":11,"series":{"title":"Series"},"episode":{"seasonNumber":2,"episodeNumber":3,"title":"Episode"}},{"downloadId":"unknown","eventType":"downloadIgnored","date":"future-native-format","seriesId":8,"episodeId":12}]' >"$f/history"
date_to_epoch(){ [[ "$1" == future-native-format ]] && printf 123 || printf 0; }
collect_arr_history_batch Sonarr "$f/history"
jq -se 'length==2 and any(.[];.id=="upper-id" and .kind=="arrGrabbed" and .identity.seriesId==7 and .identity.episodeId==11 and .identity.preFileKnown==false and .title=="Series - S02E03 - Episode") and any(.[];.id=="unknown" and .eventEpoch==123 and .kind=="arrIgnored")' "$f/rows" >/dev/null
grep -qx upper-id "$f/enrolled"
# Never authorize state changes or native actions from the shortlist alone.
printf '{"downloadLedger":{"pending":{"flowEnrolled":true},"imported":{"flowEnrolled":true,"arrImportedAt":1}},"downloadDismissalBatches":{}}' >"$STATE_FILE"
monitor_ledger_pending_index
jq -e '.pending|length==1' "$f/ledger-pending-index.json" >/dev/null
START_TIME=$(date +%s);SONARR_QUEUE_OK=true;RADARR_QUEUE_OK=true;SAB_HISTORY_OK=true;SAB_QUEUE_OK=true
monitor_filesystem_budget 1200
[[ "$SAB_FILESYSTEM_SLICE_ITEMS" == 60 && "$SAB_FILESYSTEM_SLICE_SECONDS" == 30 ]]
SAB_QUEUE_OK=false;monitor_filesystem_budget 1200
[[ "$SAB_FILESYSTEM_SLICE_ITEMS" == 20 && "$SAB_FILESYSTEM_SLICE_SECONDS" == 15 ]]
# Only the matching local client and bounded failed-auth interval can resolve.
SAB_API_OK=true;SAB_WARNINGS_OK=true;START_TIME=1000
ip(){ printf '2: eth0 inet 192.0.2.4/24 scope global eth0\n'; }
printf '{"monitor":{"sabAuthRecovery":{"healthyScans":2,"failedFrom":100,"failedUntil":200,"healthyAt":900}}}' >"$STATE_FILE"
monitor_sab_auth_recovered 'API key incorrect, from [::ffff:192.0.2.4]:1234 [curl/8.0]' 150
if monitor_sab_auth_recovered 'API key incorrect, from [::ffff:192.0.2.8]:1234 [curl/8.0]' 150;then exit 1;fi
if monitor_sab_auth_recovered 'API key incorrect, from [::ffff:192.0.2.40]:1234 [curl/8.0]' 150;then exit 1;fi
if monitor_sab_auth_recovered 'API key incorrect, from [::ffff:192.0.2.4]:1234 [curl/8.0]' 800;then exit 1;fi
# Placeholder validation must fail before making any network request.
SONARR_API_KEY=REDACTED
if monitor_settings_valid 2>/dev/null;then exit 1;fi
printf 'Batched exact identities/date fallback, pending shortlist, bounded sequential budgets and exact auth-incident recovery passed\n'

# Closed/administrative attempts never create a recurring identity alarm.
record_normalized_issue(){ printf '%s\n' "$1" >>"$f/collisions"; }
printf '{"downloadLedger":{"a":{"app":"Sonarr","flowEnrolled":true,"lastSeen":990,"targets":{"a":{"type":"episode","seriesId":1},"b":{"type":"episode","seriesId":2}}},"b":{"app":"Sonarr","flowEnrolled":true,"lastSeen":990,"manuallyDismissedAt":995,"targets":{"a":{"type":"episode","seriesId":1},"b":{"type":"episode","seriesId":2}}}}}' >"$STATE_FILE"
monitor_identity_collisions;[[ ! -e "$f/collisions" ]]
jq 'del(.downloadLedger.b.manuallyDismissedAt)' "$STATE_FILE" >"$f/next";mv "$f/next" "$STATE_FILE"
monitor_identity_collisions;[[ $(wc -l <"$f/collisions") -eq 1 ]]
printf 'Recurring collisions group unresolved exact native IDs and exclude closed attempts passed\n'
# A retained reconciliation notice is not formatted again or marked delivered.
SEND_RESOLUTION_NOTIFICATIONS=true;START_TIME=1000
sig=$(issue_signature Sonarr FLOW:RECONCILIATION:job DOWNLOAD_FLOW_RECONCILED INFO reconciled old-proof)
jq -n --arg sig "$sig" '{downloadLedger:{job:{id:"job",app:"Sonarr",arrReconciledAt:900,reconciliationNotifiedAt:0,reconciliationFingerprint:"old-proof",reconciliationClassification:"DOWNLOAD_FLOW_RECONCILED",reconciliationSeverity:"INFO"}},monitor:{notification:{outbox:{retained:{issueKey:"FLOW:RECONCILIATION:job",signature:$sig,event:"reconciled"}}}}}' >"$STATE_FILE"
queue_group_notification(){ printf '%s\n' "$1" >>"$f/new-notice"; }
queue_download_reconciliation_notifications
[[ ! -e "$f/new-notice" ]]
jq -e '.downloadLedger.job.reconciliationNotifiedAt==0' "$STATE_FILE" >/dev/null
jq '.downloadLedger.job.reconciliationFingerprint="new-proof"' "$STATE_FILE" >"$f/next";mv "$f/next" "$STATE_FILE"
queue_download_reconciliation_notifications
[[ $(wc -l <"$f/new-notice") -eq 1 ]]
printf 'Durable-notice fast path preserves unaccepted delivery and queues changed proof passed\n'
# The warning may precede the final classified error: retain the real failing
# run start immediately, instead of estimating it later from an error timestamp.
START_TIME=1000;SAB_API_OK=false
printf '{"issues":{"SABnzbd:service-api":{"active":true,"classification":"SERVICE_API_AUTHENTICATION","firstSeen":1015,"lastSeen":1020}},"monitor":{}}' >"$STATE_FILE"
save_state(){ mv "$1" "$STATE_FILE"; }
monitor_record_sab_auth
jq -e '.monitor.sabAuthRecovery.failedFrom==1000 and .monitor.sabAuthRecovery.failedUntil==1020 and .monitor.sabAuthRecovery.healthyScans==0' "$STATE_FILE" >/dev/null
START_TIME=1300;SAB_API_OK=true;monitor_record_sab_auth
START_TIME=1600;monitor_record_sab_auth
jq -e '.monitor.sabAuthRecovery.failedFrom==1000 and .monitor.sabAuthRecovery.healthyScans==2' "$STATE_FILE" >/dev/null
printf 'Exact failed-run boundary survives later authenticated checks passed\n'

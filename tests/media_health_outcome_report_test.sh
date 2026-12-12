#!/usr/bin/env bash
# Actual page rendering and acknowledgement, isolated from native services.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE=$f/state;MONITOR_OUTBOX_ACTIVE=false
printf '{"downloadLedger":{}}' >"$STATE_FILE"
log(){ :; }
notify(){ printf '%s\n' "$1" >"$f/importance";printf '%s' "$3" >"$f/mail"; }
mark_notification_records(){ jq -r .issueKey "$1" >>"$f/acks"; }
monitor_outbox_ack(){ :; }
jq -nc '
{issueKey:"same",source:"Radarr",title:"Movie",event:"new",classification:"IMPORT_BLOCKED",severity:"ERROR",queuedAt:1,signature:"before",ackId:"review-id",detail:"Old failure"},
{issueKey:"same",source:"Radarr",title:"Movie",event:"resolved",classification:"IMPORT_BLOCKED",severity:"INFO",queuedAt:2,signature:"after",ackId:"review-id",detail:"Condition is no longer present"}' >"$f/page"
send_notification_delivery "$f/page" 1 1 2
[[ $(cat "$f/importance") == normal && $(wc -l <"$f/acks") == 2 ]]
grep -q 'Updates in this email: 1' "$f/mail"
grep -q 'Warning cleared; import unverified' "$f/mail"
! grep -Eq 'Needs attention:|Old failure|review-id|References:|Observed/queued:|completed/cleared|No further action' "$f/mail"
# Same labels are separate when exact identities cannot be established.
jq -nc '{issueKey:"left",source:"Sonarr",title:"Same title",event:"new",severity:"WARNING",detail:"Needs review"},{issueKey:"right",source:"Sonarr",title:"Same title",event:"new",severity:"WARNING",detail:"Different issue"}' >"$f/identities"
[[ $(monitor_entity_groups "$f/identities"|wc -l) == 2 ]]
# Real errors stay urgent even when an automation reason mentions a window.
jq -nc '
{issueKey:"auto",source:"Sonarr",title:"A waiting",classification:"CF_REJECT_LOWER_SCORE",event:"new",severity:"WARNING",queuedAt:1,automation:{reason:"Verified candidate; next action window required"},detail:"Arr detail: New: [x] (1) Existing: [y] (2)"},
{issueKey:"urgent",source:"Radarr",title:"Z urgent",classification:"ARR_API_UNREACHABLE",event:"new",severity:"ERROR",queuedAt:1,automation:{reason:"window"},ackId:"urgent-ref",detail:"Connection refused"}' >"$f/priority"
monitor_entity_groups "$f/priority" >"$f/groups"
head -1 "$f/groups"|jq -e '.[0].issueKey=="urgent"' >/dev/null
send_notification_delivery "$f/priority" 1 1 2
[[ $(cat "$f/importance") == alert ]]
grep -q 'Needs attention: 1' "$f/mail"
grep -q 'Pending checks/actions: 1' "$f/mail"
grep -q 'Reference: urgent-ref' "$f/mail"
# Successful reconciliation describes API proof; it does not claim a file decode.
jq -nc '{issueKey:"proof",source:"Sonarr",title:"Episode",classification:"DOWNLOAD_FLOW_RECONCILED_FILE",event:"reconciled",severity:"INFO",detail:"Action taken: closed the monitor issue automatically"}' >"$f/proof"
send_notification_delivery "$f/proof" 1 1 1
grep -q 'Library file record verified in Arr' "$f/mail"
grep -q 'Action: closed the monitor issue automatically' "$f/mail"
! grep -q 'Action: Action taken:' "$f/mail"
# A send failure ACKs none of the raw records, including superseded transitions.
rm "$f/acks";notify(){ return 1; }
if send_notification_delivery "$f/page" 1 1 2;then exit 1;fi
[[ ! -e "$f/acks" ]]
printf 'Latest outcome counts/severity, exact fallback identities, urgency, automatic waits, truthful API proof and failed-send retention passed\n'

# Correction notices distinguish a recorded import from earlier file proof,
# including an undelivered notice created before the wording refinement.
notify(){ printf '%s\n' "$1" >"$f/importance";printf '%s' "$3" >"$f/mail"; }
jq -nc '{issueKey:"Monitor:imported-payload-classification",source:"Monitor",title:"Imported downloads reconciled",event:"progress",classification:"IMPORTED_PAYLOAD_CLASSIFICATION",severity:"INFO",signature:"correction",detail:"Finding: 305 retained downloads have native import or prior verified target-file evidence. Action taken: classified source assessment; no media changed."}' >"$f/correction"
send_notification_delivery "$f/correction"
grep -q 'Retained download alerts reconciled' "$f/mail"
grep -q 'Native import and earlier file verification remain separate outcomes' "$f/mail"
! grep -q 'No corrective action is recorded' "$f/mail"
printf 'Retained-source correction wording and legacy queued-notice presentation passed\n'

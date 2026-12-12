#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d /tmp/media-entity-mail.XXXXXX);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE=$f/state
jq -n '{downloadLedger:{one:{targets:{episode:{seriesId:42}}},two:{targets:{episode:{seriesId:42}}},other:{targets:{episode:{seriesId:99}}}}}' >"$STATE_FILE"
jq -nc '{issueKey:"Sonarr:one",source:"Sonarr",title:"Trinity (2026) - S01E01 - TBA",classification:"CF_REJECT_LOWER_SCORE",event:"new",severity:"INFO",signature:"one",ackId:"pending-ref",queuedAt:1,detail:"Arr detail: Not a Custom Format upgrade. New: [x] (0) do not improve on Existing: [y] (1785)"},{issueKey:"Sonarr:two",source:"Sonarr",title:"Trinity (2026) - S01E01 - TBA",classification:"TBA_METADATA",event:"resolved",severity:"INFO",signature:"two",ackId:"closed-ref",queuedAt:2,detail:"Condition is no longer present"}' >"$f/page"
monitor_entity_groups "$f/page" >"$f/groups"
[[ $(wc -l <"$f/groups") -eq 1 ]]
text=$(monitor_entity_text "$(cat "$f/groups")")
[[ $(printf '%s' "$text"|grep -c '^- \[Sonarr\] Trinity') == 1 ]]
[[ "$text" == *'Awaiting guarded policy evaluation'* && "$text" == *'existing media scores 1785'* && "$text" == *'Episode-title/TBA hold cleared'* && "$text" != *'closed-ref'* && "$text" != *'pending-ref'* ]]
[[ "$text" != *$'\n  RESOLVED'* && "$text" != *'Outcome recorded from the evidence above'* ]]
# Same title but different native series is never merged.
jq -c '.issueKey="Sonarr:other"' < <(head -n1 "$f/page") >>"$f/page"
[[ $(monitor_entity_groups "$f/page"|wc -l) -eq 2 ]]
# Every original delivery record still gets its own acknowledgement.
mark_notification_records(){ jq -r .issueKey "$1" >>"$f/acks"; };monitor_outbox_ack(){ :; }
notify(){ printf '%s' "$3" >"$f/email"; };MONITOR_OUTBOX_ACTIVE=false
send_notification_delivery "$f/page" 1 1 3
[[ $(wc -l <"$f/acks") -eq 3 ]]
rm "$f/acks";notify(){ return 1; }
if send_notification_delivery "$f/page" 1 1 3;then exit 1;fi
[[ ! -e "$f/acks" ]]
printf 'One native media entry, mixed outcomes, exact-ID separation and unchanged per-record delivery/failure ACKs passed\n'
# Oversized media groups use a bounded body and one full attached report.
jq -n '{downloadLedger:(reduce range(0;6) as $i ({};.[("batch-"+($i|tostring))]={targets:{episode:{seriesId:42}}}))}' >"$STATE_FILE"
jq -nc 'range(0;6)|{issueKey:("Sonarr:batch-"+tostring),source:"Sonarr",title:"Trinity (2026) - S01E01",classification:"IMPORT_BLOCKED",event:"new",severity:"WARNING",signature:tostring,ackId:("ref-"+tostring),queuedAt:.,detail:((tostring)+" "+([range(0;90)|"evidence"]|join(" ")))}' >"$f/large"
NOTIFICATION_BATCH=$f/large;GROUP_NOTIFICATION_MAX_BYTES=2500;GROUP_NOTIFICATION_MAX_ITEMS=10
monitor_outbox_load(){ :; };notify(){ printf '%s\n' accepted >>"$f/deliveries"; }
mark_notification_records(){ jq -r .issueKey "$1" >>"$f/acks"; }
send_grouped_notification
[[ $(wc -l <"$f/acks") -eq 6 && $(wc -l <"$f/deliveries") -eq 1 ]]
printf 'Oversized groups use one bounded email plus a full report; all six original records retain delivery ACKs\n'

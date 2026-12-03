#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - INT TERM HUP
fixture=$(mktemp -d /tmp/media-mail.XXXXXX);trap 'rm -rf -- "$fixture"' EXIT
TMP_DIR="$fixture";STATE_FILE="$fixture/state.json";NOTIFICATION_BATCH="$fixture/batch";START_TIME=100
printf '{"monitor":{"policyHolds":{"exact":{"app":"Radarr","reason":"Verified candidate; next configured four-hour action window required","checkedAt":100}}}}' >"$STATE_FILE"
issue_ack_id(){ printf reference; };monitor_outbox_enqueue(){ cp "$1" "$fixture/retained"; };log(){ :; }
queue_group_notification key sig Radarr Movie CF_REJECT_LOWER_SCORE INFO 3 $'Arr detail: Not a Custom Format upgrade. New: [x] (10) do not improve on Existing: [y] (20)\nDownload ID: exact\nQueue scope: unrelated technical detail\nPack evidence: none established'
jq -e '.automation.checkedAt==100 and (.detail|contains("Pack evidence"))' "$fixture/retained" >/dev/null
record=$(cat "$fixture/retained");rendered=$(notification_record_text "$record")
[[ "$rendered" == *'downloaded release scores 10; existing media scores 20'* && "$rendered" == *'Automatic handling: Verified candidate'* && "$rendered" == *'Recommended next step:'* ]]
[[ "$rendered" != *'Pack evidence:'* && "$rendered" != *'Queue scope:'* && "$rendered" != *'Your action:'* ]]
START_TIME=101;queue_group_notification key sig Radarr Movie CF_REJECT INFO 3 $'Download ID: exact\nOriginal evidence'
jq -e '.automation=={}' "$fixture/retained" >/dev/null
record=$(jq -nc '{source:"Radarr",title:"Movie",classification:"CF_REJECT",severity:"INFO",detail:"Arr detail: Not a Custom Format upgrade. AfterRename: [DV] (1500) do not improve on Existing: [HDR] (6200) even though BeforeRename: [TrueHD] (6500) did."}')
rendered=$(notification_record_text "$record")
[[ "$rendered" == *'6500 before renaming to 1500 afterward; existing media scores 6200'* && "$rendered" == *'no forced import or automatic disposal'* ]]
for event in resolved completed reconciled progress reminder flapping dismissed batch-dismissed;do
 record=$(jq -nc --arg event "$event" '{source:"Radarr",title:"Movie",classification:"ARR_POLICY_AUTOMATION",severity:"INFO",event:$event,ackId:"reference",detail:"Workflow: cleanup_pending. Download ID: exact\nQueue removal and native disposition verified. Payload retained pending guarded quarantine by media_cleanup; library unchanged by rejection.\nRedundant release ignored without blocklisting or replacement search; existing file ID 21 retained."}')
 rendered=$(notification_record_text "$record");[[ -n "$rendered" && "$rendered" == *'Finding:'* && "$rendered" == *'Action taken:'* && "$rendered" == *'Recommended next step:'* && "$rendered" == *'Reference: reference'* ]]
 [[ "$rendered" != *'Payload quarantined:'* ]]
done
record='{"source":"SABnzbd","title":"Recorded failure","classification":"SAB_ERROR","severity":"ERROR","age":48,"ackId":"fixture","detail":"Original native event"}'
rendered=$(notification_record_text "$record")
[[ "$rendered" == *'recorded application event'* && "$rendered" == *'Tracked issue age: 48h'* && "$rendered" == *'Reference: fixture'* && "$rendered" == *'Original native event'* ]]
rendered=$(notification_record_text '{"classification":"DOWNLOAD_FLOW_REVIEW_REQUIRED","severity":"WARNING"}')
[[ "$rendered" == *'historical outcome remains unverified'* ]]
rendered=$(notification_record_text '{"classification":"ARR_API_UNREACHABLE","severity":"ERROR"}')
[[ "$rendered" != *'recorded application event'* ]]
# Weekly report chunks retain their complete supplied body.
record=$(jq -nc '{event:"weekly",detail:"Part 1\nAll original weekly evidence\nFinal line"}');rendered=$(notification_record_text "$record")
[[ "$rendered" == *$'Part 1\nAll original weekly evidence\nFinal line'* ]]
# Sending a grouped page remains one accepted delivery with one ack per record.
mark_notified(){ printf '%s\n' "$1" >>"$fixture/acks"; };monitor_outbox_ack(){ :; }
notify(){ printf '%s' "$3" >"$fixture/email"; };MONITOR_OUTBOX_ACTIVE=false
jq -nc '{issueKey:"one",source:"Radarr",title:"Movie",classification:"CF_REJECT",severity:"INFO",detail:"Native policy hold",event:"new",signature:"a"}' >"$fixture/page"
send_notification_page "$fixture/page" 1 1 1
[[ $(wc -l <"$fixture/acks") -eq 1 ]]
grep -q 'Updates in this email: 1' "$fixture/email"
! grep -Eq 'Info: 1|Warnings: 0|Errors: 0|Runtime:|Monitor schedule:|Workflow progress: 0' "$fixture/email"
printf 'Concise finding/action/next-step mail, exact automation snapshots, event labels, full weekly parts and delivery acknowledgements passed\n'

record=$(jq -nc '{source:"Radarr",title:"Movie",classification:"CF_REJECT_RENAME_CONFLICT",severity:"WARNING",detail:"Arr detail: Custom Format AfterRename comparison unavailable"}')
rendered=$(notification_record_text "$record")
[[ "$rendered" == *'REVIEW REQUIRED'* && "$rendered" == *'Download retained; no automatic rejection or quarantine'* ]]
[[ $(jq -nr --argjson r "$record" "$(monitor_notice_jq)"'$r|mh_status') == review ]]
printf 'Rename conflicts are review-required, protected and grouped without unsafe score inference\n'

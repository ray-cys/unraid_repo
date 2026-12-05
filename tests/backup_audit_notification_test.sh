#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/backup_health_audit.sh"
f=$(mktemp -d /tmp/backup-audit-mail.XXXXXX);trap 'rm -rf "$f"' EXIT
STATE_DIR=$f;usr_ops_storage_prepare "$STATE_DIR";PLATFORM_VERSION=7.4.1;NOW=1796190000
FINDINGS=();ACTIONS=();BACKUP_EVIDENCE=()
audit_record_evidence appdata Appdata 1796090000 'Manifest checksum checked.' backup_technical_id
audit_record_evidence boot 'Boot disk' 1796036401 'Backup and checksum file present; ZIP payload not rechecked.' long-native-filename.zip
audit_record_evidence media 'Media on ISS' 1796090000 'Completed copy recorded; rsync verified transferred files.' mirror-receipt.json
body=$(audit_render_report OK)
[[ "$body" == *'No current findings require attention.'* && "$body" == *'Backup evidence'* && "$body" == *'Verification scope:'* && "$body" != *'Next step'* ]]
[[ "$body" != *'backup_technical_id'* && "$body" != *'long-native-filename.zip'* && "$body" != *'overdue-work.txt'* ]]
jq -r .text "$STATE_DIR/reports/latest-report.txt.details.json"|grep -q backup_technical_id
# All healthy outcomes are silent, including first run and warning->OK recovery.
for prior in '' prior-warning same;do
 if audit_notification_due OK new "$prior" 0;then echo 'healthy email incorrectly admitted';exit 1;fi
done
# New/changed warnings notify immediately; identical warning reminders are bounded.
audit_notification_due WARNING current '' "$NOW"
audit_notification_due WARNING current previous "$NOW"
if audit_notification_due WARNING current current "$NOW";then exit 1;fi
audit_notification_due WARNING current current "$((NOW-REMINDER_SECONDS))"
FINDINGS=('RAM logs: checkpoint manifest hash mismatch; archive retained for review')
body=$(audit_render_report WARNING)
[[ "$body" == *'What needs attention'* && "$body" == *'manifest hash mismatch'* && "$body" != *'overdue-work.txt'* ]]
[[ ${body%%'What needs attention'*} != *'Backup evidence'* ]]
[[ "$body" != *'Manifest checksum checked.'* && "$body" == *'evidence record(s) checked'* ]]
grep -q 'Manifest checksum checked.' "$STATE_DIR/reports/latest-report.txt"
FINDINGS=('Appdata: completion overdue against its current User Scripts schedule')
body=$(audit_render_report WARNING)
[[ "$body" == *'Work backlog details:'* && "$body" == *'overdue-work.txt'* ]]
printf 'Clear backup evidence, saved technical references, attention-first layout, fully silent healthy/recovery runs and 24-hour warning reminders passed\n'

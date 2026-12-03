#!/usr/bin/env bash
set -euo pipefail
if (($#==0));then
 root=$(cd "$(dirname "$0")/.." && pwd);f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
 for item in dns ram drill boot startup;do bash "$0" "$item" "$root" "$f";done
 printf 'DNS impact/actions, RAM protection priorities, truthful drill outcomes, concise boot and issue-first startup passed\n'
 exit 0
fi
item=$1;root=$2;f=$3
case "$item" in
 dns)
 source "$root/user_script/dns_redundancy_watchdog.sh"
 CLASSIFICATION=PRIMARY_FAILED;PRIMARY_IN_MAINTENANCE=false;PRIMARY_DNS_OK=false;FALLBACK_DNS_OK=true
 PRIMARY_UDP_REASON='query timeout';PRIMARY_TCP_REASON='connection refused';PRIMARY_LOCAL_REASON='local DNS unavailable'
 ACTIONS=('Primary restart attempted; resolver still unverified');EVENTS=();DEEP_FINDINGS=();RUNTIME_FINDINGS=()
 body=$(build_notification_body)
 [[ "$body" == *'fallback is answering'* && "$body" == *'Action taken'* && "$body" == *'Next step:'* && "$body" == *'connection refused'* ]]
 [[ "$body" != *'Consecutive failures:'* && "$body" != *'health=none'* && "$body" != *'UDP: false'* ]]
 CLASSIFICATION=HEALTHY;PRIMARY_DNS_OK=true;ACTIONS=();RUNTIME_FINDINGS=('Primary binding inventory unavailable')
 body=$(build_notification_body);[[ "$body" == *'Additional findings'* && "$body" == *'binding inventory unavailable'* ]]
 ;;
 ram)
 source "$root/user_script/ram_logs_watchdog.sh"
 ARCHIVE_LAST_ERROR='Checkpoint write failed; previous checkpoint retained'
 body=$(ramlog_notification_body CRITICAL 'RAM log filesystem nearly full' 95 'kometa: oversized logs; review retention')
 [[ "$body" == *'Archive/checkpoint:'* && "$body" == *'Next step: Check vault'* && "$body" == *'native log retention'* && "$body" != *'Largest application directories:'* ]]
 ARCHIVE_LAST_ERROR='';body=$(ramlog_notification_body OK 'Capacity recovered' 30)
 [[ "$body" == *RECOVERED* && "$body" != *'Next step:'* ]]
 ;;
 drill)
 source "$root/user_script/backup_restore_drill.sh"
 RESULT_STATUS=OK;WORK_PROMOTED=1;FLASH_DRILL_COMPLETED=1;ARCHIVES_EXTRACTED=1;CHECKED_NAMES=(pihole)
 DATABASES_PASSED=2;FLASH_ARCHIVE_FILES=10;FLASH_CHECKSUM_STATUS=SHA256_VERIFIED
 body=$(drill_notification_body);[[ "$body" == *'passed=2; failed=0; unverified=0'* && "$body" == *'temporary appdata/boot payloads removed'* && "$body" != *'Next step:'* ]]
 RESULT_STATUS=WARNING;DRILL_WARNINGS=1;DATABASES_UNVERIFIED=1;SQLITE_ATTENTION_SUMMARY='Plex database verification timed out'
 body=$(drill_notification_body);[[ "$body" == *'unverified=1'* && "$body" == *'timed out'* && "$body" == *'Next step:'* ]]
 WORK_PROMOTED=0;FLASH_DRILL_COMPLETED=0;RESULT_STATUS=FAILED
 body=$(drill_notification_body);[[ "$body" == *'Restore not confirmed'* && "$body" != *'temporary appdata/boot payloads removed'* ]]
 # Failed pruning is one warning about evidence, not two failed-restore emails.
 RESULT_STATUS=WARNING;WORK_PROMOTED=1;DRILL_RETENTION_FAILED=1;RECEIPT_WRITTEN=1
 RESULT_SUMMARY='Old drill evidence could not be pruned';EXTRACT_PID=''
 notify_unraid(){ printf '%s|%s\n' "$1" "$2" >>"$f/drill-mail"; }
 write_receipt(){ :; }
 if (set +e;false;cleanup);then exit 1;fi
 [[ $(wc -l <"$f/drill-mail") -eq 1 ]];grep -q '^warning|Restore drill passed' "$f/drill-mail"
 ;;
 boot)
 source "$root/user_script/backup_boot_disk.sh"
 GENERATED_SIZE=4096;ARCHIVE_FILE_COUNT=12;BACKUP_NAME=boot-generation.zip;MAX_BACKUPS=2
 ARCHIVE_SHA256=private-technical-hash;BACKUP_DIR=/not-for-main-email;SELECTED_BACKEND=technical-backend
 body=$(boot_verified_notification 15s 1048576)
 [[ "$body" == *'BOOT BACKUP — VERIFIED'* && "$body" == *'12 files'* && "$body" == *'boot-generation.zip'* ]]
 [[ "$body" != *private-technical-hash* && "$body" != *technical-backend* && "$body" != *not-for-main-email* ]]
 ;;
 startup)
 source "$root/user_script/host_startup_audit.sh"
 printf '{"status":"ATTENTION","observedAt":1796300000,"duration_seconds":10,"counts":{"READY":1,"FAILED":2},"checks":[{"id":"docker/sonarr","status":"FAILED","detail":"Backend unavailable"},{"id":"docker/radarr","status":"FAILED","detail":"Backend unavailable"},{"id":"docker/pihole","status":"READY","detail":"Ready"}]}' >"$f/startup.json"
 body=$(sa_body "$f/startup.json")
 [[ "$body" == *'sonarr, radarr'* || "$body" == *'radarr, sonarr'* ]]
 [[ "$body" == *'Action taken:'* && "$body" == *'Next step:'* && "$body" != *'Docker ready:'* && "$body" != *pihole* ]]
 ;;
esac

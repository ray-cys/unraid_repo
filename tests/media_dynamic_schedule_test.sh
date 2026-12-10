#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR="$f/tmp";STATE_DIR="$f";STATE_FILE="$f/state.json";mkdir -p "$TMP_DIR" "$f/cache" "$f/receipts"
START_TIME=$(TZ=Asia/Singapore date -d '2026-12-10 17:10:00' +%s)
printf '{"monitor":{}}' >"$STATE_FILE"
log(){ :; };save_state(){ mv "$1" "$STATE_FILE"; };record_normalized_issue(){ :; }
sab_get(){ jq -n '{config:{misc:{schedlines:[range(1;24;2)|"1 5 \(.) 1234567 resume_post "]}}}' >"$2"; }
monitor_sab_schedule
jq -e '.monitor.sabSchedule.valid and .monitor.sabSchedule.maxGapMinutes==120 and .monitor.sabSchedule.waitMinutes==180 and .monitor.sabSchedule.actionWindowMinutes==10 and .monitor.reviewArchiveDays==20' "$STATE_FILE" >/dev/null
[[ $SAB_POSTPROCESS_WAIT_MINUTES == 180 ]];automation_window_open
START_TIME=$((START_TIME+900));monitor_sab_schedule
if automation_window_open;then echo 'Outside native action window accepted';exit 1;fi
rm "$f/cache/sab-schedule.json";sab_get(){ return 1; };monitor_sab_schedule
jq -e '.monitor.sabSchedule.valid==false' "$STATE_FILE" >/dev/null
if automation_window_open;then echo 'Unverified native timing accepted';exit 1;fi
printf 'Native schedule cache, dynamic warning grace/admission, archival policy and uncertainty holds passed\n'

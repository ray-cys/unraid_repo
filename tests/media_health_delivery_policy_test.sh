#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE=$f/state;MONITOR_OUTBOX_ACTIVE=true;clock=100000
log(){ :; };save_state(){ mv "$1" "$STATE_FILE"; };commit_state_transaction(){ cp "$STATE_FILE" "$f/disk"; }
date(){ if [[ "$*" == +%s ]];then printf '%s\n' "$clock";else command date "$@";fi; }
jq -n --argjson now "$clock" '{monitor:{notification:{lastSuccessAt:($now-60)}},issues:{api:{active:true,firstSeen:99900,signature:"down"}}}' >"$STATE_FILE"
jq -nc '{issueKey:"normal",signature:"warning",event:"new",severity:"WARNING",classification:"SAB_STRANDED_MEDIA"}, {issueKey:"api",signature:"down",event:"new",severity:"ERROR",classification:"SERVICE_API_UNAVAILABLE"}' >"$f/input"
monitor_delivery_selection "$f/input" "$f/selected" "$clock"
[[ "$MONITOR_DELIVERY_KIND" == urgent && $(wc -l <"$f/selected") -eq 1 ]]
monitor_delivery_attempt;monitor_delivery_accepted "$f/selected"
# Changed curl/status text for one continuing outage is not a new incident.
jq -c 'if .issueKey=="api" then .signature="different timeout text" else . end' "$f/input" >"$f/changed"
monitor_delivery_selection "$f/changed" "$f/selected" "$clock";[[ ! -s "$f/selected" ]]
# A recovered/recurred service starts a new incident independently of the daily slot.
clock=$((clock+300));jq --argjson now "$clock" '.issues.api.firstSeen=$now' "$STATE_FILE" >"$f/new";mv "$f/new" "$STATE_FILE"
monitor_delivery_selection "$f/input" "$f/selected" "$clock";[[ ! -s "$f/selected" ]]
clock=$((clock+URGENT_NOTIFICATION_REPEAT_HOURS*3600));monitor_delivery_selection "$f/input" "$f/selected" "$clock";[[ $(wc -l <"$f/selected") -eq 1 ]]
monitor_delivery_attempt
# Failed/unknown submission cannot repeat every five minutes.
clock=$((clock+300));monitor_delivery_selection "$f/input" "$f/selected" "$clock";[[ ! -s "$f/selected" ]]
clock=$((clock+3600));monitor_delivery_selection "$f/input" "$f/selected" "$clock";[[ -s "$f/selected" ]]
monitor_delivery_accepted "$f/selected"
# Routine batch becomes eligible only after its 24-hour slot; acceptance is durable before ACKs.
clock=190000;monitor_delivery_selection "$f/input" "$f/selected" "$clock"
[[ "$MONITOR_DELIVERY_KIND" == routine && $(wc -l <"$f/selected") -eq 2 ]]
monitor_delivery_attempt;monitor_delivery_accepted "$f/selected"
jq -e '.monitor.notification.delivery.lastRoutineAcceptedAt==190000' "$f/disk" >/dev/null
clock=$((clock+300));monitor_delivery_selection "$f/input" "$f/selected" "$clock";[[ ! -s "$f/selected" ]]
# Separate native health hashes for the same health source do not generate a
# new urgent email when only the numeric detail/message changed.
jq -nc '{issueKey:"Sonarr:health:first",source:"Sonarr",title:"Health: DiskSpace",signature:"one",event:"new",severity:"ERROR",classification:"ARR_HEALTH_ERROR",queuedAt:190301}' >"$f/health"
monitor_delivery_selection "$f/health" "$f/selected" "$clock";[[ -s "$f/selected" ]]
monitor_delivery_accepted "$f/selected"
jq -c '.issueKey="Sonarr:health:second"|.signature="two"|.queuedAt=190302' "$f/health" >"$f/health-changed"
monitor_delivery_selection "$f/health-changed" "$f/selected" "$clock";[[ ! -s "$f/selected" ]]
printf 'Daily routine cap, live migration seed, immediate new outage, stable incident dedup, retry backoff and durable accepted slot passed\n'

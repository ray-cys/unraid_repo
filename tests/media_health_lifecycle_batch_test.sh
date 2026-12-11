#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_FILE=$f/state;SEEN_ISSUES_FILE=$f/seen;START_TIME=100000
log(){ :; };debug_log(){ :; };persistent_log(){ :; }
save_state(){ [[ "${save_fails:-false}" != true ]] || return 1;cp "$1" "$STATE_FILE";printf 'save\n' >>"$f/saves"; }
queue_group_notification(){ [[ "${queue_fails:-false}" != true ]] || return 1; jq -e --arg key "$1" '.issues[$key].active==false and .monitor.pendingResolutions[$key]!=null' "$STATE_FILE" >/dev/null;printf '%s\n' "$1" >>"$f/notifications"; }
SONARR_QUEUE_OK=true;RADARR_QUEUE_OK=false;SAB_QUEUE_OK=true;SEND_RESOLUTION_NOTIFICATIONS=true
FLAP_DETECTION_ENABLED=true;FLAP_TRANSITION_THRESHOLD=4
: >"$SEEN_ISSUES_FILE";printf 'Sonarr:seen\n' >>"$SEEN_ISSUES_FILE"
jq -n --argjson now "$(date +%s)" '{issues:({"Sonarr:a":{app:"Sonarr"},"Sonarr:b":{app:"Sonarr"},"Sonarr:seen":{app:"Sonarr"},"Radarr:held":{app:"Radarr"},"Sonarr:flapping":{app:"Sonarr",transitionTimestamps:[$now-3,$now-2,$now-1]}}|with_entries(.value+=({active:true,title:.key,classification:"ARR_IMPORT_STALLED",severity:"WARNING",notifiedSignature:"sent",firstSeen:1,acknowledgedAt:2,acknowledgedSignature:"ack"}))),monitor:{notification:{}},downloadLedger:{},sabProgress:{}}' >"$STATE_FILE"
resolve_missing_issues
[[ $(wc -l <"$f/saves") -eq 2 && $(wc -l <"$f/notifications") -eq 2 ]]
jq -e '.issues["Sonarr:a"].active==false and .issues["Sonarr:b"].acknowledgedSignature=="" and .issues["Sonarr:seen"].active==true and .issues["Radarr:held"].active==true and .issues["Sonarr:flapping"].flappingUntil>0 and (.monitor.pendingResolutions|length)==0' "$STATE_FILE" >/dev/null
# A failed shared checkpoint publishes no resolution and leaves every issue active.
jq '.issues["Sonarr:a"].active=true|.issues["Sonarr:b"].active=true' "$STATE_FILE" >"$f/initial";cp "$f/initial" "$STATE_FILE"
before=$(wc -l <"$f/notifications");save_fails=true
if resolve_missing_issues;then exit 1;fi
jq -e '.issues["Sonarr:a"].active==true and .issues["Sonarr:b"].active==true' "$STATE_FILE" >/dev/null
[[ $(wc -l <"$f/notifications") -eq $before ]]
save_fails=false;queue_fails=true
if resolve_missing_issues;then exit 1;fi
jq -e '.issues["Sonarr:a"].active==false and (.monitor.pendingResolutions|length)==2' "$STATE_FILE" >/dev/null
# Pending resolution delivery resumes even if collection is now unavailable;
# the saved verified transition, not new absence, is being reported.
queue_fails=false;SONARR_QUEUE_OK=false
resolve_missing_issues
jq -e '(.monitor.pendingResolutions|length)==0' "$STATE_FILE" >/dev/null
[[ $(wc -l <"$f/notifications") -eq $((before+2)) ]]
printf 'Batched lifecycle checkpoint, source/seen guards, flapping, failed-save safety and interrupted notification recovery passed\n'

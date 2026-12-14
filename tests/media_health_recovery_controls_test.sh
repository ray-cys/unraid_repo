#!/bin/bash
# Isolated native JSON/API fixtures; no media, HTTP, notifications or mutation.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATE_FILE=$f/state;AUTOMATION_STATE_FILE=$f/actions;START_TIME=110000
SONARR_API_OK=true;RADARR_API_OK=true;SONARR_QUEUE_OK=true;RADARR_QUEUE_OK=true;SONARR_HEALTH_OK=true;RADARR_HEALTH_OK=true
SAB_API_OK=true;SAB_QUEUE_OK=true;SAB_HISTORY_OK=true;SONARR_HEALTH=$f/sonarr;RADARR_HEALTH=$f/radarr
printf '[]' >"$SONARR_HEALTH";printf '[]' >"$RADARR_HEALTH"
automation_api_ready Sonarr search
SONARR_API_OK=false;! automation_api_ready Sonarr import;automation_api_ready Radarr search
SONARR_API_OK=true
printf '[{"type":"warning","source":"UpdateCheck"}]' >"$SONARR_HEALTH";automation_api_ready Sonarr search
printf '[{"type":"warning","source":"IndexerStatusCheck"}]' >"$SONARR_HEALTH";automation_api_ready Sonarr import;! automation_api_ready Sonarr search
printf '[{"type":"warning","source":"UnknownFutureCheck"}]' >"$SONARR_HEALTH";! automation_api_ready Sonarr import;automation_api_ready Radarr search
printf '[{"type":"error","source":"UpdateCheck"}]' >"$SONARR_HEALTH";! automation_api_ready Sonarr import
SAB_QUEUE_OK=false;! automation_api_ready Radarr search;SAB_QUEUE_OK=true
printf '[]' >"$SONARR_HEALTH"
printf '{"version":1,"actions":{},"observations":{},"profiles":{"Sonarr":{"checkedAt":110000,"holdUntil":0,"issues":[]},"Radarr":{"checkedAt":110000,"holdUntil":0,"issues":[]}},"events":{},"missing":{}}' >"$AUTOMATION_STATE_FILE"
automation_publish_document(){ automation_document_valid "$1" "$3" && mv "$1" "$2"; }
automation_state_update '.profiles.Sonarr.issues=[{reason:"invalid profile"}]'
! automation_app_controls_ready Sonarr import;automation_app_controls_ready Radarr search
automation_state_update '.profiles.Sonarr.issues=[] | .actions.intent={app:"Sonarr",kind:"missing-search",targetId:1,parentId:1,status:"intent",startedAt:100000,command:{name:"EpisodeSearch",episodeIds:[1]}}'
! automation_app_controls_ready Radarr search
automation_state_update '.actions={}'
# Native factual import survives a later profile minimum increase; future
# timestamps cannot become import proof.
automation_state_update '.actions.s={app:"Sonarr",kind:"missing-search",mediaKind:"episode",targetId:1,parentId:2,startedAt:99000,status:"completed",outcome:"pending",owner:{tvdbId:20},identity:{seasonNumber:1,episodeNumber:1},command:{name:"EpisodeSearch",episodeIds:[1]}}'
runtime_budget_allows_optional_phase(){ return 0; };monitor_mutation_gate(){ return 0; }
arr_reconciliation_connection(){ printf 'http://fixture\tprivate\n'; }
api_get(){
 case "$1" in
  */episode/1) printf '{"id":1,"seriesId":2,"seasonNumber":1,"episodeNumber":1,"hasFile":true,"episodeFileId":3}' >"$3";;
  */episodefile/3) printf '{"id":3,"seriesId":2,"path":"/library/episode.mkv","size":10,"dateAdded":"1970-01-02T03:46:40Z","customFormatScore":0,"quality":{"quality":{"id":1}}}' >"$3";;
  */series/2) printf '{"id":2,"tvdbId":20,"qualityProfileId":7}' >"$3";;
  */qualityprofile/7) printf '{"id":7,"minFormatScore":100,"items":[{"allowed":true,"quality":{"id":1}}]}' >"$3";;
  *) return 1;;esac
}
automation_followup_imports;START_TIME=$((START_TIME+300));automation_followup_imports
jq -e '.actions.s.outcome=="import_verified" and .actions.s.qualityCompliance.status=="below_current_minimum"' "$AUTOMATION_STATE_FILE" >/dev/null
# Future file timestamps do not establish a new import.
automation_state_update '.actions.s.outcome="pending" | .actions.s.proofRuns=0 | .actions.s.followupAt=0'
saved_time=$START_TIME;START_TIME=99500;automation_followup_imports
jq -e '.actions.s.outcome=="pending" and .actions.s.proofRuns==0' "$AUTOMATION_STATE_FILE" >/dev/null
START_TIME=$saved_time;automation_state_update '.actions.s.outcome="import_verified"'
# Exact completed import notes settle; unrelated unresolved work never ages into
# success. Closed/retired ledger assessments archive without claiming imports.
automation_state_update '.actions.s.downloadId="verified"'
printf '{"monitor":{"missedImports":{"verified":{"pending":true,"status":"waiting"},"closed":{"pending":true,"status":"waiting"},"absent":{"pending":true,"status":"review"},"pending":{"pending":true,"status":"waiting"}}},"downloadLedger":{"verified":{},"closed":{"arrReconciledAt":5},"pending":{}}}' >"$STATE_FILE"
save_state(){ mv "$1" "$STATE_FILE"; }
automation_settle_recovery_notes
jq -e '.monitor.missedImports.verified.status=="completed" and .monitor.missedImports.closed.status=="archived" and .monitor.missedImports.absent.status=="archived" and .monitor.missedImports.pending.pending==true' "$STATE_FILE" >/dev/null
printf 'Scoped health/profile gates, shared uncertainty holds, factual imports, separate quality assessment and exact note settlement passed\n'

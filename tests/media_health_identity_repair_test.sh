#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATE_FILE=$f/state;START_TIME=100000
SONARR_QUEUE=$f/queue;RADARR_QUEUE=$f/rq;AUTOMATION_STATE_FILE=$f/actions;POLICY_STATE_FILE=$f/absent;PACK_STATE_FILE=$f/absent
save_state(){ mv "$1" "$STATE_FILE"; };automation_api_ready(){ return 0; };runtime_budget_allows_optional_phase(){ return 0; }
automation_event(){ printf '%s\n' "$1" >>"$f/events"; };log(){ :; }
fetch_arr_history_by_download_id(){ cp "$f/history" "$3"; }
api_get(){ case "$1" in */series/7) cp "$f/owner" "$3";;*/episode/11) cp "$f/episode" "$3";;*) return 1;;esac; }
arr_reconciliation_connection(){ printf 'http://sonarr/api/v5\ttest\n'; }
printf '{"downloadLedger":{"job":{"id":"job","app":"Sonarr","flowEnrolled":true,"targets":{"episode:11":{"key":"episode:11","type":"episode","seriesId":7,"episodeId":11,"seasonNumber":1,"episodeNumber":1,"preFileKnown":true,"preFileId":0},"episode:99":{"key":"episode:99","type":"episode","seriesId":8,"episodeId":99,"preFileKnown":true,"preFileId":123}}}},"monitor":{}}' >"$STATE_FILE"
printf '{"version":1,"actions":{},"profiles":{},"events":{},"observations":{},"missing":{}}' >"$AUTOMATION_STATE_FILE"
printf '{"totalRecords":1,"records":[{"eventType":"grabbed","downloadId":"job","seriesId":7,"episodeId":11,"sourceTitle":"Release","quality":{"quality":{"id":3}},"series":{"tvdbId":700}}]}' >"$f/history"
printf '{"id":7,"tvdbId":700,"title":"Series"}' >"$f/owner"
printf '{"id":11,"seriesId":7,"seasonNumber":1,"episodeNumber":1}' >"$f/episode"
printf '{"records":[]}' >"$SONARR_QUEUE";cp "$SONARR_QUEUE" "$RADARR_QUEUE"
process_download_identity_repairs
jq -e '(.downloadLedger.job.targets|length)==2 and .monitor.identityReview.job.runs==1' "$STATE_FILE" >/dev/null
# Same invocation cannot manufacture a second independent observation.
process_download_identity_repairs
jq -e '.monitor.identityReview.job.runs==1' "$STATE_FILE" >/dev/null
START_TIME=$((START_TIME+300));process_download_identity_repairs
jq -e '(.downloadLedger.job.targets|length)==1 and .monitor.identityCorrections.job.latest.parentExternalId==700 and
 .monitor.identityCorrections.job.history[0].beforeTargets["episode:99"].preFileId==123 and
 .downloadLedger.job.targets["episode:11"].preFileKnown==true and .downloadLedger.job.targets["episode:11"].preFileId==0' "$STATE_FILE" >/dev/null
[[ $(wc -l <"$f/events") -eq 1 ]]
jq -e "$(identity_validation_jq)"' identity_extensions_valid' "$STATE_FILE" >/dev/null
jq '.monitor.identityCorrections.job.latest.targets["episode:11"].preFileId="invalid"' "$STATE_FILE" >"$f/invalid"
if jq -e "$(identity_validation_jq)"' identity_extensions_valid' "$f/invalid" >/dev/null;then exit 1;fi
# Old historical observations cannot undo the authoritative correction.
jq '.downloadLedger.job.targets["episode:99"]={type:"episode",key:"episode:99",episodeId:99,seriesId:8}' "$STATE_FILE" >"$f/extra"
jq "$(identity_overlay_jq)"' identity_overlay([{id:"job",kind:"arrGrabbed",observedAt:1,identity:{key:"episode:99",type:"episode",episodeId:99,seriesId:8}}])' "$f/extra" >"$f/overlaid"
jq -e '(.downloadLedger.job.targets|length)==1' "$f/overlaid" >/dev/null
# A genuinely new conflicting queue observation is preserved and marked held.
jq --argjson now "$((START_TIME+1))" "$(identity_overlay_jq)"' identity_overlay([{id:"job",kind:"arrQueue",observedAt:$now,identity:{key:"episode:99",type:"episode",episodeId:99,seriesId:8}}])' "$f/extra" >"$f/overlaid"
jq -e '(.downloadLedger.job.targets|length)==2 and .monitor.identityReview.job.status=="conflict"' "$f/overlaid" >/dev/null
# Exercise the actual ledger merge, not only the standalone overlay filter.
DOWNLOAD_LEDGER_OBSERVATIONS_FILE="$f/observations"
printf '{"id":"job","app":"Sonarr","kind":"arrGrabbed","observedAt":1,"eventEpoch":1,"status":"grabbed","identity":{"key":"episode:99","type":"episode","episodeId":99,"seriesId":8}}\n' >"$DOWNLOAD_LEDGER_OBSERVATIONS_FILE"
update_download_ledger_state
jq -e '(.downloadLedger.job.targets|length)==1 and .downloadLedger.job.targets["episode:11"].preFileKnown==true' "$STATE_FILE" >/dev/null
jq --argjson now "$((START_TIME+1))" '.observedAt=$now|.kind="arrQueue"' "$DOWNLOAD_LEDGER_OBSERVATIONS_FILE" >"$f/new-observation"
mv "$f/new-observation" "$DOWNLOAD_LEDGER_OBSERVATIONS_FILE"
update_download_ledger_state
jq -e '(.downloadLedger.job.targets|length)==2 and .monitor.identityReview.job.status=="conflict"' "$STATE_FILE" >/dev/null
# Mixed native history and provider-ID changes refuse correction.
jq '.records+=[(.records[0]+{seriesId:8,episodeId:99})]|.totalRecords=2' "$f/history" >"$f/mixed";cp "$f/history" "$f/good";cp "$f/mixed" "$f/history"
if identity_repair_snapshot Sonarr job "$f/plan";then exit 1;fi
cp "$f/good" "$f/history";jq '.tvdbId=701' "$f/owner" >"$f/new";mv "$f/new" "$f/owner"
if identity_repair_snapshot Sonarr job "$f/plan";then exit 1;fi
# A grab/import disagreement is not repaired by choosing the grab parent alone.
jq '.downloadLedger.job.originalWarning="Episode 1x01 was not found in the grabbed release"' "$STATE_FILE" >"$f/blocked";mv "$f/blocked" "$STATE_FILE"
if identity_repair_snapshot Sonarr job "$f/plan";then exit 1;fi
[[ "$IDENTITY_REPAIR_STATUS" == review && "$IDENTITY_REPAIR_REASON" == *disagrees* ]]
printf 'Authoritative two-scan identity repair, preserved pre-file/audit evidence, stale replay protection and mixed/provider conflict holds passed\n'

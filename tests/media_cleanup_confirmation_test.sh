#!/bin/bash
# No APIs, media, Docker or notifications. Fresh pass orchestration only.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
source "$repo/user_script/media_cleanup.sh"
MC_ROOT="$f/root";mkdir -p "$MC_ROOT/state/arr"
printf '{"episodes":{"1":{"seriesId":42,"missingRuns":1}},"sidecarManifests":{}}' >"$MC_ROOT/state/arr/sonarr-state.json"
printf '{"movies":{},"sidecarManifests":{}}' >"$MC_ROOT/state/arr/radarr-state.json"
MC_TMP="$f";MC_ARGS=();MC_DRY_RUN=false;MC_CONFIRM_RECHECK_ENABLED=true
MC_CONFIRM_MAX_PASSES=3;MC_CONFIRM_RECHECK_SECONDS=300;MC_CONFIRM_MIN_REMAINING_SECONDS=600
MC_DEADLINE=$(( $(date +%s)+2700 ));MC_RESULT=RUNNING;MC_OUTCOMES=''
mc_log(){ :; };mc_note(){ :; };mc_work_allowed(){ return 0; }
waits=0;calls=0
mc_confirmation_wait(){ waits=$((waits+1)); }
row(){ jq -nc --argjson waiting "$1" --argjson late "$2" --arg status "${3:-COMPLETED}" '{module:"arr",status:$status,reason:"Fresh native result",duration_seconds:10,exit:0,metrics:{applications:[{application:"SONARR",inventoryComplete:true,awaitingConfirmation:$waiting,lateSidecarsAwaitingConfirmation:$late,errors:0,episodeActions:1,sidecarsQuarantined:2}]}}'; }
seed(){ row 1 0 >"$f/arr.result.json";jq -s . "$f/arr.result.json" >"$f/outcomes.json"; }
mc_run_module(){
 [[ "$1 $2" == 'arr all' ]]
 calls=$((calls+1))
 jq -e '.sonarr==[42] and .radarr==[]' "$f/confirmation-targets.json" >/dev/null
 # Second pass confirms media absence but discovers an unrecorded sidecar.
 # Third pass confirms that sidecar independently, then no further retry.
 if ((calls==1));then row 0 1 >"$f/arr.result.json";else row 0 0 >"$f/arr.result.json";fi
 jq --slurpfile next "$f/arr.result.json" '.+$next' "$f/outcomes.json" >"$f/next";mv "$f/next" "$f/outcomes.json"
}
seed;mc_confirmation_rechecks
[[ $calls==2 && $waits==2 ]]
jq -e 'length==1 and .[0].confirmationPasses==3 and .[0].confirmationWaitSeconds==600 and .[0].metrics.applications[0].episodeActions==3 and .[0].metrics.applications[0].sidecarsQuarantined==6 and .[0].metrics.applications[0].awaitingConfirmation==0 and (.[0].passes|length)==3' "$f/outcomes.json" >/dev/null
# Failed/limited evidence never becomes another automatic mutation attempt.
for status in FAILED DEFERRED;do
 row 1 1 "$status" >"$f/arr.result.json";jq -s . "$f/arr.result.json" >"$f/outcomes.json"
 before=$calls;mc_confirmation_rechecks;[[ $calls==$before ]]
done
# No shared-time-budget extension, and no second pass during previews.
seed;before=$calls;MC_DEADLINE=$(( $(date +%s)+899 ));mc_confirmation_rechecks;[[ $calls==$before ]]
MC_DEADLINE=$(( $(date +%s)+2700 ));MC_DRY_RUN=true;mc_confirmation_rechecks;[[ $calls==$before ]]
# An early second-pass failure cannot reuse first-pass counters/proof.
MC_DRY_RUN=false;seed
mc_run_module(){
 rm -f "$f/arr.result.json"
 jq '.+[{module:"arr",status:"FAILED",reason:"Early fixture failure",duration_seconds:1,exit:2,metrics:{}}]' "$f/outcomes.json" >"$f/next";mv "$f/next" "$f/outcomes.json"
}
mc_confirmation_rechecks
[[ "$MC_RESULT" == ATTENTION ]]
jq -e '.[0].status=="FAILED" and .[0].metrics.applications[0].episodeActions==1 and .[0].metrics.applications[0].inventoryComplete==false and .[0].confirmationRemainingRecords==null' "$f/outcomes.json" >/dev/null
# Only native observations from the current pass admit another pass.
STATE_FILE="$f/native-state.json";RUN_AT=current;CONFIRMATION_RUNS=2
APP_CONTEXT=SONARR;MC_COMPONENT_STARTED=$(date +%s);MC_CATALOGUE_COMPLETE=true;MC_COMPONENT_COMPLETED=true
log(){ :; }
printf '{"episodes":{"1":{"everHadFile":true,"missingRuns":1,"lastObservedAt":"current"},"2":{"everHadFile":true,"missingRuns":1,"lastObservedAt":"old"}},"sidecarManifests":{"1":{"cleanupPending":true,"cleanupLastAttemptAt":"current","lateSidecarCandidates":[{}]},"2":{"cleanupPending":true,"cleanupLastAttemptAt":"old","lateSidecarCandidates":[{}]}}}' >"$STATE_FILE"
mc_arr_metrics
jq -e '.awaitingConfirmation==1 and .lateSidecarsAwaitingConfirmation==1' "$f/arr-SONARR.metrics.json" >/dev/null
printf 'PASS: fresh 2nd/3rd observations, accurate action totals, failure/deferral veto, shared deadline and preview protection\n'

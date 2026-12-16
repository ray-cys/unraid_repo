#!/usr/bin/env bash
# Actual shared reconciliation, native outcome wording and pruning; no network/media.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
awk '/^# MODULE: ARR/{common=1;next} /^mc_arr\(\) \(/{body=1;next} body&&/^main "\$@"$/{exit} !common||body{print}' "$repo/user_script/media_cleanup.sh" >"$f/module.sh"
source "$f/module.sh"
WORK_STATE="$f/state";VERIFY_RUNTIME_DIR=$f;STATE_DIR=$f;RUNTIME_DIR=$f
PENDING_ACTIONS_FILE="$f/journal";NOTIFICATION_BATCH="$f/batch";: >"$NOTIFICATION_BATCH"
RUN_AT=2026-12-16T21:00:00+0800;DRY_RUN=false;MC_CATALOGUE_COMPLETE=true
log(){ :; }
api_delete(){ echo 'Unexpected native mutation' >&2;exit 99; }
api_put_json(){ api_delete; }
append_notification_record(){ printf '%s\n' "$8" >>"$f/events"; }
for kind in series movie;do
 case "$kind" in series)APP_CONTEXT=SONARR;holds=seriesRetirements;actions=seriesActions;idfield=seriesId;;movie)APP_CONTEXT=RADARR;holds=movieRetirements;actions=movies;idfield=movieId;;esac
 seed(){
  jq -n --arg holds "$holds" --arg actions "$actions" --arg idfield "$idfield" '{unknown:{keep:true},episodes:{"1":{seriesId:42,keep:true}},sidecarManifests:{"42":{keep:true}},performance:{pending:{"42":"retirement","47":"folder cleanup"}},($actions):{"42":{retirementWait:{reason:"old blocker"},retirementHistory:[range(0;12)|{keep:.}]}},($holds):{
   "42":{title:"Same title",startedAt:"2026-12-01T00:00:00+0800",removedFromArrAt:null,suppressed:false,custom:"preserved"},
   "43":{title:"Same title",startedAt:"2026-12-02T00:00:00+0800",suppressed:false},
   "44":{startedAt:"old",removedFromArrAt:"verified-script-removal"},
   "45":{startedAt:null,cancellationReason:"keep"},"46":{startedAt:"old",suppressed:true},"47":{title:"Orphan hold",startedAt:"old",suppressed:false}}}|.[$holds] |= with_entries(.value[$idfield]=(.key|tonumber))' >"$WORK_STATE"
  printf '{"version":1,"actions":{}}' >"$PENDING_ACTIONS_FILE"
  printf '[{"id":43,"title":"Same title"}]' >"$f/catalog"
  : >"$f/events";cp "$WORK_STATE" "$f/before"
 }
 seed
 mc_reconcile_absent_retirements "$kind" "$f/catalog"
 jq -e --arg holds "$holds" --arg actions "$actions" --arg now "$RUN_AT" '
  .unknown.keep and .episodes["1"].keep and .sidecarManifests["42"].keep and
  .[$holds]["42"].startedAt==null and .[$holds]["42"].closedAt==$now and .[$holds]["42"].removedFromArrAt==null and .[$holds]["42"].custom=="preserved" and
  .[$holds]["47"].startedAt==null and .[$holds]["43"].startedAt=="2026-12-02T00:00:00+0800" and
  .[$holds]["44"].removedFromArrAt=="verified-script-removal" and .[$holds]["45"].cancellationReason=="keep" and .[$holds]["46"].suppressed and
  (.[$actions]["42"].retirementHistory|length)==12 and .[$actions]["42"].retirementHistory[-1].outcome=="entry_absent" and .[$actions]["42"].retirementHistory[-1].startedAt=="2026-12-01T00:00:00+0800" and
  .[$actions]["42"].retirementWait==null and .performance.pending["42"]==null and .performance.pending["47"]=="folder cleanup"' "$WORK_STATE" >/dev/null
 [[ $(wc -l <"$f/events") -eq 2 ]]
 jq -e '.workflow=="retirement" and .outcome=="reconciled" and .finalStage=="Hold closed; Arr entry already absent" and .disposition.nativeArrBin=="not_used" and (.action|contains("no API deletion"))' "$f/events" >/dev/null
 cp "$WORK_STATE" "$f/reconciled"
 mc_reconcile_absent_retirements "$kind" "$f/catalog"
 cmp "$WORK_STATE" "$f/reconciled";[[ $(wc -l <"$f/events") -eq 2 ]]
 # Existing 14-day retention also handles orphan closed holds, not manifests/current IDs.
 jq --arg holds "$holds" --argjson old "$(( $(date +%s)-15*86400 ))" '.[$holds]["42"].absentFromArrEpoch=$old|.[$holds]["47"].absentFromArrEpoch=$old|.[$holds]["43"]+={closedAt:"old",absentFromArrEpoch:$old}' "$WORK_STATE" >"$f/next";mv "$f/next" "$WORK_STATE"
 STATE_PRUNED=0;STATE_PRUNE_ABSENT_DAYS=14
 if [[ "$kind" == series ]];then sonarr_prune_state "$(cat "$f/catalog")" || exit 1;else radarr_prune_state "$f/catalog" || exit 1;fi
 jq -e --arg holds "$holds" '.[$holds]["47"]==null and .[$holds]["42"]!=null and .[$holds]["43"]!=null' "$WORK_STATE" >/dev/null
 seed;DRY_RUN=true;mc_reconcile_absent_retirements "$kind" "$f/catalog";cmp "$WORK_STATE" "$f/before";[[ ! -s "$f/events" ]];DRY_RUN=false
 seed;MC_CATALOGUE_COMPLETE=false
 ! mc_reconcile_absent_retirements "$kind" "$f/catalog" 2>/dev/null;cmp "$WORK_STATE" "$f/before";MC_CATALOGUE_COMPLETE=true
 for invalid in '{}' '{"records":[]}' '[{"id":43},{"id":43}]' '[{"id":0}]' '[{"id":"43"}]';do
  seed;printf '%s' "$invalid" >"$f/catalog"
  ! mc_reconcile_absent_retirements "$kind" "$f/catalog" 2>/dev/null;cmp "$WORK_STATE" "$f/before"
 done
 seed;jq -n --arg app "$APP_CONTEXT" '{version:1,actions:{pending:{app:$app,kind:"api"}}}' >"$PENDING_ACTIONS_FILE";cp "$PENDING_ACTIONS_FILE" "$f/journal-before"
 ! mc_reconcile_absent_retirements "$kind" "$f/catalog" 2>/dev/null;cmp "$WORK_STATE" "$f/before";cmp "$PENDING_ACTIONS_FILE" "$f/journal-before"
 # An empty complete catalogue is valid evidence of exact-ID absence.
 seed;echo '[]' >"$f/catalog";mc_reconcile_absent_retirements "$kind" "$f/catalog"
 jq -e --arg holds "$holds" '.[$holds]["43"].startedAt==null' "$WORK_STATE" >/dev/null
 done
printf 'Both Arr apps: exact-ID closure, same-title re-add isolation, truthful outcomes, idempotence, malformed/incomplete/journal vetoes, dry-run and protected orphan pruning passed\n'

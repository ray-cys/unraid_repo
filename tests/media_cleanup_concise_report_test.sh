#!/usr/bin/env bash
# Real grouping/delivery semantics, no network or media operations.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/media_cleanup.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
jq -n '
def e($id;$native;$workflow;$outcome;$action):
 {id:$id,module:"arr",subject:"same title",message:$action,importance:"normal",epoch:100,observedAt:"2026-12-01T04:00:00+08:00",presentation:{schema:1,entity:{app:"Sonarr",id:$native,label:"Same title"},workflow:$workflow,outcome:$outcome,action:$action,nextStep:"Hold remains active."}};
{topics:{},events:[
 e("start";42;"retirement-start";"pending";"Old hold started"),
 e("tags";42;"tags";"completed";"Transient plex-deleted tag"),
 e("retire";42;"retirement";"completed";"Arr entry removed; import-list exclusion added."),
 e("folder";42;"folder-cleanup";"completed";"Quarantined 3 sidecars; removed 1 empty folder."),
 e("other";43;"retirement-start";"pending";"New 7-day hold started"),
 {id:"alert",module:"main",subject:"API unavailable",importance:"alert",message:"Arr API failed; payload retained",epoch:200},
 {id:"sab1",module:"sab",subject:"SAB",eventGroup:"run1",sourceOffset:0,importance:"normal",message:"Completed downloads: COMPLETED; quarantined 1 payload(s), 3 GB.\n- Quarantined [sonarr] Complete.Release.",epoch:300},
 {id:"sab2",module:"sab",subject:"SAB",eventGroup:"run1",sourceOffset:131,importance:"normal",message:"Name.S01E01: /mnt/source -> /mnt/quarantine (3 GB); exact import proof.\n",epoch:300}
]}' >"$f/raw"
mc_email_events <"$f/raw" >"$f/rendered"
mc_entity_email_body "$f/rendered" >"$f/mail"
[[ $(grep -c '^\- \[Sonarr\] Same title' "$f/mail") == 2 ]]
grep -q 'Complete.Release.Name.S01E01 — moved to download quarantine' "$f/mail"
grep -q 'Arr entries removed: 1 | Retirement holds started: 2' "$f/mail"
grep -q 'API unavailable — NEEDS ATTENTION' "$f/mail"
grep -q '^Needs attention$' "$f/mail"
grep -q '^Completed$' "$f/mail"
grep -q '^Waiting$' "$f/mail"
jq -e 'any(.[];.id=="retire" and .emailSection=="Completed") and any(.[];.id=="other" and .emailSection=="Waiting")' "$f/rendered" >/dev/null
[[ $(grep -n 'API unavailable' "$f/mail"|cut -d: -f1) -lt $(grep -n '^\- \[Sonarr\]' "$f/mail"|head -1|cut -d: -f1) ]]
! grep -q 'Transient plex-deleted\|Old hold started\|References:\|Observed/queued:\|/mnt/' "$f/mail"
jq -e --slurpfile raw "$f/raw" 'length==8 and all(.[];. as $e|any($raw[0].events[];.id==$e.id and .message==$e.originalMessage and (.message|length)==$e.consumed))' "$f/rendered" >/dev/null
# A cancellation supersedes old tags/start notices without discarding source
# events. Separate actions share the same exact entity heading.
jq -n '{events:[
 {id:"old-tag",module:"arr",subject:"Fixture",message:"Intermediate deletion marker",importance:"normal",epoch:100,presentation:{schema:1,entity:{app:"Sonarr",id:44,label:"Fixture"},workflow:"tags",outcome:"completed",action:"Intermediate deletion marker"}},
 {id:"old-start",module:"arr",subject:"Fixture",message:"Old hold started",importance:"normal",epoch:200,presentation:{schema:1,entity:{app:"Sonarr",id:44,label:"Fixture"},workflow:"retirement-start",outcome:"pending",action:"Old hold started"}},
 {id:"cancel",module:"arr",subject:"Fixture",message:"Permission removed",importance:"normal",epoch:300,presentation:{schema:1,entity:{app:"Sonarr",id:44,label:"Fixture"},workflow:"retirement",outcome:"cancelled",finding:"Retirement cancelled.",finalStage:"Retirement cancelled; Arr entry retained",action:"retire-series removed. Monitoring is not automatically re-enabled.",nextStep:"Re-add permission to start a new seven-day hold."}},
 {id:"final-tag",module:"arr",subject:"Fixture",message:"Tags reconciled",importance:"normal",epoch:300,presentation:{schema:1,entity:{app:"Sonarr",id:44,label:"Fixture"},workflow:"tags",outcome:"completed",action:"Tags reconciled"}},
 {id:"cleanup",module:"arr",subject:"Fixture",message:"Sidecars recycled",importance:"normal",epoch:300,presentation:{schema:1,entity:{app:"Sonarr",id:44,label:"Fixture"},workflow:"folder-cleanup",outcome:"completed",action:"Two sidecars moved to native bin."}}
]}' >"$f/cancel-raw"
mc_email_events <"$f/cancel-raw" >"$f/cancel-rendered"
jq -r '.[]|select(.message!="")|.message' "$f/cancel-rendered" >"$f/cancel-mail"
[[ $(grep -c '^\- \[Sonarr\] Fixture' "$f/cancel-mail") == 1 ]]
grep -q 'Stage: Retirement cancelled; Arr entry retained' "$f/cancel-mail"
grep -q 'Monitoring is not automatically re-enabled' "$f/cancel-mail"
grep -q 'new seven-day hold' "$f/cancel-mail"
grep -q 'Two sidecars moved to native bin' "$f/cancel-mail"
! grep -q 'Intermediate deletion marker\|Old hold started\|Tags reconciled\| — pending' "$f/cancel-mail"
jq -e 'length==5 and all(.[];.emailSection=="Completed")' "$f/cancel-rendered" >/dev/null
usr_ops_notify(){ printf '%s\0' "$@" >"$f/args"; }
body=$(cat "$f/mail")
media_ops_notify notify -i alert -m "$body"
python3 - "$f/args" "$body" <<'PY'
import pathlib,sys
assert pathlib.Path(sys.argv[1]).read_bytes().split(b'\0')[-2].decode()==sys.argv[2]
PY
printf 'Exact identities, stale-stage collapse, split SAB names, priority, source dates, raw acknowledgement and full-body pass-through passed\n'

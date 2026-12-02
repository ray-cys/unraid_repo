#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/media_cleanup.sh"
f=$(mktemp -d /tmp/media-entity-cleanup.XXXXXX);trap 'rm -rf "$f"' EXIT
jq -n '{events:[{id:"cleanup",module:"arr",subject:"[Sonarr] Trinity — cleanup completed",description:"action",message:"Sidecars quarantined: 4; empty directories removed: 1.",importance:"normal",epoch:1,presentation:{schema:1,entity:{app:"Sonarr",id:42,label:"Trinity"},outcome:"completed",finding:"Folder cleanup completed.",action:"Quarantined 4 sidecars; removed 1 empty folder.",nextStep:"None.",disposition:{text:"Script-managed quarantine; native Arr bin not used."}}},{id:"retirement",module:"arr",subject:"[Sonarr] Trinity — retirement completed",description:"resolved",message:"Arr entry removed; exclusion added.",importance:"normal",epoch:2,presentation:{schema:1,entity:{app:"Sonarr",id:42,label:"Trinity"},outcome:"completed",finding:"30-day hold completed.",action:"Arr entry removed; import-list exclusion added.",nextStep:"None.",disposition:{text:"No library media moved by retirement."}}}],topics:{}}' >"$f/raw"
mc_email_events <"$f/raw" >"$f/rendered"
mc_entity_email_body "$f/rendered" >"$f/email"
[[ $(grep -c '^- \[Sonarr\] Trinity' "$f/email") -eq 1 ]]
grep -q 'Quarantined 4 sidecars' "$f/email";grep -q 'import-list exclusion added' "$f/email"
grep -q 'native Arr bin not used' "$f/email";grep -q 'No library media moved' "$f/email"
jq -e 'length==2 and (map(.id)|sort)==["cleanup","retirement"] and all(.[];.originalMessage!="" and .consumed>0)' "$f/rendered" >/dev/null
printf 'Cleanup one-entity presentation preserves native IDs, both actions, exact file disposition and both raw delivery receipts\n'

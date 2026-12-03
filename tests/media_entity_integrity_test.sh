#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/media_integrity_audit.sh"
f=$(mktemp -d /tmp/media-entity-integrity.XXXXXX);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATUS_DIR=$f/status;mkdir "$STATUS_DIR" "$STATE_DIR/state" "$STATE_DIR/reports"
NOTIFY_BIN=$f/notify;printf '#!/bin/sh\nexit 0\n' >"$NOTIFY_BIN";chmod 755 "$NOTIFY_BIN"
STATE_FILE=$f/missing.gz;RECOVERY_FILE=$f/recovery;STATE_EXPORT_LOCK=$f/export;LOG_FILE=$f/audit.log
jq -n '{schema:1,files:{"series/Show/Season 01/S01E01.mkv":{identity:["1","2","3","4","5"],observedAt:1,issue:{id:"one",kind:"unverified_container",firstSeen:1,confirmed:false,alertable:true,evidence:"Invalid header"}},"series/Show/Season 01/S01E02.mkv":{identity:["1","2","3","4","6"],observedAt:1,issue:{id:"two",kind:"unverified_stream",firstSeen:1,confirmed:false,alertable:true,evidence:"Stream unverified"}}},resolved:[]}' >"$f/state.json"
printf '{"inventoryComplete":true,"inventoryFiles":2}' >"$f/stats.json"
jq -n --argjson now "$(date +%s)" '{schema:1,workflow:"arr-native",actions:{job:{app:"Sonarr",path:"series/Show/Season 01/S01E01.mkv",status:"downloading",reason:"Exact replacement release grabbed; awaiting import",startedAt:$now}}}' >"$RECOVERY_FILE"
recovery_valid(){ return 0; };usr_scripts_schedule_evidence(){ printf '{}'; }
integrity_notify(){ printf '%s' "${@: -1}" >"$f/email"; }
render_report WARNING fixture
[[ $(grep -c '^- \[Media integrity\] Show' "$f/email") -eq 1 ]]
[[ $(grep -c 'NEEDS ATTENTION' "$f/email") -eq 1 ]];grep -q 'Next step:' "$f/email"
grep -q 'S01E01.mkv' "$f/email";grep -q 'S01E02.mkv' "$f/email";grep -q 'awaiting import' "$f/email"
! grep -q 'Pending verification' "$f/email" # no repeated per-event status boilerplate
printf 'Integrity file findings and replacement progress share one exact media-directory entry; evidence/outcome references retained\n'

# The common delivery wrapper must not reinterpret/truncate the structured report.
usr_ops_notify(){ local prev='' arg;for arg in "$@";do if [[ "$prev" == -m ]];then printf '%s' "$arg" >"$f/delivered";fi;prev=$arg;done; }
media_ops_notify notify -i warning -d fixture -m "$(cat "$f/email")"
cmp "$f/email" "$f/delivered"
printf 'Structured integrity body survives the actual common notification wrapper unchanged\n'

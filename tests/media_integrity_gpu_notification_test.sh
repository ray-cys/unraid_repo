#!/bin/bash
# Isolated status/mail fixtures; no actual notifications or media access.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/media_integrity_audit.sh"
f=$(mktemp -d /tmp/integrity-gpu-mail.XXXXXX);trap 'rm -rf -- "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATUS_DIR=$f/status;mkdir "$STATUS_DIR";usr_ops_storage_prepare "$STATE_DIR"
STATE_FILE=$f/absent.gz;RECOVERY_FILE=$f/recovery;STATE_EXPORT_LOCK=$f/export;LOG_FILE=$f/log
NOTIFY_BIN=$f/notify;printf '#!/bin/sh\nexit 0\n' >"$NOTIFY_BIN";chmod 755 "$NOTIFY_BIN"
printf '{"schema":1,"files":{},"resolved":[]}' >"$f/state.json"
printf '{"schema":1,"workflow":"arr-native","actions":{}}' >"$RECOVERY_FILE"
printf '{"inventoryComplete":true,"gpuStatus":"unavailable","gpuReason":"Intel driver missing","cpuSamplesPassed":3,"gpuSamplesPassed":0}' >"$f/stats.json"
recovery_valid(){ return 0; };usr_scripts_schedule_evidence(){ printf '{}'; }
integrity_notify(){ printf '%s' "${@: -1}" >"$f/email";printf x >>"$f/deliveries"; }
render_report OK fixture
[[ $(cat "$f/deliveries") == x ]];grep -q 'Intel GPU unavailable; CPU sampling continues' "$f/email"
jq -e '.status=="WARNING" and .auditAttention==true and .activeFindings==0 and .replacementCandidates==0' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
render_report OK fixture
[[ $(cat "$f/deliveries") == x ]]
printf '{"inventoryComplete":true,"gpuStatus":"available","gpuReason":"Intel GPU ready","cpuSamplesPassed":0,"gpuSamplesPassed":3}' >"$f/stats.json"
render_report OK fixture
[[ $(cat "$f/deliveries") == x ]]
jq -e '.status=="OK" and .notification=="suppressed"' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
# Unverified timing/decoder observations remain visible in evidence without
# presenting an otherwise successful audit as media damage or sending mail.
printf '{"schema":1,"files":{"movies/pending.mkv":{"identity":["1","2","3","4","5"],"issue":{"id":"pending","kind":"unverified_short_decode","confirmed":false,"confirmedRuns":0,"alertable":false,"evidence":"Awaiting stream timing proof"}}},"resolved":[]}' >"$f/state.json"
render_report OK fixture
jq -e '.status=="OK" and .notification=="suppressed" and .activeFindings==1 and .actionableFindings==0 and .replacementCandidates==0' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
[[ $(cat "$f/deliveries") == x ]]
printf 'GPU setup limitation is operational attention, not media corruption; unchanged reminders bounded and healthy checks silent\n'

# Resource failures produce one operational group while all titles stay in evidence.
jq -n '{schema:1,resolved:[],files:(reduce ["Heretic","Grey","Poor Things","Revenant"][] as $n ({}; .["movies/"+$n+"/file.mkv"]={identity:["1","2","3","4","5"],issue:{id:$n,kind:"unverified_tool_or_resource",confirmed:false,confirmedRuns:0,alertable:true,evidence:"Out of memory"}}))}' >"$f/state.json"
render_report OK fixture
[[ $(grep -c 'Verifier resource checks' "$f/email") == 1 ]]
! grep -q 'Heretic.*NEEDS ATTENTION' "$f/email"
jq -e '.replacementCandidates==0 and .actionableFindings==4' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
printf 'Resource limitations grouped once; exact findings remain unconfirmed and retained\n'

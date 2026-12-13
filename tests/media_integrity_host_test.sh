#!/bin/bash
# shellcheck disable=SC2034
# Temporary host-state and notification fixtures; no Docker/library actions.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/media_integrity_audit.sh"
fixture=$(mktemp -d /tmp/media-integrity-host-test.XXXXXX)
trap 'rm -rf -- "$fixture"' EXIT
STATE_DIR="$fixture/state";STATUS_DIR="$fixture/status";TMP_DIR="$fixture/tmp"
mkdir -p "$STATE_DIR" "$STATE_DIR/state" "$STATE_DIR/reports" "$STATUS_DIR" "$TMP_DIR"
STATE_FILE="$STATE_DIR/state.json.gz";PREVIOUS_STATE_FILE="$STATE_DIR/state.previous.json.gz"
LOG_FILE="$STATE_DIR/audit.log";STATE_EXPORT_LOCK="$fixture/export.lock"
NOTIFY_BIN="$fixture/notify"
printf '{"schema":1,"files":{}}' | gzip -c >"$PREVIOUS_STATE_FILE"
printf corrupt >"$STATE_FILE"
load_state
[[ "$RECOVERY_NOTE" == *'previous validated'* ]]
gzip -dc "$PREVIOUS_STATE_FILE" | jq -e '.schema==1' >/dev/null
# JSON payload beyond exec argument limits travels through files/stdin only.
head -c 250000 /dev/urandom | base64 >"$fixture/blob"
jq -n --rawfile blob "$fixture/blob" '{schema:1,files:{},padding:$blob}' >"$fixture/large.json"
gzip -c "$fixture/large.json" | base64 | tr -d '\n' >"$fixture/payload"
jq -n --rawfile payload "$fixture/payload" '{type:"checkpoint",payload:$payload,stats:{inventoryFiles:0,inventoryComplete:true,quickPassed:0,segmentsPassed:0,cyclesCompleted:0}}' >"$fixture/event.json"
event=$(cat "$fixture/event.json")
save_checkpoint "$event"
unpack_state "$STATE_FILE"
[[ $(jq -r '.padding|length' "$TMP_DIR/state.json") -gt 200000 ]]
printf '#!/bin/sh\nexit 1\n' >"$NOTIFY_BIN";chmod 755 "$NOTIFY_BIN"
WORKER_FINISHED=true;MODE=scan
write_report OK fixture
[[ -f "$STATE_DIR/state/pending-notification.json" ]]
jq -e '.notification=="failed"' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
printf '#!/bin/sh\nprintf "sent\\n" >>"%s/calls"\n' "$fixture" >"$NOTIFY_BIN"
write_report OK fixture
[[ ! -e "$STATE_DIR/state/pending-notification.json" ]]
write_report OK fixture
[[ $(wc -l <"$fixture/calls") == 1 ]]
MODE=inventory;write_report INVENTORY_ONLY fixture
[[ $(wc -l <"$fixture/calls") == 1 ]]
# Routine healthy work and healthy recovery transitions remain silent.
RECOVERY_NOTE="";MODE=scan
write_report OK 'Healthy ordinary scan'
jq -e '.notification=="suppressed"' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
[[ $(wc -l <"$fixture/calls") == 1 ]]
# Progress changes alone never generate a healthy email.
printf '{"inventoryComplete":true,"quickPassed":99,"segmentsPassed":42}' >"$TMP_DIR/stats.json"
write_report OK 'More healthy progress'
[[ $(wc -l <"$fixture/calls") == 1 ]]
# An actual worker failure still notifies with operational detail.
write_report FAILED 'Decoder worker unexpectedly exited'
[[ $(wc -l <"$fixture/calls") == 2 ]]
# Resolving the failure does not produce a success email.
write_report OK 'Recovered worker'
[[ $(wc -l <"$fixture/calls") == 2 ]]
# Findings and recovery failures must contain useful actions/evidence, while
# changed progress alone must not resend the same incident.
RECOVERY_FILE="$STATE_DIR/recovery.json"
jq '.files["series/Example/episode.mkv"]={identity:["1","2","3","4","5"],issue:{id:"finding",identity:["1","2","3","4","5"],kind:"decode_error",proofVersion:7,origin:"decode",confirmationMethod:"dual-normal-video-v2",streamEvidence:[{primary:true,type:"video",dualNormalFailed:true,kind:"decode_error",exit:1}],confirmationKey:"fixture",confirmed:true,confirmedRuns:2,evidence:"Invalid NAL unit",offset:600}}' "$TMP_DIR/state.json" >"$fixture/new-state"
gzip -c "$fixture/new-state" >"$STATE_FILE"
jq -n --argjson now "$(date +%s)" '{schema:1,workflow:"arr-native",actions:{("a"*64):{app:"Sonarr",parentId:20,fileId:31,targets:[32],path:"series/Example/episode.mkv",identity:["1","2","3","4","5"],events:[],status:"review",startedAt:$now,updatedAt:$now,reason:"Search response unavailable; no retry"}}}' >"$RECOVERY_FILE"
write_report WARNING 'Recovery needs review'
jq -e '.status=="WARNING" and .recoveryAttention==1 and (.body|contains("Search response unavailable; no retry")) and (.body|contains("Invalid NAL unit")) and (.body|contains("Next action:"))' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
[[ $(wc -l <"$fixture/calls") == 3 ]]
printf '{"inventoryComplete":true,"quickPassed":100,"segmentsPassed":99}' >"$TMP_DIR/stats.json"
write_report WARNING 'More progress with unchanged finding'
[[ $(wc -l <"$fixture/calls") == 3 ]]
jq '.sentAt=1' "$STATE_DIR/state/notified.json" >"$fixture/aged-notice";mv "$fixture/aged-notice" "$STATE_DIR/state/notified.json"
write_report WARNING 'Unchanged finding after seven days'
[[ $(wc -l <"$fixture/calls") == 3 ]]
# Verified replacements generate one grouped completion email, then deduplicate.
jq '.actions[].status="recovered"' "$RECOVERY_FILE" >"$fixture/new-recovery";mv "$fixture/new-recovery" "$RECOVERY_FILE"
jq '.files[].issue=null' "$fixture/new-state" | gzip -c >"$STATE_FILE"
write_report OK 'Recovery verified'
[[ $(wc -l <"$fixture/calls") == 4 ]]
write_report OK 'Repeated verified observation'
[[ $(wc -l <"$fixture/calls") == 4 ]]
# Completion delivery failure remains pending until acknowledged by notify;
# successful retry produces one completion message, then remains quiet.
jq '.actions[("b"*64)]=(.actions[("a"*64)]+{reason:"Another verified native replacement"})' "$RECOVERY_FILE" >"$fixture/new-recovery";mv "$fixture/new-recovery" "$RECOVERY_FILE"
printf '#!/bin/sh\nexit 1\n' >"$NOTIFY_BIN"
write_report OK 'Completion delivery failure'
[[ -f "$STATE_DIR/state/pending-notification.json" ]]
printf '#!/bin/sh\nprintf "sent\\n" >>"%s/calls"\n' "$fixture" >"$NOTIFY_BIN"
write_report OK 'Completion delivery retry'
[[ $(wc -l <"$fixture/calls") == 5 && ! -e "$STATE_DIR/state/pending-notification.json" ]]
write_report OK 'Duplicate completion poll'
[[ $(wc -l <"$fixture/calls") == 5 ]]
# A guard probe must release its shared lock immediately, never for the scan.
lock="$fixture/backup.lock";touch "$lock"
probe_lock "$lock"
flock -n "$lock" true
printf 'Previous-state recovery, file-backed large checkpoints, notification retry/dedup, inventory silence and short backup-lock checks passed\n'
# Initial transient resource/time failures remain visible locally but quiet.
jq '.resolved=[] | .files={"movies/transient.mkv":{identity:["1","2","3","4","5"],issue:{id:"transient",kind:"unverified_timeout",confirmed:false,confirmedRuns:0,alertable:false,evidence:"Decode time budget exceeded"}}}' "$TMP_DIR/state.json" | gzip -c >"$STATE_FILE"
old_calls=$(wc -l <"$fixture/calls")
write_report WARNING 'Initial transient audit problem; retry scheduled'
[[ $(wc -l <"$fixture/calls") == "$old_calls" ]]
jq -e '.notification=="suppressed" and .activeFindings==1 and .replacementCandidates==0 and .actionableFindings==0' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
gzip -dc "$STATE_FILE" | jq '.files[].issue |= (.alertable=true | .kind="unverified_tool_or_resource" | .evidence="Persistent verifier resource failure")' | gzip -c >"$fixture/persistent.gz";mv "$fixture/persistent.gz" "$STATE_FILE"
write_report WARNING 'Persistent audit problem; no replacement authorised'
[[ $(wc -l <"$fixture/calls") == $((old_calls+1)) ]]
jq -e '.notification=="sent" and .replacementCandidates==0 and .actionableFindings==1' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
printf 'Initial transient findings remain quiet; persistent audit problems notify without replacement candidates\n'
# Replacement counts and wording use the same primary-proof requirement.
gzip -dc "$STATE_FILE" | jq '.files["movies/transient.mkv"] |= (. as $f | .issue={id:"primary",kind:"decode_error",identity:$f.identity,proofVersion:7,origin:"decode",confirmationMethod:"dual-normal-video-v2",confirmationKey:"fixture",confirmed:true,confirmedRuns:2,streamEvidence:[{index:0,type:"video",codec:"h264",primary:true,dualNormalFailed:true,kind:"decode_error",exit:1,complete:false}]})' | gzip -c >"$fixture/primary.gz";mv "$fixture/primary.gz" "$STATE_FILE"
write_report WARNING 'Confirmed primary failure fixture'
jq -e '.replacementCandidates==1 and (.body|contains("Primary-video failure")) and (.body|contains("#0 video (h264; primary)"))' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
gzip -dc "$STATE_FILE" | jq '.files[].issue.streamEvidence[].primary=false' | gzip -c >"$fixture/aux.gz";mv "$fixture/aux.gz" "$STATE_FILE"
write_report WARNING 'Primary evidence absent fixture'
jq -e '.replacementCandidates==0 and .actionableFindings==0' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
# Progress and last-path changes never bypass grouped incident deduplication.
old_calls=$(wc -l <"$fixture/calls")
jq '.uniqueFilesAttempted=42 | .uniqueFilesOpened=40 | .uniqueFilesPartiallyDecoded=12' "$TMP_DIR/stats.json" >"$fixture/stats-new";mv "$fixture/stats-new" "$TMP_DIR/stats.json"
gzip -dc "$STATE_FILE" | jq '.lastActivity.attempt={path:"movies/Example.mkv",epoch:100,kind:"decode_range_passed",nextOffset:600,duration:7200}' | gzip -c >"$fixture/progress.gz";mv "$fixture/progress.gz" "$STATE_FILE"
write_report WARNING 'Same finding; more progress'
[[ $(wc -l <"$fixture/calls") == "$old_calls" ]]
jq -e '.progress.run.uniqueFilesAttempted==42 and .progress.lastActivity.attempt.path=="movies/Example.mkv" and .notification=="suppressed"' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
# Quiet transient rows cannot hide a primary failure beyond the display limit.
jq -n --argjson now "$(date +%s)" '{schema:1,files:((reduce range(0;12) as $i ({}; .["movies/Quiet\($i)/file.mkv"]={identity:["1","2","3","4","5"],issue:{id:("quiet"+($i|tostring)),kind:"unverified_timeout",confirmed:false,confirmedRuns:0,alertable:false,firstSeen:1,evidence:"timeout"}})) + {"movies/Critical/file.mkv":{identity:["1","2","3","4","5"],issue:{id:"priority",kind:"decode_error",identity:["1","2","3","4","5"],proofVersion:7,origin:"decode",confirmationMethod:"dual-normal-video-v2",confirmationKey:"fixture",confirmed:true,confirmedRuns:2,firstSeen:$now,streamEvidence:[{index:0,type:"video",codec:"h264",primary:true,dualNormalFailed:true,kind:"decode_error",exit:1,complete:false}],evidence:"Invalid NAL"}}})}' | gzip -c >"$STATE_FILE"
write_report WARNING 'Priority ordering fixture'
jq -e '.activeFindings==13 and .actionableFindings==1 and .displayedFindingIds==["priority"] and (.body|contains("- movies/Critical/file.mkv")) and (.body|contains("Quiet pending verification=12"))' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
# Preserve the primary incident while exposing its separate audit limitation.
gzip -dc "$STATE_FILE" | jq '.files["movies/Critical/file.mkv"].auditIssue={id:"separate-audit",kind:"read_error",evidence:"EIO",confirmed:false,confirmedRuns:0}' | gzip -c >"$fixture/separate.gz";mv "$fixture/separate.gz" "$STATE_FILE"
write_report WARNING 'Separate media and storage evidence fixture'
jq -e '.activeFindings==14 and .replacementCandidates==0 and (.displayedFindingIds|index("priority"))!=null and (.displayedFindingIds|index("separate-audit"))!=null' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
# Omitted rows rotate only on later existing delivery opportunities.
jq -n '{schema:1,files:(reduce range(0;12) as $i ({}; .["movies/Action\($i)/file.mkv"]={identity:["1","2","3","4","5"],issue:{id:("action"+($i|tostring)),kind:"read_error",evidence:"EIO",confirmed:false,confirmedRuns:0,firstSeen:1}}))}' | gzip -c >"$STATE_FILE"
write_report WARNING 'More findings than notification slots'
jq -e '(.displayedFindingIds|length)==8 and (.body|contains("4 omitted"))' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
jq '.displayedFindingIds' "$STATUS_DIR/media_integrity_audit.json" >"$fixture/shown-first"
old_calls=$(wc -l <"$fixture/calls")
write_report WARNING 'Same findings second scheduled run'
[[ $(wc -l <"$fixture/calls") == "$old_calls" ]]
jq '.sentAt=0' "$STATE_DIR/state/notified.json" >"$fixture/receipt";mv "$fixture/receipt" "$STATE_DIR/state/notified.json"
write_report WARNING 'Weekly reminder opportunity'
jq -e --slurpfile first "$fixture/shown-first" '[.displayedFindingIds[]|select(. as $id|($first[0]|index($id))==null)]|length==4' "$STATUS_DIR/media_integrity_audit.json" >/dev/null
printf 'Priority incidents remain visible; separate audit evidence and weekly-only omitted-row rotation passed\n'

# API-only ticks and benchmark slices intentionally do not inventory libraries.
# Their absence of inventory must never produce a false missing-coverage email.
printf '{"schema":1,"files":{}}' | gzip -c >"$STATE_FILE"
printf '{"mode":"recovery_tick","inventoryComplete":false}' >"$TMP_DIR/stats.json"
MODE=tick;RECOVERY_NOTE="";old_calls=$(wc -l <"$fixture/calls")
write_report OK 'API-only follow-up; inventory intentionally not performed'
[[ $(wc -l <"$fixture/calls") == "$old_calls" ]]
jq -e '.auditAttention==false and .notification=="suppressed"' "$STATUS_DIR/media_integrity_recovery.json" >/dev/null
printf 'Read-only API ticks do not create false incomplete-inventory alerts\n'
# Targeted imports advance actual decode evidence, never broad-scan freshness.
old_normal=$(jq -r '.lastRealScanAt' "$STATUS_DIR/media_integrity_audit.json")
printf '{"mode":"priority","targeted":true,"inventoryComplete":false,"mediaSecondsDecoded":30,"sampleFilesPassed":1}' >"$TMP_DIR/stats.json"
now=$(date +%s)
jq -n --argjson now "$now" '{schema:1,files:{},lastActivity:{decoded:{epoch:$now,path:"movies/current.mkv",kind:"sample_range_passed"}}}' | gzip -c >"$STATE_FILE"
MODE=priority;WORKER_FINISHED=true
write_report OK 'Exact import samples passed'
jq -e --argjson old "$old_normal" --argjson now "$now" '.lastRealScanAt==$old and .lastDecodeProgressAt>=$now and .notification=="suppressed"' "$STATUS_DIR/media_integrity_priority.json" >/dev/null
[[ $(integrity_saved_decode_at) -ge "$now" ]]
printf 'Priority sampling records real decoder freshness without advancing broad scan coverage\n'

# Persisted intermittent/first-confirmation rows cannot demand user action even
# before a worker migrates their old alertable=true flag. API ticks and scans
# must not resend an unchanged finding because GPU was unused in one invocation.
printf '{"schema":1,"files":{"series/Show/episode.mkv":{"identity":["1","2","3","4","5"],"issue":{"id":"intermittent","kind":"intermittent_error","alertable":true,"confirmed":false,"confirmedRuns":0,"evidence":"Invalid NAL\\nretry passed"}}}}' | gzip -c >"$STATE_FILE"
printf '{}' >"$TMP_DIR/stats.json"
MODE=priority;WORKER_FINISHED=false;before=$(wc -l <"$fixture/calls")
write_report WARNING 'Unconfirmed intermittent failure retained'
jq -e '.actionableFindings==0 and .replacementCandidates==0' "$STATUS_DIR/media_integrity_priority.json" >/dev/null
[[ $(wc -l <"$fixture/calls") == "$before" ]]
gzip -dc "$STATE_FILE" | jq '.files[].issue |= (.kind="decode_error" | .confirmed=true | .confirmedRuns=1)' | gzip -c >"$fixture/once.gz";mv "$fixture/once.gz" "$STATE_FILE"
write_report WARNING 'First observation awaits independent confirmation'
jq -e '.actionableFindings==0 and .replacementCandidates==0' "$STATUS_DIR/media_integrity_priority.json" >/dev/null
[[ $(wc -l <"$fixture/calls") == "$before" ]]
gzip -dc "$STATE_FILE" | jq '.files[].issue |= (.kind="read_error" | .evidence="EIO")' | gzip -c >"$fixture/read.gz";mv "$fixture/read.gz" "$STATE_FILE"
printf '{"gpuStatus":"available"}' >"$TMP_DIR/stats.json"
write_report WARNING 'Storage failure'
count=$(wc -l <"$fixture/calls")
((count==before+1))
MODE=tick;printf '{}' >"$TMP_DIR/stats.json"
write_report WARNING 'API tick; no GPU work'
[[ $(wc -l <"$fixture/calls") == "$count" ]]
echo 'Unconfirmed/intermittent findings stay quiet; storage faults alert once across scan/API modes'

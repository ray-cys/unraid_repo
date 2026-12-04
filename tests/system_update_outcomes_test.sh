#!/bin/bash
# Isolated outbox/journal evidence; no registry checks or real email/installers.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/system_update_coordinator.sh"
f=$(mktemp -d /tmp/update-outcomes.XXXXXX);trap 'rm -rf -- "$f"' EXIT
TMP_DIR="$f";STATE_DIR="$f";STATE_FILE="$f/state";POLICY_FILE="$f/policy";LOG_FILE="$f/log";STATE_EXPORT_LOCK="$f/export.lock"
mkdir -p "$STATE_DIR/reports"
NOTIFY_BIN="$f/notify";now=$(date +%s)
jq -n '{enabled:true,reportTime:"00:00",limits:{candidateHoldHours:6},docker:{metafusion:{allow:true,identity:"repo"},"plex-media-server":{allow:true,identity:"repo"},qbittorrent:{allow:true,identity:"repo"}}}' >"$POLICY_FILE"
jq -n --argjson now "$now" '{schema:1,items:( ["metafusion","plex-media-server","qbittorrent"]|map({key:("docker:"+.),value:{name:.,kind:"docker",identity:"repo",available:true,checkStatus:"VERIFIED",missingScans:0,candidate:"new",candidateSeenAt:($now-86400),holds:{candidate:"new",at:$now,nextAttemptAt:($now+3600),reasons:[{code:"window",reason:"Outside approved installation window"}]}}})|from_entries),jobs:{a:{item:"docker:kometa",name:"kometa",kind:"docker",status:"COMPLETED",previous:"old",candidate:"new",startedAt:($now-1200),verifiedAt:($now-900)},b:{item:"docker:plex-media",name:"plex-media",kind:"docker",status:"COMPLETED",previous:"old",candidate:"new",startedAt:($now-800),verifiedAt:($now-300),versionBefore:{version:"1.0",versionSource:"native-api"},versionAfter:{version:"1.1",versionSource:"native-api"}}},retired:{"docker:photoprism":{}},outbox:[],delivered:{}}' >"$STATE_FILE"
mutate '.items["docker:plex-media-server"].holds.reasons += [{code:"application",reason:"1 transcoding session(s), 0 background transcoder(s); update deferred; evidence checked yesterday"}]'
event normal 'Update installed; follow-up verification pending' 'kometa: older intermediate state' installed:a
event normal 'Update verified' 'kometa: verified' verified:a
event normal 'Update installed; startup verification pending' 'plex-media: older intermediate state' startup:b
event normal 'Update verified' 'plex-media: verified' verified:b
event normal 'Removed application/plugin retired from updates' 'photoprism: absent from two complete inventories' retired-update:docker:photoprism
daily_update_report
jq '[.outbox[].id]' "$STATE_FILE" >"$f/expected-ids"
before=$(sha256sum "$STATE_FILE")
printf '#!/bin/bash\nexit 1\n' >"$NOTIFY_BIN";chmod +x "$NOTIFY_BIN"
if flush_notifications;then echo 'Failed delivery accepted';exit 1;fi
[[ "$before" == "$(sha256sum "$STATE_FILE")" ]]
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >"%s/mail"\n' "$f" >"$NOTIFY_BIN"
flush_notifications
for name in kometa plex-media plex-media-server metafusion qbittorrent photoprism;do [[ $(grep -c -- "^- $name$" "$f/mail") == 1 ]];done
grep -q '2 verified, 3 waiting' "$f/mail"
grep -q 'Application version: 1.0 -> 1.1' "$f/mail"
grep -q 'Active transcoding (1 session)' "$f/mail"
if grep -qE 'Historical update condition|INSTALLED / OUTCOME|sha256:|/mnt/vault|older intermediate state|Observed:' "$f/mail";then exit 1;fi
jq -e --slurpfile ids "$f/expected-ids" '(.outbox|length)==0 and all($ids[0][];. as $id|.!=null)' "$STATE_FILE" >/dev/null
jq -e --slurpfile ids "$f/expected-ids" '. as $s|all($ids[0][];. as $id|$s.delivered[$id]>0)' "$STATE_FILE" >/dev/null
[[ -f "$STATE_DIR/reports/latest-update-details.txt" ]]
# In-progress states are not reported as completed or automatically as failures.
mutate '.items={} | .jobs={p:{item:"docker:plex-media-server",kind:"docker",name:"plex-media-server",status:"VERIFYING",verifiedScans:1,startedAt:1}}'
render_update_report >"$f/preview"
grep -q 'VERIFICATION IN PROGRESS' "$f/preview"
grep -q 'second successful verification check' "$f/preview"
if grep -q 'UPDATED SUCCESSFULLY\|NEEDS ATTENTION' "$f/preview";then exit 1;fi
mutate '.jobs.p.status="INTENT"'
render_update_report | grep -q 'Installation outcome has not yet been confirmed'
# Urgent attention keeps normal receipts queued and leaves all IDs on send failure.
mutate '.jobs.p.status="ATTENTION" | .jobs.p.reason="Installed digest differs from approved candidate" | .outbox=[] | .normalDeliveryIds=[]'
event normal 'Routine receipt' 'Keep until daily cutoff' routine
event alert 'Update outcome requires attention' 'plex-media-server: failed check' attention:p
flush_notifications
grep -q 'NEEDS ATTENTION' "$f/mail"
grep -q 'Installed digest differs' "$f/mail"
jq -e '(.outbox|length)==1 and .outbox[0].eventKey=="routine"' "$STATE_FILE" >/dev/null
# A late warning for a now-verified exact job is presented as resolved, not attention.
mutate '.outbox=[] | .jobs.p.status="COMPLETED" | .jobs.p.verifiedAt=now | .jobs.p.previous="old" | .jobs.p.candidate="new"'
event alert 'Update outcome requires attention' 'plex-media-server: earlier failed check' attention:p:late
# Bind this synthetic event to the same exact job rather than guessing by title.
mutate '.outbox|=map(.jobId="p")'
flush_notifications
grep -q 'UPDATED SUCCESSFULLY' "$f/mail"
grep -q 'earlier verification warning is resolved' "$f/mail"
if grep -q 'NEEDS ATTENTION' "$f/mail";then exit 1;fi
# An unrelated warning for the same app cannot be hidden by update success.
event warning 'Source approval changed' 'plex-media-server: review repository approval' source-change
mutate '.normalDeliveryIds=[]'
flush_notifications
grep -q 'NEEDS ATTENTION' "$f/mail"
grep -q 'review repository approval' "$f/mail"
# A late final verification joins an already eligible exact job, while other
# late receipts remain queued instead of generating an extra routine email.
mutate '.outbox=[] | .normalDeliveryIds=[]'
event normal 'Update installed; follow-up verification pending' 'plex-media-server: waiting for follow-up' installed:p
mutate '.normalDeliveryIds=[.outbox[].id]'
event normal 'Update verified' 'plex-media-server: verified after report was sealed' verified:p
event normal 'Unrelated late action' 'Wait for the next daily cutoff' unrelated-late
flush_notifications
jq -e '(.outbox|length)==1 and .outbox[0].eventKey=="unrelated-late"' "$STATE_FILE" >/dev/null
[[ $(grep -c -- '^- plex-media-server$' "$f/mail") == 1 ]]
printf 'One heading per app, exact source-ID acknowledgements, current outcomes, native version display, urgent isolation and resolved-warning presentation passed\n'
# An unchanged-image no-op is distinct from a third/unexpected installed image.
mutate '.items={} | .jobs={noop:{item:"docker:bazarr",kind:"docker",name:"bazarr",status:"ATTENTION",startedAt:1,reason:"expected=sha256:long; observed=sha256:old",lastVerification:{gate:"image_not_applied"},versionBefore:{version:"v1.6.2-ls374"},nativeDiagnostic:"Native UI: Error: registry request failed"}}'
render_update_report >"$f/noop-preview"
grep -q 'Update not applied; previous container and image remain in place' "$f/noop-preview"
grep -q 'Retained version: v1.6.2-ls374' "$f/noop-preview"
grep -q 'registry request failed' "$f/noop-preview"
! grep -q 'sha256:' "$f/noop-preview"
printf 'No-op update explains retained version/native failure without flooding email with digests\n'

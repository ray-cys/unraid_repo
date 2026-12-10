#!/bin/bash
# Isolated producer receipts, aging, retirement and correlation; no notifications.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd);f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
source "$repo/tools/operational_work.sh"
printf '{"status":"complete","exitCode":0,"lastCompleteEpoch":1500}' >"$f/host.json"
jq -e '.progress==1500 and .status=="COMPLETED" and .scope=="host_collection"' <<<"$(ow_normalize host_health_monitor "$f/host.json" 2000)" >/dev/null
printf '{"status":"WARNING","epoch":1400,"copy":"OK","verification":"rsync_transfer_verified","mediaRestore":{"status":"UNVERIFIED"}}' >"$f/backup.json"
jq -e '.copyAt==1400 and .pending==true and .sampleAt==0' <<<"$(ow_normalize backup_media_remote "$f/backup.json" 2000)" >/dev/null
printf '{"work":[{"name":"test","pending":true,"blockedSince":100,"lastCountedOpportunity":100,"missedEligibleOpportunities":0,"producerStatus":"DEFERRED","lastUsefulProgressAt":0}]}' >"$f/prior.json"
r=$(ow_pending_fields "$f/prior.json" test 500 0 200 true DEFERRED true);jq -e '.missedEligibleOpportunities==1' <<<"$r" >/dev/null
jq -n --argjson r "$r" '{work:[$r+{name:"test",producerStatus:"DEFERRED",lastUsefulProgressAt:0}]}' >"$f/prior.json"
jq -e '.missedEligibleOpportunities==1' <<<"$(ow_pending_fields "$f/prior.json" test 550 0 200 true DEFERRED true)" >/dev/null
jq -e '.missedEligibleOpportunities==2' <<<"$(ow_pending_fields "$f/prior.json" test 600 0 300 true DEFERRED true)" >/dev/null
jq -e '.missedEligibleOpportunities==1' <<<"$(ow_pending_fields "$f/prior.json" test 600 0 300 true DEFERRED false)" >/dev/null
jq -e '.missedEligibleOpportunities==0' <<<"$(ow_pending_fields "$f/prior.json" test 600 550 300 true DEFERRED true)" >/dev/null
# Allowlisted derived retirement; all main state and journals survive.
export OW_SCRIPT_DATA_ROOT="$f/data";STATUS_DIR="$f/status";STATE_DIR="$f/audit";AUDIT_CATALOG_FILE="$f/catalog.json";NOW=4000000
mkdir -p "$STATE_DIR/receipts" "$STATUS_DIR" "$OW_SCRIPT_DATA_ROOT/retired/state" "$f/bin"
printf '{"valid":true,"installed":[]}' >"$AUDIT_CATALOG_FILE";printf '{"scripts":{"retired":{}}}' >"$STATUS_DIR/deployments.json"
printf '{"observedAt":1,"scripts":{"retired":{"firstAbsentAt":1,"observations":2}}}' >"$STATE_DIR/receipts/disposable-retirement.json"
printf '{}' >"$OW_SCRIPT_DATA_ROOT/retired/state/dynamic-timing.json";printf '{}' >"$OW_SCRIPT_DATA_ROOT/retired/state/state.json";printf '{"status":"pending"}' >"$OW_SCRIPT_DATA_ROOT/retired/state/recovery.json"
printf '#!/bin/sh\nexit 1\n' >"$f/bin/docker";chmod +x "$f/bin/docker";export PATH="$f/bin:$PATH"
ow_retire_derived >/dev/null;[[ -f "$OW_SCRIPT_DATA_ROOT/retired/state/dynamic-timing.json" ]]
rm "$OW_SCRIPT_DATA_ROOT/retired/state/recovery.json";NOW=$((NOW+1));ow_retire_derived >/dev/null
[[ ! -f "$OW_SCRIPT_DATA_ROOT/retired/state/dynamic-timing.json" && -f "$OW_SCRIPT_DATA_ROOT/retired/state/state.json" ]]
# Only acknowledged, current, exact mount incidents may receive related events.
source "$repo/tools/infrastructure_incidents.sh"
export USR_INFRA_ROOT="$f/incidents";OPS_SCRIPT_ID=backup_vault_remote;mkdir "$USR_INFRA_ROOT"
now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id)
jq -n --arg boot "$boot" --argjson now "$now" '{schema:1,owner:"host_health_watchdog",observedAt:$now,boot:$boot,expiresAt:($now+600),roots:[{id:"mount:/mnt/vault",path:"/mnt/vault",notifiedAt:$now}],related:[]}' >"$USR_INFRA_ROOT/state.json"
usr_ops_incident_route warning 'Backup deferred' 'Required mount /mnt/vault unavailable' 2>/dev/null
jq -e '.related|length==1' "$USR_INFRA_ROOT/state.json" >/dev/null
if usr_ops_incident_route alert 'Filesystem fault' 'I/O error; required mount /mnt/vault unavailable';then exit 1;fi
if usr_ops_incident_route warning 'Another mount' 'Required mount /mnt/cache unavailable';then exit 1;fi
HH_PREPARED=1;HH_PENDING_BODY='';HH_PENDING_IMPORTANCE=normal
usr_ops_incident_context;[[ "$USR_SHARED_ATTACHED" == true && "$HH_PENDING_BODY" == *backup_vault_remote* ]]
usr_ops_incident_ack;jq -e 'all(.related[];.pending==false)' "$USR_INFRA_ROOT/state.json" >/dev/null
printf 'Receipt scopes, useful progress, eligible-opportunity aging, guarded retirement and exact incident correlation passed\n'

# Publish/ack owners release their file locks; repeated checks never self-lock.
HH_OBSERVATIONS='[{"id":"mount:/mnt/vault","severity":"critical"}]'
HH_STATE='{"conditions":{"mount:/mnt/vault":{"active":true,"pending":"","notifiedAt":1}}}'
usr_ops_incident_publish
usr_ops_incident_publish
flock -n "$USR_INFRA_ROOT/state.lock" -c true
printf 'Shared incident publication releases ownership locks and requires acknowledged native conditions\n'

if usr_ops_incident_route warning 'Mixed issues' $'Required mount /mnt/vault unavailable\nApplication import failed';then echo 'Mixed report suppressed';exit 1;fi
if usr_ops_incident_route warning 'Remote issue' 'ISS required mount /mnt/vault unavailable';then exit 1;fi
printf 'Mixed and remote reports retain their independent notifications\n'

#!/bin/bash
# Isolated malformed-state, full-disk, stale-proof and retained-state simulations.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd);f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
source "$repo/tools/automation_evidence.sh"
source "$repo/tools/operational_work.sh"
printf '{"schema":1,"epoch":100,"actions":{}}' >"$f/current.json"
cp "$f/current.json" "$f/original"
printf '{"schema":' >"$f/invalid"
if ae_checkpoint_guard "$f/invalid" "$f/current.json" 2>/dev/null;then exit 1;fi
cmp "$f/current.json" "$f/original"
printf '{"version":1,"episodes":[]}' >"$f/invalid"
if ae_checkpoint_guard "$f/invalid" "$f/sonarr-state.json" 2>/dev/null;then exit 1;fi
printf '{"schema":1,"epoch":-1}' >"$f/invalid"
if ae_document_valid "$f/invalid";then exit 1;fi
# Simulated full destination records the shortfall; never removes a protected file.
df(){ printf 'Filesystem 1B-blocks Used Available Use%% Mounted\nfixture 1000 999 1 99%% /fixture\n'; }
ae_space_receipt "$f" 100 10 "$f/space.json" fixture
jq -e '.status=="SHORTFALL" and .shortfallBytes==109' "$f/space.json" >/dev/null
cmp "$f/current.json" "$f/original"
printf '{"status":"WARNING","lastRealScanAt":1500,"lastDecodeProgressAt":0}' >"$f/integrity"
jq -e '.progress==0 and .attemptAt==1500' <<<"$(ow_normalize media_integrity_audit "$f/integrity" 2000)" >/dev/null
printf '{"status":"DEFERRED","summary":"budget exhausted; time limit"}' >"$f/work"
jq -e '.eligibleOpportunityVerified==false' <<<"$(ow_normalize media_cleanup "$f/work" 2000)" >/dev/null
printf '{"status":"DEFERRED","deferral":{"schema":1,"code":"WRITE_BUDGET","eligible":true}}' >"$f/work"
jq -e '.eligibleOpportunityVerified==true and .deferralCode=="WRITE_BUDGET"' <<<"$(ow_normalize media_cleanup "$f/work" 2000)" >/dev/null
# Saved pruning inspection never deletes files, and excludes native media access.
source "$repo/tools/media_state_inspection.sh"
MC_ROOT="$f/cleanup";mkdir -p "$MC_ROOT/state/arr"
now=$(date +%s);jq -nc --argjson old "$((now-15*86400))" '{episodes:{"1":{seriesId:1,absentFromArrEpoch:$old},"2":{seriesId:2,absentFromArrEpoch:$old},"3":{seriesId:3}},sidecarManifests:{"2":{}}}' >"$MC_ROOT/state/arr/sonarr-state.json"
mc_state_retention_inspect sonarr >"$f/inspection"
jq -e '.counts.age_and_manifest_checks_passed==1 and .counts.protected_sidecar_manifest==1 and .counts.present_or_absence_unproven==1 and .retentionDays==14' "$f/inspection" >/dev/null
[[ -f "$MC_ROOT/state/arr/sonarr-state.json" ]]
printf 'Malformed state retained, full disk protected, genuine decode proof, structured eligibility and read-only pruning explanations passed\n'

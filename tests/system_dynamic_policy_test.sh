#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd);source "$repo/tools/system_dynamic_runtime.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
OPS_SCRIPT_ID=backup_cache_appdata;SD_TIMING_ROOT="$f/timing";STATUS_DIR="$f/status";STATE_EXPORT_LOCK="$f/export.lock"
mkdir -p "$STATUS_DIR/execution"
now=$(date +%s)
jq -n --argjson n "$now" '{schema:1,name:"backup_cache_appdata",executionStatus:"COMPLETED",lastExitCode:0,finishedAt:($n-60),durationSeconds:5397,previousRun:{status:"COMPLETED",exitCode:0,finishedAt:($n-86400),durationSeconds:5093}}' >"$STATUS_DIR/execution/backup_cache_appdata.json"
v=$(sd_allowance total 4620 4620 14400);((v>=7047&&v<=14400))
v=$(sd_allowance unknown 90 15 90);[[ "$v" == 90 ]]
fixture_now=$now
date(){ if [[ "$*" == +%s ]];then printf '%s\n' "$fixture_now";else command date "$@";fi; }
for seconds in 20 30 40;do fixture_now=$((fixture_now+1));sd_record_timing startup/service "$seconds" 0;done
v=$(sd_allowance startup/service 90 15 90);[[ "$v" == 82 ]]
sd_record_timing failed 500 1
file=$(sd_timing_path);jq -e '.schema==1 and (.samples["startup/service"]|length)==3 and .samples.failed==null' "$file" >/dev/null
fixture_now=$((fixture_now+1));sd_record_timing job/media 5 0 backup_cache_appdata 2000
jq -e '.samples["job/media"][0].logicalBytesPerSecond==400' "$file" >/dev/null
printf '{"schema":1,"verified":true,"events":[{"cron":"5 1,3,5,7,9,11,13,15,17,19,21,23 * * *","timezone":"Asia/Singapore"}]}' >"$f/native.json"
gap=$(sd_native_gap "$f/native.json");jq -e '.verified==true and .maxGapSeconds==7200' <<<"$gap" >/dev/null
printf '{"verified":true,"events":[{"cron":"$(touch /tmp/forbidden)","timezone":"Asia/Singapore"}]}' >"$f/native.json"
if sd_native_gap "$f/native.json" >/dev/null;then echo 'Unsafe cron accepted';exit 1;fi
SRC_DIR="$f/appdata";STAGING_DIR="$f/system/backup_staging/appdata";STAGING_MOUNT_ROOT="$f";RUN_STAMP=fixture;APPDATA_SOURCE_EXPLICIT=x;APPDATA_STAGING_EXPLICIT=x;APPDATA_NATIVE_DOCKER_CONFIG="$f/no-config"
sd_appdata_locations;[[ "$SRC_DIR" == "$f/appdata" && "$STAGING_MOUNT_ROOT" == "$f" ]]
# Rename-safe roles, complete-inventory ambiguity and protected path scope.
docker(){
 case "$1" in
  ps) printf 'one\n';;
  inspect) if [[ ${ambiguous:-false} == true ]];then printf '[{"Name":"/dns-one","Config":{"Image":"pihole/pihole"}},{"Name":"/dns-two","Config":{"Image":"pihole/pihole"}}]';else printf '[{"Name":"/renamed-dns","Config":{"Image":"pihole/pihole:latest"}}]';fi;;
  *) return 99;;
 esac
}
# timeout invokes executable tools, so use a bounded fixture adapter for shell mocks.
timeout(){ shift;"$@"; }
[[ $(sd_profile renamed-dns) == pihole ]]
[[ $(sd_resolve_role pihole) == renamed-dns ]]
ambiguous=true;if sd_resolve_role pihole >/dev/null;then echo 'Ambiguous owner accepted';exit 1;fi
unset -f timeout docker
printf 'DOCKER_APP_CONFIG_PATH="/mnt/user/unapproved"\n' >"$f/docker.cfg"
APPDATA_NATIVE_DOCKER_CONFIG="$f/docker.cfg";APPDATA_SOURCE_EXPLICIT=''
if sd_appdata_locations;then echo 'Broader native source accepted';exit 1;fi
# Measured ceilings hold even for large successful observations.
fixture_now=$((fixture_now+1));sd_record_timing bounded 7200 0
[[ $(sd_allowance bounded 90 15 120) == 120 ]]
printf 'Measured maintenance bootstrap, timing bounds, failed-run exclusion, throughput evidence, native gaps and explicit source policy passed\n'

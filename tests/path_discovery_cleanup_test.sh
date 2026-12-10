#!/usr/bin/env bash
# Real consolidated functions, temporary paths only; no native APIs or mutations.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d /tmp/path-cleanup-test.XXXXXX);f=$(realpath "$f");trap 'rm -rf "$f"' EXIT
{
 awk '/^# MODULE: ARR/{exit}{print}' "$repo/user_script/media_cleanup.sh"
 awk '/^mc_arr\(\) \($/{body=1;next} body && /^main "\$@"$/{exit} body{print}' "$repo/user_script/media_cleanup.sh"
} >"$f/arr.sh"
source "$f/arr.sh"
mkdir -p "$f/data/tv/Title" "$f/data/anime/Title" "$f/data/movies/Title" "$f/data/bin"
MC_SONARR_PATHS=$(jq -n --arg f "$f" '{schema:1,commonHostRoot:($f+"/data"),roots:[{native:"/data/tv",host:($f+"/data/tv")},{native:"/data/anime",host:($f+"/data/anime")}] }')
MC_RADARR_PATHS=$(jq -n --arg f "$f" '{schema:1,commonHostRoot:($f+"/data/movies"),roots:[{native:"/films",host:($f+"/data/movies")}] }')
APP_CONTEXT=SONARR
[[ $(map_arr_media_path /data/anime/Title ignored ignored) == "$f/data/anime/Title" ]]
[[ $(media_path_under_root "$f/data/anime/Title" "$f/data") == "$f/data/anime/Title" ]]
if media_path_under_root "$f/data/movies/Title" "$f/data";then exit 1;fi
if map_arr_media_path /data/movies/Title ignored ignored;then exit 1;fi
APP_CONTEXT=RADARR
[[ $(map_arr_media_path /films/Title ignored ignored) == "$f/data/movies/Title" ]]
mc_native_roots_safe "$f/data/bin"
if mc_native_roots_safe "$f/data/tv/quarantine";then exit 1;fi
# Discovery failure has an explicit deferred receipt and never starts a module.
MC_TMP="$f/run";MC_ROOT="$f/state";mkdir -p "$MC_TMP" "$MC_ROOT/state"
printf '[]' >"$MC_TMP/outcomes.json"
MC_GUARDS_ACTIVE=true;MC_DEADLINE=$(( $(date +%s)+100 ));MC_RESULT=RUNNING;MC_OUTCOMES='';MC_CHILD_PID=''
STATE_EXPORT_LOCK="$f/export.lock";MC_NOTIFY_LOCK="$f/notify.lock";MC_LOG_LOCK="$f/log.lock";MC_LOCK="$f/run.lock"
mc_state_ready(){ return 0; }
mc_record_status(){ :; };mc_log(){ :; };mc_self_failure(){ return 1; }
mc_discover_paths(){ return 1; }
mc_arr(){ touch "$f/unexpected-action"; }
mc_run_module arr all
[[ ! -e "$f/unexpected-action" ]]
jq -e '.status=="DEFERRED" and .metrics.notStarted==true' "$MC_TMP/arr.result.json" >/dev/null
printf 'Actual multi-root sidecar scopes, independent native namespaces, quarantine exclusion and truthful pre-action deferral passed\n'

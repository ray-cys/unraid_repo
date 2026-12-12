#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;mkdir -p "$f/complete/Release" "$f/complete/Release.1"
printf 'different old source' >"$f/complete/Release/file.mkv"
pd_query(){ jq -nc --arg root "$f/complete" --arg native "$3" '{hostPath:($root+($native|ltrimstr("/data/complete")))}'; }
item='{"name":"Release","storage":"/data/complete/Release.1/episode.mkv"}'
[[ $(resolve_sab_path "$item" "$f/complete") == "$f/complete/Release.1" ]]
rmdir "$f/complete/Release.1"
[[ $(resolve_sab_path "$item" "$f/complete") == "$f/complete/Release.1/episode.mkv" ]]
# An unrelated existing basename is never substituted for an absent exact source.
[[ ! -e $(resolve_sab_path "$item" "$f/complete") ]]
if resolve_sab_path '{"storage":"/data/complete/../library/file.mkv"}' "$f/complete";then exit 1;fi
printf 'media' >"$f/complete/Release/a.mkv";a=$(analyze_sab_path "$f/complete/Release")
b=$(analyze_sab_path "$f/complete/Release")
[[ $(jq -r .inventoryFingerprint <<<"$a") == $(jq -r .inventoryFingerprint <<<"$b") ]]
touch -d '2000-01-01' "$f/complete/Release/a.mkv";b=$(analyze_sab_path "$f/complete/Release")
[[ $(jq -r .inventoryFingerprint <<<"$a") != $(jq -r .inventoryFingerprint <<<"$b") ]]
printf 'Exact Docker path mapping, duplicate suffixes, absent-source handling, traversal veto and metadata inventory fingerprints passed\n'

#!/bin/bash
# Actual Arr module, synthetic paths and API replies only. No live libraries.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d /tmp/native-cleanup-integration.XXXXXX);f=$(realpath "$f");trap 'rm -rf -- "$f"' EXIT
awk '/^# MODULE: ARR/{common=1;next} /^mc_arr\(\) \(/{body=1;next} body&&/^main "\$@"$/{exit} !common||body{print}' "$repo/user_script/media_cleanup.sh" >"$f/module.sh"
source "$f/module.sh"
QUARANTINE_OWNER=$(id -un)
SIDECAR_BIN_ROOT="$f/media/bin";MOVIES_ROOT="$f/media/movies";SERIES_ROOT="$f/media/series";RUNTIME_DIR="$f/runtime";VERIFY_RUNTIME_DIR="$RUNTIME_DIR";STATE_DIR="$f/state"
mkdir -p "$SIDECAR_BIN_ROOT" "$MOVIES_ROOT" "$SERIES_ROOT/Fixture" "$RUNTIME_DIR" "$STATE_DIR"
MC_SONARR_PATHS=$(jq -nc --arg root "$SERIES_ROOT" '{schema:1,roots:[{host:$root,native:$root}]}');MC_RADARR_PATHS=$(jq -nc --arg root "$MOVIES_ROOT" '{schema:1,roots:[{host:$root,native:$root}]}')
SIDECAR_STAGE_ROOT="$f/media/.sidecar_handoff/sonarr"
APP_CONTEXT=SONARR;DRY_RUN=false;RUN_AT=$(date -Iseconds);NATIVE_BIN_DAYS=2
eval "$(declare -f normalize_quarantine_permissions | sed '1s/normalize_quarantine_permissions/real_fixture_normalize/')"
native_bin_ready(){ return 0; };normalize_quarantine_permissions(){ return 0; };ops_flush_file(){ return 0; };unraid_mover_running(){ [[ -e "$f/mover" ]]; };log(){ :; }
journal_intent(){ printf '%064d\n' 1; };journal_finish(){ printf '%s\n' "$*" >>"$f/finished"; }
printf '<tvshow><title>Fixture</title></tvshow>\n' >"$SERIES_ROOT/Fixture/tvshow.nfo"
printf media >"$SERIES_ROOT/Fixture/episode.mkv"
touch -m -d @1000 "$SERIES_ROOT/Fixture/tvshow.nfo"
files=$(capture_kodi_sidecars sonarr "$SERIES_ROOT/Fixture" "$SERIES_ROOT" '["episode.mkv"]')
manifest=$(jq -nc --arg path "$SERIES_ROOT/Fixture" --arg root "$SERIES_ROOT" --argjson files "$files" '{mediaPath:$path,mediaRoot:$root,bucket:"series",files:$files}')
jq -e '.files|length==1' <<<"$manifest" >/dev/null
quarantine_recorded_sidecars_core sonarr series "$SERIES_ROOT" "$SERIES_ROOT/Fixture" "$manifest"
[[ -f "$SERIES_ROOT/Fixture/episode.mkv" && -f "$SERIES_ROOT/Fixture/tvshow.nfo" ]]
rm "$SERIES_ROOT/Fixture/episode.mkv";touch "$f/mover"
if quarantine_recorded_sidecars_core sonarr series "$SERIES_ROOT" "$SERIES_ROOT/Fixture" "$manifest";then echo 'Mover handoff admitted';exit 1;else [[ $? == 4 ]];fi
[[ -f "$SERIES_ROOT/Fixture/tvshow.nfo" ]];rm "$f/mover"
touch -m -d @1000 "$SERIES_ROOT/Fixture/tvshow.nfo";before=$(date +%s)
mkdir -p "$SIDECAR_BIN_ROOT/Fixture";printf native-existing >"$SIDECAR_BIN_ROOT/Fixture/tvshow.nfo";touch -m -d @1000 "$SIDECAR_BIN_ROOT/Fixture/tvshow.nfo";chmod 600 "$SIDECAR_BIN_ROOT/Fixture/tvshow.nfo"
quarantine_recorded_sidecars_core sonarr series "$SERIES_ROOT" "$SERIES_ROOT/Fixture" "$manifest"
dest="$SIDECAR_BIN_ROOT/Fixture/tvshow_2.nfo"
[[ -f "$dest" && $(stat -c %Y "$dest") -ge "$before" && ! -d "$SERIES_ROOT/Fixture" && "$CLEANUP_COMPLETE" == true && "$CLEANUP_QUARANTINED" == 1 ]]
QUARANTINE_OWNER=$(id -un);QUARANTINE_FILE_MODE=0644;QUARANTINE_DIRECTORY_MODE=0755
real_fixture_normalize "$dest"
[[ $(cat "$SIDECAR_BIN_ROOT/Fixture/tvshow.nfo") == native-existing && $(stat -c %Y "$SIDECAR_BIN_ROOT/Fixture/tvshow.nfo") == 1000 && $(stat -c %a "$SIDECAR_BIN_ROOT/Fixture/tvshow.nfo") == 600 ]]
[[ $(stat -c %a "$dest") == 644 && $(stat -c %a "$SIDECAR_BIN_ROOT/Fixture") == 755 ]]
grep -q 'native Arr bin'  "$f/finished"
printf 'Actual sidecar workflow preserves video/Mover guards, uses native staging with fresh mtime, and removes only empty original directories\n'

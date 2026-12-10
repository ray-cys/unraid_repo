#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd);source "$repo/tools/media_plex_inventory.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT;TMP_DIR=$f;PLEX_EXCLUDED_CONTAINERS=()
cat >"$f/inventory" <<'JSON'
[{"Id":"a","Name":"/plex-one","Config":{"Image":"plexinc/pms-docker:latest","Labels":{}},"Mounts":[{"Type":"bind","Destination":"/config"}]},{"Id":"b","Name":"/renamed-plex","Config":{"Image":"lscr.io/linuxserver/plex:latest","Labels":{}},"Mounts":[{"Type":"bind","Destination":"/config"}]},{"Id":"c","Name":"/other","Config":{"Image":"lscr.io/linuxserver/bazarr:latest","Labels":{}},"Mounts":[]}]
JSON
docker(){ case "$1" in ps) printf 'a\nb\nc\n';;inspect) cat "$f/inventory";;*) return 1;;esac; }
timeout(){ shift;"$@"; }
media_plex_inventory;[[ "${MEDIA_PLEX_NAMES[*]}" == 'plex-one renamed-plex' ]]
PLEX_EXCLUDED_CONTAINERS=(plex-one);media_plex_inventory;[[ "${MEDIA_PLEX_NAMES[*]}" == renamed-plex ]]
jq '.[1].Config.Image="other"' "$f/inventory" >"$f/next";mv "$f/next" "$f/inventory"
media_plex_inventory;[[ ${#MEDIA_PLEX_NAMES[@]} == 0 ]]
# An incomplete inspection never proves that a configured app was removed.
printf '[]' >"$f/inventory";if media_plex_inventory;then echo 'Incomplete inventory accepted';exit 1;fi
printf 'Plex discovery, rename/removal, explicit exclusion and incomplete-inventory safeguards passed\n'

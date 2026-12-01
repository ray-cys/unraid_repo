#!/usr/bin/env bash
# Source discovery and truthful notification only; no Docker/backup mutations.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/backup_cache_appdata.sh"
f=$(mktemp -d /tmp/appdata-source-test.XXXXXX);trap 'rm -rf "$f"' EXIT
SRC_DIR="$f/appdata";mkdir -p "$SRC_DIR/plex-media-server" "$SRC_DIR/other-app"
SKIP_APPDATA_DIRS=();EXTRA_ARCHIVE_SOURCES=("plex-hubble-database-backups|plex-media-server|$f/renamed-away")
LOG_FILE="$f/backup.log";log(){ :; }
notify_unraid(){ printf '%s\n' "$@" >"$f/mail"; }
if collect_appdata_directories;then echo 'Unavailable extra source accepted' >&2;exit 1;fi
[[ "$APPDATA_TOTAL" -eq 2 && "$APPDATA_SOURCE_ERROR" == *'Additional archive source is unavailable or unreadable:'* && "$APPDATA_SOURCE_ERROR" == *'/renamed-away'* ]]
notify_source_validation_failure
grep -q 'Sources discovered before failure: 2' "$f/mail"
grep -q 'renamed-away' "$f/mail"
! grep -q 'No eligible appdata directories were found' "$f/mail"
mkdir "$f/renamed-away"
collect_appdata_directories
[[ "$APPDATA_TOTAL" -eq 3 && -z "$APPDATA_SOURCE_ERROR" && "${ARCHIVE_NAME_BY_PATH[$f/renamed-away]}" == plex-hubble-database-backups ]]
EXTRA_ARCHIVE_SOURCES=();rm -rf "$SRC_DIR/plex-media-server" "$SRC_DIR/other-app"
if collect_appdata_directories;then echo 'Empty appdata root accepted' >&2;exit 1;fi
[[ "$APPDATA_SOURCE_ERROR" == 'No top-level directories found under '* ]]
printf 'Extra-source failure is distinguished from empty appdata; exact error, counts and successful rediscovery passed\n'

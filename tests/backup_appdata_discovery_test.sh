#!/usr/bin/env bash
# Actual XML parsing + mount resolution, with fixture Docker inventory only.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/backup_cache_appdata.sh"
f=$(mktemp -d /tmp/appdata-discovery-test.XXXXXX);trap 'rm -rf "$f"' EXIT
SRC_DIR="$f/appdata";DEST_DIR="$f/destination";STAGING_DIR="$f/staging";LOG_DIR="$f/log";TEMP_DIR="$f/temp"
mkdir -p "$SRC_DIR/server/Library/Application Support/Plex Media Server" "$f/external/old" "$LOG_DIR" "$TEMP_DIR" "$DEST_DIR" "$STAGING_DIR"
prefs="$SRC_DIR/server/Library/Application Support/Plex Media Server/Preferences.xml"
printf '<Preferences ButlerDatabaseBackupPath="/backup"/>' >"$prefs"
printf '[]' >"$f/overrides";printf '[]' >"$f/aliases";printf '[]' >"$f/skips"
inventory(){ jq -n --arg root "$SRC_DIR/server" --arg external "$f/external/$1" '[{Name:"/plex-instance",Image:"plexinc/pms-docker:latest",Mounts:[{Type:"bind",Source:$root,Destination:"/config"},{Type:"bind",Source:$external,Destination:"/backup"}]},{Name:"/imagemaid",Image:"kometateam/imagemaid:develop",Mounts:[{Type:"bind",Source:($root+"/Library/Application Support/Plex Media Server"),Destination:"/plex"}]}]' >"$f/inventory"; }
resolve(){ resolve_plex_backup_sources "$SRC_DIR" "$f/inventory" "$f/previous" "$f/overrides" "$f/aliases" "$f/skips" "$DEST_DIR" "$STAGING_DIR"; }
reject(){ if resolve >"$f/result";then echo "Unsafe case accepted: $1" >&2;exit 1;fi;jq -e --arg reason "$1" '.error|contains($reason)' "$f/result" >/dev/null; }
inventory old
resolve >"$f/result";mv "$f/result" "$f/previous"
jq -e --arg p "$f/external/old" '.sources|length==1 and .[0].hostPath==$p and .[0].archiveName=="server-database-backups" and .[0].container=="plex-instance"' "$f/previous" >/dev/null
# A renamed host directory changes the source, not the archive identity.
mv "$f/external/old" "$f/external/new";inventory new
resolve >"$f/result"
jq -e --arg p "$f/external/new" '.sources[0]|.hostPath==$p and .archiveName=="server-database-backups"' "$f/result" >/dev/null
# All installed containers, even stopped, are inspected once. No Docker action.
docker(){ case "$1" in ps) [[ "$2" == -aq ]];printf 'fixture1\nfixture2\n';;inspect) cat "$f/inventory";;*) return 99;;esac; }
log(){ :; }
APPDATA_PATH_ALIASES=();SKIP_APPDATA_DIRS=();EXTRA_ARCHIVE_SOURCES=();PLEX_BACKUP_SOURCE_OVERRIDES=()
usr_ops_storage_prepare "$LOG_DIR"
discover_plex_backup_sources
collect_appdata_directories
[[ "$APPDATA_TOTAL" == 2 && "${EXTRA_ARCHIVE_OWNER[server-database-backups]}" == server ]]
[[ -s "$LOG_DIR/state/source-discovery.json" ]]
# Most-specific mount wins; unbound/named-volume paths cannot fall back to a parent.
jq '.[]|select(.Name=="/plex-instance")|.Mounts += [{Type:"volume",Source:"ignored",Destination:"/backup"}]' "$f/inventory" | jq -s '.' >"$f/invalid";cp "$f/inventory" "$f/good";mv "$f/invalid" "$f/inventory"
reject 'Ambiguous overlapping Docker mount'
cp "$f/good" "$f/inventory"
jq '.[0].Mounts[1].Type="volume"' "$f/good" >"$f/inventory";reject 'no verifiable host bind mount'
cp "$f/good" "$f/inventory"
printf '<Preferences ButlerDatabaseBackupPath="/unmapped"/>' >"$prefs";reject 'no verifiable host bind mount'
printf '<Preferences ButlerDatabaseBackupPath="/backup/../data"/>' >"$prefs";reject 'Parent traversal'
printf '<!DOCTYPE Preferences [<!ENTITY private SYSTEM "file:///etc/passwd">]><Preferences/>' >"$prefs";reject 'Unsafe Plex preferences XML'
printf '<Preferences broken>' >"$prefs";reject 'Invalid Plex preferences XML'
printf '<Preferences ButlerDatabaseBackupPath="/backup"/>' >"$prefs"
rm -rf "$f/external/new";reject 'unavailable or unreadable';mkdir "$f/external/new"
jq --arg p "$DEST_DIR" '.[0].Mounts[1].Source=$p' "$f/good" >"$f/inventory";reject 'overlaps backup destination'
# Explicit override is validated and identified in the receipt.
cp "$f/good" "$f/inventory";printf '<Preferences ButlerDatabaseBackupPath="/unmapped"/>' >"$prefs"
jq -n --arg p "server|$f/external/new" '[$p]' >"$f/overrides"
resolve >"$f/result";jq -e '.sources[0].method=="explicit_override"' "$f/result" >/dev/null
printf '[]' >"$f/overrides"
# Native default backups remain within the appdata archive, no second copy.
printf '<Preferences/>' >"$prefs";mkdir -p "$(dirname "$prefs")/Plug-in Support/Databases"
resolve >"$f/result";jq -e '.sources[0].includedInAppdata==true and .sources[0].method=="plex_default_and_docker_mount"' "$f/result" >/dev/null
# Prior discovery cannot silently drop an installed source with missing settings.
rm "$prefs";reject 'preferences unavailable'
rm -rf "$SRC_DIR/server";reject 'container remains installed'
printf '[]' >"$f/inventory";resolve >"$f/result";jq -e '.sources==[]' "$f/result" >/dev/null
printf '{invalid' >"$f/previous";reject 'could not be parsed'
printf 'Plex XML/mount discovery, rename stability, stopped-owner inventory, shared consumer exclusion, internal default, overrides, retirement and failure safeguards passed\n'

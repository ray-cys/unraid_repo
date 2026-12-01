#!/usr/bin/env bash
# Native parsers and mounted-path translation; Docker is a read-only fixture.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/tools/path_discovery.sh"
f=$(mktemp -d /tmp/path-discovery-test.XXXXXX);trap 'rm -rf "$f"' EXIT
mkdir -p "$f/bin" "$f/config/config" "$f/state" "$f/data" "$f/backups" "$f/appdata"
export PD_FIXTURE="$f"
cat >"$f/bin/docker" <<'MOCK'
#!/bin/bash
set -euo pipefail
case "$1" in
 ps) [[ "${PD_FIXTURE_PS_FAIL:-0}" != 1 ]] || exit 1;jq -r '.[].Name' "$PD_FIXTURE/inventory";;
 inspect) shift;jq --args 'map(select(.Name as $n|$ARGS.positional|index($n)))' -- "$@" <"$PD_FIXTURE/inventory";;
 exec) [[ "$3" == readlink && "$4" == -f ]];printf '/config/webui/VueTorrent\n';;
 *) exit 99;;
esac
MOCK
chmod +x "$f/bin/docker";export PATH="$f/bin:$PATH"
jq -n --arg f "$f" '[{Name:"sab",Mounts:[{Type:"bind",Source:($f+"/config"),Destination:"/config"},{Type:"bind",Source:($f+"/data"),Destination:"/data"},{Type:"bind",Source:($f+"/backups"),Destination:"/backup"}]},{Name:"qbit",Mounts:[{Type:"bind",Source:($f+"/config"),Destination:"/config"},{Type:"bind",Source:($f+"/data"),Destination:"/data"}]},{Name:"sonarr",Mounts:[{Type:"bind",Source:($f+"/data"),Destination:"/data"},{Type:"bind",Source:($f+"/ramlogs/sonarr/log"),Destination:"/config/logs"}]},{Name:"radarr",Mounts:[{Type:"bind",Source:($f+"/data"),Destination:"/media"}]},{Name:"metafusion",Mounts:[{Type:"bind",Source:($f+"/appdata"),Destination:"/config"}]}]' >"$f/inventory"
cat >"$f/config/sabnzbd.ini" <<'INI'
[misc]
download_dir = /data/incomplete
complete_dir = /data/complete
backup_dir = /backup
nzb_backup_dir = /backup/nzb
[categories]
[[tv]]
dir = series
[[movie]]
dir = movies
INI
paths=$(pd_query sab sab)
jq -e --arg f "$f" '.paths.backup_dir.host==($f+"/backups") and .categories.tv.host==($f+"/data/complete/series")' <<<"$paths" >/dev/null
# Renaming an external host path requires only a Docker mapping change.
jq --arg f "$f" '.[0].Mounts[2].Source=($f+"/renamed-backup")' "$f/inventory" >"$f/next";mv "$f/next" "$f/inventory"
pd_query sab sab | jq -e --arg f "$f" '.paths.backup_dir.host==($f+"/renamed-backup")' >/dev/null
cat >"$f/config/config/qBittorrent.conf" <<'INI'
[BitTorrent]
Session\DefaultSavePath=/data/complete/actor
Session\TempPath=/data/incomplete
[WebUI]
RootFolder=/app/webui/VueTorrent
INI
printf '{"actor":{"save_path":"/data/complete/actor"},"other":{"save_path":"/data/complete/other"}}' >"$f/config/config/categories.json"
pd_query qbittorrent qbit | jq -e --arg f "$f" '.paths.complete_root.host==($f+"/data/complete") and .paths.webui.host==($f+"/config/webui/VueTorrent") and .paths.data_root.native=="/data"' >/dev/null
pd_query reverse radarr "$f/data/complete/movies" | jq -e '.nativePath=="/media/complete/movies"' >/dev/null
arr=$(pd_query arr sonarr '[{"id":1,"path":"/data/series"},{"id":2,"path":"/data/anime"}]')
[[ $(pd_translate "$arr" /data/anime/Title) == "$f/data/anime/Title" ]]
if pd_translate "$arr" /data/movies/Title;then exit 1;fi
if pd_translate "$arr" /data/anime/../other;then exit 1;fi
pd_query ram "$f/ramlogs" | jq -e '.complete and (.bindings|length)==1 and .bindings[0].directory=="sonarr"' >/dev/null
# Consumers are removed automatically after a complete installed inventory.
jq 'map(select(.Name!="sonarr"))' "$f/inventory" >"$f/next";mv "$f/next" "$f/inventory"
pd_query ram "$f/ramlogs" | jq -e '.complete and .bindings==[]' >/dev/null
if PD_FIXTURE_PS_FAIL=1 pd_query ram "$f/ramlogs" >"$f/error";then exit 1;fi
jq -e '.error|contains("unavailable")' "$f/error" >/dev/null
if pd_query map radarr /unmapped >"$f/error";then exit 1;fi
jq -e '.error|contains("No verified host bind")' "$f/error" >/dev/null
# A declared bind is not proof its Unraid pool/share is mounted. No disk stat.
jq '(map(select(.Name=="radarr"))[0].Name) as $n | map(if .Name==$n then .Mounts[0].Source="/mnt/pd-missing-test-volume/library" else . end)'  "$f/inventory" >"$f/next";cp "$f/inventory" "$f/saved";mv "$f/next" "$f/inventory"
if pd_query map radarr /media/Title >"$f/error";then exit 1;fi
jq -e '.error|contains("source mount unavailable")' "$f/error" >/dev/null
mv "$f/saved" "$f/inventory"
# Most specific mount wins, including unsupported mount types.
jq '.[0].Mounts += [{Type:"volume",Source:"opaque",Destination:"/data/complete"}]' "$f/inventory" >"$f/next";mv "$f/next" "$f/inventory"
if pd_query sab sab >"$f/error";then exit 1;fi
jq -e '.error|contains("No verified host bind")' "$f/error" >/dev/null
pd_notice(){ :; }
pd_record "$f/state/paths.json" sab "$paths"
old=$(sha256sum "$f/state/paths.json")
pd_record "$f/state/paths.json" sab "$(jq '.observedAt+=60' <<<"$paths")"
[[ "$old" == "$(sha256sum "$f/state/paths.json")" ]]
# Producer registry permits only proven, contained artifacts, and persists two owners.
export PATH_DISCOVERY_REGISTRY="$f/state/producers.json"
generation="$f/backups/backup_20261201_000000";mkdir -p "$generation"
printf '# manifest fixture\n' >"$generation/backup_manifest.tsv"
(cd "$generation" && sha256sum backup_manifest.tsv > backup_manifest.tsv.sha256)
pd_publish_backup backup_cache_appdata "$f/backups" "$generation" appdata
[[ $(pd_backup_root backup_cache_appdata) == "$f/backups" ]]
printf 'zip fixture' >"$f/backups/boot.zip"
(cd "$f/backups" && sha256sum boot.zip > boot.zip.sha256)
pd_publish_backup backup_boot_disk "$f/backups" "$f/backups/boot.zip" boot
[[ $(jq '.producers|length' "$PATH_DISCOVERY_REGISTRY") == 2 ]]
[[ $(pd_backup_root backup_boot_disk) == "$f/backups" ]]
printf tampered >>"$generation/backup_manifest.tsv"
if pd_backup_root backup_cache_appdata;then exit 1;fi
if pd_publish_backup backup_cache_appdata "$f/backups" "$f/backups/../elsewhere" appdata;then exit 1;fi
printf 'Native path parsers, renamed mounts, stopped inventory, reverse/multi-root mapping, unsupported-volume guards, retirement, unchanged-write suppression and verified producer registry passed\n'

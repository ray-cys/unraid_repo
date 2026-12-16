#!/bin/bash
# Synthetic paths/API replies only. No containers, library or network operations.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d /tmp/native-sidecar-test.XXXXXX);f=$(realpath "$f");trap 'rm -rf -- "$f"' EXIT
source "$repo/tools/sidecar_native_bin.sh"
RUNTIME_DIR="$f/runtime";MOVIES_ROOT="$f/media/movies";SERIES_ROOT="$f/media/series"
SONARR_URL=http://sonarr;RADARR_URL=http://radarr;SONARR_API_KEY=fixture;RADARR_API_KEY=fixture
QUARANTINE_OWNER=$(id -un);QUARANTINE_DIRECTORY_MODE=0755;QUARANTINE_FILE_MODE=0644
HTTP_CONNECT_TIMEOUT=1;HTTP_MAX_TIME=1;APP_CONTEXT=SONARR
sroot="$f/media/bin/sonarr";rroot="$f/media/bin/radarr";sdays=2;rdays=4
mkdir -p "$sroot" "$rroot" "$MOVIES_ROOT" "$SERIES_ROOT" "$RUNTIME_DIR"
log(){ :; };ops_flush_file(){ :; };normalize_quarantine_permissions(){ chmod 644 "$1"; }
mc_arr_contract_root(){ printf '%s/api/v5' "$2"; }
mc_native_roots_safe(){ [[ "$1" != "$MOVIES_ROOT" && "$1" != "$MOVIES_ROOT"/* && "$1" != "$SERIES_ROOT" && "$1" != "$SERIES_ROOT"/* ]]; }
curl(){ local out='' url='' days;while (($#));do
 if [[ $1 == -o ]];then out=$2;shift;elif [[ $1 == http* ]];then url=$1;fi;shift;done
 printf '%s\n' "$url" >>"$f/config-reads"
 [[ "$url" == */api/v[35]/config/mediamanagement ]] || return 1
 if [[ "${fixture_http:-200}" != 200 ]];then printf '%s' "$fixture_http";return;fi
 if [[ "${v5_missing:-false}" == true && "$url" == */api/v5/* ]];then printf 404;return;fi
 days=$rdays;[[ "$url" != http://sonarr/* ]] || days=$sdays
 jq -n --argjson days "$days" '{recycleBin:"/data/bin",recycleBinCleanupDays:$days}' >"$out";printf 200
}
pd_query(){ local root=$rroot;[[ "$2" != sonarr ]] || root=$sroot;jq -nc --arg host "$root" '{roots:[{host:$host}]}'; }
v5_missing=true;native_bin_ready
[[ "$SIDECAR_BIN_ROOT" == "$sroot" && "$NATIVE_BIN_DAYS" == 2 && "$SIDECAR_STAGE_ROOT" == "$f/media/.sidecar_handoff/sonarr" ]]
APP_CONTEXT=RADARR;native_bin_ready
[[ "$SIDECAR_BIN_ROOT" == "$rroot" && "$NATIVE_BIN_DAYS" == 4 ]]
APP_CONTEXT=SONARR;native_bin_ready
NATIVE_BIN_CHECKED_AT=0;old=$rroot;rroot=$sroot
if native_bin_ready;then echo 'Shared native bin accepted';exit 1;fi
rroot="$sroot/nested"
if native_bin_ready;then echo 'Nested native bin accepted';exit 1;fi
rroot="$SERIES_ROOT/nested"
if native_bin_ready;then echo 'Library-overlapping bin accepted';exit 1;fi
rroot=$old;fixture_http=401;: >"$f/config-reads"
if native_bin_ready;then echo 'Authentication failure accepted';exit 1;fi
[[ $(wc -l <"$f/config-reads") == 1 ]]
fixture_http=200;sdays=0
if native_bin_ready;then echo 'Disabled native purge accepted';exit 1;fi
sdays=1.5
if native_bin_ready;then echo 'Fractional retention accepted';exit 1;fi
sdays=2;NATIVE_BIN_CHECKED_AT=0;native_bin_ready
# Future native settings are adopted without editing script configuration.
old=$sroot;sroot="$f/media/changed-bin";sdays=3;native_bin_ready
NATIVE_BIN_CHECKED_AT=0;native_bin_ready
[[ "$SIDECAR_BIN_ROOT" == "$sroot" && "$NATIVE_BIN_DAYS" == 3 ]]
sroot=$old;sdays=2;NATIVE_BIN_CHECKED_AT=0;native_bin_ready
id=$(printf '%064d' 1);source="$f/media/poster.jpg";dest="$SIDECAR_BIN_ROOT/Fixture/poster.jpg"
printf picture >"$source";touch -m -d @1000 "$source";hash=$(sha256sum "$source"|cut -d ' ' -f1);before=$(date +%s)
sidecar_native_handoff "$id" "$source" "$dest" "$hash"
[[ ! -e "$source" && $(sha256sum "$dest"|cut -d ' ' -f1) == "$hash" && $(stat -c %Y "$dest") -ge "$before" ]]
# An interrupted private stage can be verified/published without touching library paths.
id=$(printf '%064d' 2);stage=$(sidecar_stage_path "$id");printf subtitle >"$stage";hash=$(sha256sum "$stage"|cut -d ' ' -f1);dest="$SIDECAR_BIN_ROOT/Fixture/show.srt"
sidecar_publish_staged "$id" "$dest" "$hash";[[ ! -e "$stage" && -f "$dest" ]]
# Wrong content, symlinks and destination collisions preserve all existing copies.
id=$(printf '%064d' 3);stage=$(sidecar_stage_path "$id");printf changed >"$stage"
if sidecar_publish_staged "$id" "$SIDECAR_BIN_ROOT/no-overwrite" "$(printf '%064d' 0)";then exit 1;fi
[[ -f "$stage" && ! -e "$SIDECAR_BIN_ROOT/no-overwrite" ]]
if sidecar_publish_staged "$id" "$dest" "$hash";then exit 1;fi
[[ $(cat "$dest") == subtitle ]]
rm "$stage";ln -s "$dest" "$stage"
if sidecar_publish_staged "$id" "$SIDECAR_BIN_ROOT/no-overwrite" "$hash";then exit 1;fi
# A valid pending stage collision receives a new name and a durable retarget.
rm "$stage";printf subtitle >"$stage";hash=$(sha256sum "$stage"|cut -d ' ' -f1)
PENDING_ACTIONS_FILE="$f/pending.json"
jq -n --arg id "$id" --arg dest "$dest" '{actions:{($id):{kind:"sidecar",destination:$dest}}}' >"$PENDING_ACTIONS_FILE"
ops_publish_checkpoint(){ mv -T -- "$1" "$2"; }
touch -m -d @1000 "$dest"
sidecar_publish_staged "$id" "$dest" "$hash"
[[ "$SIDECAR_PUBLISHED_PATH" == "$SIDECAR_BIN_ROOT/Fixture/show_2.srt" && $(stat -c %Y "$dest") == 1000 && $(cat "$dest") == subtitle ]]
jq -e --arg id "$id" --arg path "$SIDECAR_PUBLISHED_PATH" '.actions[$id].destination==$path and (.actions[$id].previousDestinations|length)==1' "$PENDING_ACTIONS_FILE" >/dev/null
printf 'Native destination/retention proof, fresh mtime handoff, staged recovery, collision/hash/symlink guards passed\n'

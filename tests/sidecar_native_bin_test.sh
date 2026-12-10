#!/bin/bash
# Synthetic paths/API replies only. No containers, library or network operations.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d /tmp/native-sidecar-test.XXXXXX);f=$(realpath "$f");trap 'rm -rf -- "$f"' EXIT
source "$repo/tools/sidecar_native_bin.sh"
SIDECAR_BIN_ROOT="$f/media/bin";RUNTIME_DIR="$f/runtime";mkdir -p "$SIDECAR_BIN_ROOT" "$RUNTIME_DIR"
APP_CONTEXT=SONARR;ARR_URL=http://fixture;ARR_API_KEY=fixture;HTTP_CONNECT_TIMEOUT=1;HTTP_MAX_TIME=1
FIXTURE_NATIVE_HOST=$SIDECAR_BIN_ROOT;days=2
log(){ :; };ops_flush_file(){ :; };normalize_quarantine_permissions(){ chmod 644 "$1"; }
curl(){ local out='';while (($#));do if [[ $1 == -o ]];then out=$2;shift;fi;shift;done;jq -n --argjson days "$days" '{recycleBin:"/data/bin",recycleBinCleanupDays:$days}' >"$out"; }
pd_query(){ jq -nc --arg host "$FIXTURE_NATIVE_HOST" '{roots:[{host:$host}]}'; }
native_bin_ready
NATIVE_BIN_CHECKED_AT=0;FIXTURE_NATIVE_HOST="$f/wrong"
if native_bin_ready;then echo 'Wrong native bin accepted';exit 1;fi
FIXTURE_NATIVE_HOST=$SIDECAR_BIN_ROOT;days=0
if native_bin_ready;then echo 'Disabled native purge accepted';exit 1;fi
days=2;NATIVE_BIN_CHECKED_AT=0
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

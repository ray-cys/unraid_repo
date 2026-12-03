#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/media_torrent_management.sh"
tmp=$(mktemp -d);trap 'rm -rf "$tmp"' EXIT
TORRENT_STATUS_DIR=$tmp;MOVEMENT_READY=true;OPS_RUN_ID=test
RUN_TRANSFERRED_FILES=2;RUN_TRANSFERRED_BYTES=100;RUN_REPLACED_DEST_BYTES=150
RUN_METRICS_INCOMPLETE=false
torrent_movement_publish RUNNING
torrent_movement_publish OK
jq -e '.runs|length==1' "$tmp/media_torrent_management.json" >/dev/null
jq -e '.runs[0].status=="OK" and .runs[0].logicalDestinationChangeBytes== -50 and .runs[0].files==2' "$tmp/media_torrent_management.json" >/dev/null
OPS_RUN_ID=second;RUN_METRICS_INCOMPLETE=true
torrent_movement_publish FAILED
jq -e '(.runs|length)==2 and .runs[1].partialTransferUncounted==true' "$tmp/media_torrent_management.json" >/dev/null
mv "$tmp/media_torrent_management.json" "$tmp/valid"
printf broken >"$tmp/media_torrent_management.json"
if torrent_movement_publish OK;then exit 1;fi
[[ $(cat "$tmp/media_torrent_management.json") == broken ]]
printf 'Movement receipts: idempotence, replacements, partial failures and invalid evidence protection passed\n'

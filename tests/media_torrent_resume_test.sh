#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd);source "$repo/user_script/media_torrent_management.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
QBIT_RUNTIME="$f/runtime";TRANSFER_STATE_DIR="$f/state";COMPLETE_DIR="$f/complete";DEST_DIR="$f/library";PORN_CATEGORY=phase;PORN_DEST="$DEST_DIR/phase";PRIVATE_CATEGORIES=();PRIVATE_DEST_ROOT="$DEST_DIR/private"
QBIT_CONTAINER_ROOT=/data;QBIT_HOST_ROOT=$f;OWN_USER=$(id -un);OWN_GROUP=$(id -gn);TRANSFER_RESERVE_BYTES=1024
mkdir -p "$QBIT_RUNTIME" "$TRANSFER_STATE_DIR" "$PORN_DEST" "$COMPLETE_DIR/phase/item"
build_rename_rules
qbit_request(){ printf '[]' >"$2"; };mover_clear(){ return 0; }
torrent_space_roots(){ printf '%s\n' "$f"; }
source="$COMPLETE_DIR/phase/item";target="$PORN_DEST/item";mkdir -p "$target"
printf a >"$source/a.mkv";printf b >"$source/b.mkv"
transfer_checkpoint moving "$source" "$target"
jq -e '.files|length==2' "$TRANSFER_STATE_DIR/state.json" >/dev/null
mv "$source/a.mkv" "$target/a.mkv"
TORRENT_PENDING_RESUME=true;torrent_resume_pending
[[ ! -e "$source/b.mkv" && $(cat "$target/b.mkv") == b && "$RUN_METRICS_INCOMPLETE" == true ]]
jq -e '.phase=="category_complete"' "$TRANSFER_STATE_DIR/state.json" >/dev/null
# Changed and new source files require review; nothing resumes blindly.
mkdir -p "$source";printf c >"$source/c.mkv";transfer_checkpoint moving "$source" "$target";printf changed >>"$source/c.mkv"
TORRENT_PENDING_RESUME=true;if torrent_resume_pending;then echo 'Changed source admitted';exit 1;fi
[[ ! -e "$target/c.mkv" && -f "$source/c.mkv" ]]
transfer_checkpoint moving "$source" "$target";printf new >"$source/new.mkv"
if torrent_resume_pending;then echo 'New source file admitted';exit 1;fi
# Capacity deferral preserves source before rsync starts.
space_function=$(declare -f torrent_space_ready)
torrent_space_ready(){ return 75; }
rc=0;safe_move "$source" "$target" || rc=$?;[[ $rc == 75 && -f "$source/new.mkv" && ! -e "$target/new.mkv" ]]
# Empty-source handling must preserve an unfinished checkpoint before either
# the independent Web UI path or normal completion can replace it.
empty_branch=$(sed -n '/# Nothing completed yet/,/# Validate qBittorrent/p' "$repo/user_script/media_torrent_management.sh")
[[ "${empty_branch%%refresh_vuetorrent_if_due*}" == *'Pending transfer has no current source'* ]]
printf 'Exact partial resume, immutable-source/routing proof, honest metrics and capacity deferral passed\n'

#!/bin/bash
# Permission transitions and failures use isolated paths, including real UID
# dropping on Hubble/root runners. No application API, image or live media.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
f=$(mktemp -d /tmp/sidecar-owner-test.XXXXXX);trap 'rm -rf -- "$f"' EXIT
awk '/^# MODULE: ARR/{common=1;next} /^mc_arr\(\) \(/{body=1;next} body&&/^main "\$@"$/{exit} !common||body{print}' "$repo/user_script/media_cleanup.sh" >"$f/module.sh"
source "$f/module.sh"
QUARANTINE_OWNER=$(id -un);((EUID!=0)) || QUARANTINE_OWNER=nobody
uid=$(id -u "$QUARANTINE_OWNER");gid=$(id -g "$QUARANTINE_OWNER")
QUARANTINE_DIRECTORY_MODE=0755;QUARANTINE_FILE_MODE=0755
SIDECAR_BIN_ROOT="$f/media/bin";SIDECAR_STAGE_ROOT="$f/media/.sidecar_handoff/radarr";APP_CONTEXT=RADARR
chmod 755 "$f";mkdir -p "$f/media" "$SIDECAR_BIN_ROOT";chmod 755 "$f/media" "$SIDECAR_BIN_ROOT"
((EUID!=0)) || chown "$uid:$gid" "$f/media" "$SIDECAR_BIN_ROOT"
native_bin_ready(){ :; };log(){ :; };ops_flush_file(){ :; }
eval "$(declare -f sidecar_as_owner|sed '1s/sidecar_as_owner/fixture_real_owner/')"
sidecar_as_owner(){
 if [[ "${fail_move:-false}" == true && $1 == mv ]];then return 1;fi
 fixture_real_owner "$@" || return $?
 if [[ "${fail_created:-false}" == true && $1 == mkdir && "${@: -1}" == "$SIDECAR_BIN_ROOT/CreatedThenInterrupted" ]];then return 1;fi
}
sidecar_prepare_stage
[[ $(stat -c %a "$SIDECAR_STAGE_ROOT") == 700 && $(stat -c '%u:%g' "$SIDECAR_STAGE_ROOT") == "$uid:$gid" ]]
id=$(printf '%064d' 1);stage=$(sidecar_stage_path "$id");printf artwork >"$stage";digest=$(sha256sum "$stage"|cut -d ' ' -f1)
fail_move=true
! sidecar_publish_staged "$id" "$SIDECAR_BIN_ROOT/MoveInterrupted/Season 01/poster.jpg" "$digest"
for p in "$SIDECAR_BIN_ROOT/MoveInterrupted" "$SIDECAR_BIN_ROOT/MoveInterrupted/Season 01";do
 [[ $(stat -c '%u:%g:%a' "$p") == "$uid:$gid:755" ]]
done
[[ -f "$stage" && $(stat -c '%u:%g:%a' "$stage") == "$uid:$gid:755" ]]
fail_move=false;fail_created=true
! sidecar_publish_staged "$id" "$SIDECAR_BIN_ROOT/CreatedThenInterrupted/poster.jpg" "$digest"
[[ $(stat -c '%u:%g:%a' "$SIDECAR_BIN_ROOT/CreatedThenInterrupted") == "$uid:$gid:755" && -f "$stage" ]]
fail_created=false
sidecar_publish_staged "$id" "$SIDECAR_BIN_ROOT/MoveInterrupted/Season 01/poster.jpg" "$digest"
[[ ! -e "$stage" && $(stat -c '%u:%g:%a' "$SIDECAR_PUBLISHED_PATH") == "$uid:$gid:755" ]]
# Recover only the owned handoff path; an unrelated native file is untouched.
printf native >"$SIDECAR_BIN_ROOT/MoveInterrupted/Season 01/native.mkv";chmod 600 "$SIDECAR_BIN_ROOT/MoveInterrupted/Season 01/native.mkv";touch -m -d @1000 "$SIDECAR_BIN_ROOT/MoveInterrupted/Season 01/native.mkv"
normalize_quarantine_permissions "$SIDECAR_PUBLISHED_PATH"
[[ $(stat -c '%a:%Y' "$SIDECAR_BIN_ROOT/MoveInterrupted/Season 01/native.mkv") == 600:1000 ]]
# Changing a linked inode would alter a distinct name outside the bin.
id=$(printf '%064d' 2);stage=$(sidecar_stage_path "$id");printf shared >"$f/external";chmod 600 "$f/external";ln "$f/external" "$stage"
digest=$(sha256sum "$stage"|cut -d ' ' -f1)
! sidecar_publish_staged "$id" "$SIDECAR_BIN_ROOT/Linked/poster.jpg" "$digest"
[[ -f "$stage" && ! -e "$SIDECAR_BIN_ROOT/Linked" && $(stat -c %a "$f/external") == 600 ]]
# Canonical ancestry is required before even correcting an existing parent.
mkdir "$f/outside";ln -s "$f/outside" "$SIDECAR_BIN_ROOT/link"
! sidecar_prepare_bin_parent "$SIDECAR_BIN_ROOT/link/poster.jpg"
[[ ! -e "$f/outside/poster.jpg" ]]
# A source hardlink is refused before the library name is removed.
! sidecar_native_handoff "$(printf '%064d' 3)" "$f/external" "$SIDECAR_BIN_ROOT/Linked2/poster.jpg" "$digest"
[[ -f "$f/external" && ! -e "$SIDECAR_BIN_ROOT/Linked2" ]]
printf 'Native sidecars: owner/group from birth, 0755 files/directories, private staging, mkdir/move interruption, same-user recovery, hardlink and symlink protection passed (UID=%s GID=%s)\n' "$uid" "$gid"
# The SAB module has its own permission policy; shared payload inodes stay intact.
awk '/^# MODULE: ARR/{common=1} /^# MODULE: SAB/{sab=1;next} /^mc_sab\(\) \(/{body=1;next} body&&/^main "\$@"$/{exit} !common||body{print}' "$repo/user_script/media_cleanup.sh" >"$f/sab.sh"
(
 MC_MODULE=sab
 source "$f/sab.sh"
 log(){ :; }
 QUARANTINE_DIR_REAL="$f/sab-quarantine";QUARANTINE_OWNER=$(id -un);QUARANTINE_DIRECTORY_MODE=0755;QUARANTINE_FILE_MODE=0644
 mkdir "$QUARANTINE_DIR_REAL";ln "$f/external" "$QUARANTINE_DIR_REAL/shared.mkv"
 printf ordinary >"$QUARANTINE_DIR_REAL/single.txt";chmod 600 "$QUARANTINE_DIR_REAL/single.txt"
 normalize_quarantine_permissions "$QUARANTINE_DIR_REAL"
 [[ $(stat -c %a "$f/external") == 600 && $(stat -c %a "$QUARANTINE_DIR_REAL/single.txt") == 644 ]]
 ! normalize_quarantine_permissions "$f/outside"
)
printf 'SAB quarantine: separate policy, hard-linked inode preservation and outside-root rejection passed\n'

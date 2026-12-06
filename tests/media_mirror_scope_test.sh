#!/bin/bash
# Isolated receiver fixture: no SSH, live shares or notifications.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/backup_media_remote.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
mkdir -p "$f/source/photos" "$f/receiver/photos"
printf current >"$f/source/new.mkv"
printf source-only >"$f/source/photos/not-in-media-scope.jpg"
# More receiver-only photos than the real-transfer ceiling, plus an ordinary
# obsolete media file. A plain --exclude is insufficient with --delete-excluded.
for ((i=0;i<12;i++));do printf preserved >"$f/receiver/photos/$i.jpg";done
printf obsolete >"$f/receiver/old.mkv"
RSYNC_BASE_ARGS=(-a --delete-delay --delete-excluded --stats)
DEFAULT_EXCLUDES=();RSYNC_RSH=ssh;MAX_DELETIONS=2
PRESERVE_HARD_LINKS=false;LOG_ITEMIZED_CHANGES=false;DRY_RUN=false
build_rsync_args plan '' 0 preflight /mnt/user/secure
for arg in "${plan[@]}";do [[ "$arg" != --max-delete=* ]];done
rsync "${plan[@]}" --dry-run --out-format='%i|%l|%n' "$f/source/" "$f/receiver/" >"$f/plan"
[[ $(awk -F'|' '$1~/^\*deleting/{n++} END{print n+0}' "$f/plan") == 1 ]]
build_rsync_args transfer '' 0 actual /mnt/user/secure
[[ " ${transfer[*]} " == *' --max-delete=2 '* ]]
rsync "${transfer[@]}" "$f/source/" "$f/receiver/" >"$f/copy"
[[ -f "$f/receiver/new.mkv" && ! -e "$f/receiver/old.mkv" && ! -e "$f/receiver/photos/not-in-media-scope.jpg" ]]
for ((i=0;i<12;i++));do [[ $(cat "$f/receiver/photos/$i.jpg") == preserved ]];done
build_rsync_args media '' 0 preflight /mnt/user/media
[[ " ${media[*]} " != *'/photos/'* ]]
# Complete planning must still withhold an unsafe ordinary-media deletion plan.
BACKUP_TMP="$f";MAX_PLANNED_DELETE_FILES=1;MAX_PLANNED_DELETE_PERCENT=100;MAX_PLANNED_DELETE_BYTES=0
MIRROR_DELETION_POLICIES=();log(){ :; }
printf '%s\n' '*deleting  |0|a.mkv' '*deleting  |0|b.mkv' 'Number of files: 100 (reg: 99, dir: 1)' >"$f/unsafe"
if mirror_deletion_guard fixture /source /dest '' 0 "$f/unsafe";then exit 1;fi
MIRROR_PROTECTED_PATHS=('/mnt/user/secure|/photos/*/')
if build_rsync_args bad '' 0 actual /mnt/user/secure;then exit 1;fi
printf 'PASS: complete planning, receiver photo protection, normal deletion, runtime ceiling and unsafe-plan veto\n'

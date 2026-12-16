#!/usr/bin/env bash
# Real temporary-directory retention with controlled space and transfer failures.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/backup_cache_appdata.sh"
# Publication runs unprivileged in CI; ownership is verified by its dedicated fixture.
chown(){ :; }
f=$(mktemp -d /tmp/appdata-retention.XXXXXX)
trap 'rm -rf -- "$f"' EXIT
[[ "$MAX_BACKUPS" == 2 ]]
DEST_DIR="$f/vault";TEMP_DIR="$f/runtime";mkdir -p "$DEST_DIR" "$TEMP_DIR"
MIN_FREE_RESERVE_BYTES=0;PRIORITY_PREFIX=();log(){ :; }
safe_size_bytes(){ find "$1" -type f -printf '%s\n' | awk '{n+=$1}END{print n+0}'; }
verify_backup_directory(){ [[ -f "$1/data" ]] && [[ $(cat "$1/data") == 1234567890 ]]; }
make_generation(){ mkdir -p "$DEST_DIR/backup_2026010$1_000000";printf 1234567890 >"$DEST_DIR/backup_2026010$1_000000/data";touch -t "2026010${1}0000" "$DEST_DIR/backup_2026010$1_000000"; }
for n in 1 2 3;do make_generation "$n";done
mkdir "$DEST_DIR/backup_20260104_000000.partial"
[[ $(reclaimable_successful_backup_bytes 2) == 10 ]]
prune_successful_backups
[[ ! -e "$DEST_DIR/backup_20260101_000000" && -d "$DEST_DIR/backup_20260102_000000" && -d "$DEST_DIR/backup_20260103_000000" && -d "$DEST_DIR/backup_20260104_000000.partial" ]]
if prune_successful_backups 0;then echo 'Zero-generation pruning accepted' >&2;exit 1;fi
staged="$f/backup_20260105_000000.staged";mkdir "$staged";printf 1234567890 >"$staged/data"
available_bytes_for_path(){ local count;count=$(list_paths_by_mtime "$DEST_DIR" d 'backup_[0-9]*_[0-9]*' '.partial'|wc -l);printf '%s\n' "$(( (2-count)*10 ))"; }
# A verified staged replacement cannot reclaim the newest protected generation.
MIN_FREE_RESERVE_BYTES=1
if transfer_staged_backup "$staged";then echo 'Protected generation counted as reclaimable' >&2;exit 1;fi
[[ -d "$DEST_DIR/backup_20260102_000000" && -d "$DEST_DIR/backup_20260103_000000" && -d "$staged" ]]
MIN_FREE_RESERVE_BYTES=0
copy_fail=true
rsync(){ [[ "$copy_fail" != true ]] || return 1;local src="${@: -2:1}" dst="${@: -1}";cp -R "${src}." "$dst"; }
if transfer_staged_backup "$staged";then echo 'Injected transfer failure accepted' >&2;exit 1;fi
[[ ! -e "$DEST_DIR/backup_20260102_000000" && -d "$DEST_DIR/backup_20260103_000000" && -d "$staged" && "$STAGED_RECOVERY_PENDING" == true ]]
rm -rf -- "$DEST_DIR/backup_20260105_000000.partial"
copy_fail=false
transfer_staged_backup "$staged"
[[ -d "$DEST_DIR/backup_20260103_000000" && -d "$DEST_DIR/backup_20260105_000000" && ! -e "$staged" ]]
# A roomy transfer keeps existing copies until promotion, then prunes to two.
staged="$f/backup_20260106_000000.staged";mkdir "$staged";printf 1234567890 >"$staged/data"
available_bytes_for_path(){ printf '1000\n'; }
rsync(){ [[ -d "$DEST_DIR/backup_20260103_000000" && -d "$DEST_DIR/backup_20260105_000000" ]] || return 1;local src="${@: -2:1}" dst="${@: -1}";cp -R "${src}." "$dst"; }
transfer_staged_backup "$staged"
[[ ! -e "$DEST_DIR/backup_20260103_000000" && -d "$DEST_DIR/backup_20260105_000000" && -d "$DEST_DIR/backup_20260106_000000" ]]
printf 'Two-generation retention, protected capacity, interrupted copy recovery and post-promotion pruning passed\n'

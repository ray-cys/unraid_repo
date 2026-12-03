#!/bin/bash
# Filesystem commands are mocked; no /mnt paths, services or media are modified.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/tools/storage_layout.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
[[ ! -e /mnt/codex-layout-fixture ]] || exit 1
realpath(){ printf '%s\n' "${fixture_target:-/mnt/codex-layout-fixture/cloud/logs/script/example}"; }
findmnt(){ [[ "$*" == '-rn -T /mnt/codex-layout-fixture/cloud/logs/script -o TARGET' ]];printf '/mnt/codex-layout-fixture\n'; }
mountpoint(){ [[ "$*" == '-q /mnt/codex-layout-fixture' ]]; }
mkdir(){ printf '%s\n' "$*" >>"$f/directories"; }
usr_ops_storage_prepare /mnt/user/cloud/logs/script/example
(( $(wc -l <"$f/directories")==7 ))
grep -q '/mnt/codex-layout-fixture/cloud/logs/script/example/logs' "$f/directories"
! grep -q '/mnt/user/' "$f/directories"
cp "$f/directories" "$f/before"
fixture_target=/mnt/codex-layout-fixture/different-share/logs/script/example
if usr_ops_storage_prepare /mnt/user/cloud/logs/script/example;then exit 1;fi
cmp "$f/directories" "$f/before"
if usr_ops_storage_prepare /mnt/vault;then exit 1;fi
printf 'Native exclusive-share alias accepted only with matching share/rest and verified mounted pool; unrelated redirects refused\n'

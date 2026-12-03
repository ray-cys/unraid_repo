#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
mkdir -p "$f/root/one" "$f/recovery"
printf '{"pending":"do not replay"}' >"$f/root/one/state.json"
printf old-log >"$f/root/one/run.log.1"
printf '{"schema":1,"scripts":{"one":{"state.json":"state/state.json","run.log":"logs/run.log"}}}' >"$f/map.json"
php "$repo/tools/migrate_storage_layout.php" plan "$f/map.json" "$f/root" "$f/recovery/migration.json" >"$f/plan"
[[ -f "$f/root/one/state.json" && ! -e "$f/root/one/state/state.json" ]]
php "$repo/tools/migrate_storage_layout.php" apply "$f/map.json" "$f/root" "$f/recovery/migration.json"
[[ ! -e "$f/root/one/state.json" && $(cat "$f/root/one/state/state.json") == '{"pending":"do not replay"}' ]]
cmp "$f/root/one/state/state.json" "$f/recovery/original-state/one/state.json"
[[ $(cat "$f/root/one/logs/run.log.1") == old-log ]]
php "$repo/tools/migrate_storage_layout.php" rollback "$f/map.json" "$f/root" "$f/recovery/migration.json"
[[ -f "$f/root/one/state.json" && ! -e "$f/root/one/state/state.json" ]]
# Conflicting destinations are never overwritten.
printf newer >"$f/root/one/state/state.json"
if php "$repo/tools/migrate_storage_layout.php" plan "$f/map.json" "$f/root" "$f/recovery/other.json";then exit 1;fi
[[ $(cat "$f/root/one/state/state.json") == newer ]]
printf 'Storage migration: dry plan, byte preservation, verified snapshots, rollback and conflict refusal passed\n'

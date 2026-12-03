#!/bin/bash
# Filename metadata only; no live state, Docker, email or backups.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d);trap 'rm -rf "$tmp"' EXIT
root="$tmp/logs";status="$root/user_scripts_status"
mkdir -p "$status" "$root/one/cache" "$root/one/archive" "$root/retired"
printf invalid-producer-json >"$root/one/state.json"
printf '{}' >"$root/one/cache/history.json"
printf '{}' >"$root/one/archive/before-test.json"
printf '{}' >"$root/retired/state.json"
printf SECRET >"$tmp/private.json";ln -s "$tmp/private.json" "$root/one/dont-follow.json"
printf '{"schema":1,"valid":true,"jobs":[{"name":"one","role":"one","present":true},{"name":"retired","role":"retired","present":false},{"name":"disabled","role":"disabled","present":true,"enabled":false}]}' >"$tmp/catalog.json"
php "$repo/tools/state_layout_catalog.php" "$tmp/catalog.json" "$root" "$status"
jq -e '.owner=="user-script-state-layout" and (.scripts|keys)==["disabled","one"] and (.scripts.one.files|length)==3 and .scripts.one.complete==false and .scripts.disabled.files==[]' "$status/state-layout.json" >/dev/null
[[ $(cat "$root/one/state.json") == invalid-producer-json ]]
! grep -q SECRET "$status/state-layout.json"
[[ ! -e "$root/disabled" && ! -e "$root/retired/FILES.md" ]]
grep -q cached-evidence "$root/one/FILES.md"
grep -q recovery-history "$root/one/FILES.md"
# Dynamic retirement removes only navigation, never source state.
printf '{"schema":1,"valid":true,"jobs":[{"name":"one","role":"one","present":false}]}' >"$tmp/catalog.json"
php "$repo/tools/state_layout_catalog.php" "$tmp/catalog.json" "$root" "$status"
jq -e '.scripts=={}' "$status/state-layout.json" >/dev/null
[[ -f "$root/one/state.json" ]]
# Preserve user-owned navigation and the last complete shared index.
cp "$status/state-layout.json" "$tmp/before"
printf USER-WORDING >"$root/STATE_FILES.md"
if php "$repo/tools/state_layout_catalog.php" "$tmp/catalog.json" "$root" "$status";then exit 1;fi
cmp "$status/state-layout.json" "$tmp/before"
[[ $(cat "$root/STATE_FILES.md") == USER-WORDING ]]
printf 'State layout: isolated metadata, roles, symlink avoidance, invalid producer preservation, dynamic retirement and user-owned files passed\n'

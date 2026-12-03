#!/bin/bash
# Pure diagnostic helper against synthetic queues; no production entry point.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(mktemp -d /tmp/rename-queue.XXXXXX);trap 'rm -rf -- "$fixture"' EXIT
source <(awk '/^policy_queue_protection_reason\(\) \{/{p=1} p{print} p&&/^}/{exit}' "$repo/user_script/media_cleanup.sh")

# Fresh exact queue evidence explains protected rename conflicts; it never
# creates a disposition or authorizes quarantine. Unrelated downloads do not match.
SONARR_QUEUE_FILE="$fixture/rename-sonarr.json";RADARR_QUEUE_FILE="$fixture/rename-radarr.json"
printf '{"records":[]}' >"$SONARR_QUEUE_FILE"
printf '{"records":[{"downloadId":"RENAME-1","statusMessages":[{"messages":["Not a Custom Format upgrade: AfterRename: 1500; BeforeRename: 6500"]}]}]}' >"$RADARR_QUEUE_FILE"
[[ $(policy_queue_protection_reason rename-1) == *'rename scoring conflict'* ]]
[[ $(policy_queue_protection_reason other) == 'Download remains in an active queue;'* ]]
printf 'Cleanup retains exact rename conflicts without authorizing disposal\n'

#!/bin/bash
# Notification capture only; no real Docker calls, restarts or email.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(mktemp -d /tmp/watchdog-wording.XXXXXX);trap 'rm -rf "$fixture"' EXIT
source "$repo/user_script/docker_service_watchdog.sh"
TMP_DIR="$fixture";STATE_DIR="$fixture";STATE_FILE="$fixture/state.json";STATE_WORK="$STATE_FILE";LOG_FILE="$fixture/log";NOW=1796013000
KOMETA_WEEKLY_REPORTING=false;STACK_WEEKLY_REPORTING=false
NOTIFY_BIN="$fixture/notify";export CAPTURE="$fixture/mail"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" >>"$CAPTURE"\n' >"$NOTIFY_BIN";chmod +x "$NOTIFY_BIN"
printf '{"version":2,"observations":{"kometa:job-errors":{"active":true,"severity":"WARNING","message":"Run completed with processing errors","first":1796012502,"bad":3,"good":0,"evidenceIdentity":"kometa:1796012502","runFinishedAt":1796012502}},"notification":{"issues":{}}}' >"$STATE_WORK"
notify_changes
 grep -q 'processing findings remain active' "$CAPTURE"
 grep -q 'Native run:' "$CAPTURE"
 grep -q 'not a new job failure at every check' "$CAPTURE"
! grep -q 'findings cleared\|consecutive failed checks' "$CAPTURE"
count=$(wc -l <"$CAPTURE");notify_changes;[[ "$count" == "$(wc -l <"$CAPTURE")" ]]
 jq '.observations={}' "$STATE_WORK" >"$fixture/next";mv "$fixture/next" "$STATE_WORK"
notify_changes
grep -q 'Docker watchdog findings cleared' "$CAPTURE"
grep -q 'Resolved: kometa:job-errors' "$CAPTURE"
printf 'Active processing wording, exact-run observation counter, deduplication and explicit cleared transition passed\n'

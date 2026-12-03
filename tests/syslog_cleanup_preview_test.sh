#!/bin/bash
# Synthetic web log lines and isolated incident state; no syslog/system edits.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/host_health_watchdog.sh"
f=$(mktemp -d /tmp/preview-filter.XXXXXX);trap 'rm -rf -- "$f"' EXIT
STATE_DIR=$f;SYSLOG_INCIDENT_ROOT=$f;log(){ :; }
line='Dec  3 20:09:38 Hubble nginx: 2026/12/03 20:09:38 [error] 2079314#2079314: *280054 open() "/usr/local/emhttp/mnt/cache/appdata/metafusion/quarantine/cleanup/3f2b2d4b77904568b6e7d41c17a55e5d.jpg" failed (2: No such file or directory) while sending to client, client: 100.104.63.116, server: hubble.taila4be9.ts.net, request: "GET /mnt/cache/appdata/metafusion/quarantine/cleanup/3f2b2d4b77904568b6e7d41c17a55e5d.jpg HTTP/2.0", host: "hubble.taila4be9.ts.net", referrer: "https://hubble.taila4be9.ts.net/Main/Browse?dir=%2Fmnt%2Fcache%2Fappdata%2Fmetafusion%2Fquarantine%2Fcleanup"'
syslog_missing_cleanup_preview "$line";is_ignored_line "$line"
hold(){ if syslog_missing_cleanup_preview "$1";then printf 'Unsafe suppression: %s\n' "$1" >&2;exit 1;fi; }
hold "${line/'(2: No such file or directory)'/'(13: Permission denied)'}"
hold "${line/'(2: No such file or directory)'/'(5: Input/output error)'}"
hold "${line//metafusion/otherapp}"
hold "${line//quarantine\/cleanup/quarantine\/elsewhere}"
hold "${line/'request: "GET '/'request: "POST '}"
hold "${line//3f2b2d4b77904568b6e7d41c17a55e5d/poster}"
hold "${line/HTTP\/2.0/HTTP\/2.0 unexpected}"
hold "${line%%, referrer:*}"
hold "${line/dir=/dir=wrong}"
hold "$line Out of memory: Killed process"
# Existing ordinary incidents become informational, not falsely 'recovered'.
jq -n --arg line "$line" '{schema:1,incidents:{ordinary:{severity:"WARNING",example:$line,requiresAttention:true},critical:{severity:"CRITICAL",example:$line,requiresAttention:true}}}' >"$f/incidents.json"
syslog_reconcile_expected_incidents
jq -e '.incidents.ordinary.disposition=="ignored-browser-preview" and .incidents.ordinary.status=="INFORMATIONAL" and .incidents.ordinary.requiresAttention==false and .incidents.critical.requiresAttention==true and .incidents.critical.disposition==null' "$f/incidents.json" >/dev/null
printf 'Exact missing-image Browse requests suppressed; permission/I/O/other-app/critical events preserved; historical evidence retained\n'

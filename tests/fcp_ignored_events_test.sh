#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/host_health_watchdog.sh"
root=$(mktemp -d);root=$(realpath "$root");trap 'rm -rf "$root"' EXIT
STATE_DIR="$root/state";mkdir "$STATE_DIR";SYSLOG_INCIDENT_ROOT="$STATE_DIR";mountpoint(){ return 1; };log(){ :; }
ordinary='Nov 29 13:00:00 Hubble root: Fix Common Problems: Error: A future plugin finding ** Ignored'
critical='Nov 29 13:00:00 Hubble root: Fix Common Problems: Error: I/O error on device ** Ignored'
other='Nov 29 13:00:00 Hubble nginx: error: root: Fix Common Problems: Error: Other app ** Ignored'
syslog_fcp_explicitly_ignored "$ordinary"
syslog_fcp_explicitly_ignored '2026-11-29T13:00:00+08:00 Hubble root[123]: Fix Common Problems: Warning: Another future finding ** Ignored'
if syslog_fcp_explicitly_ignored "$other";then exit 1;fi
if syslog_fcp_explicitly_ignored "${ordinary% ** Ignored}";then exit 1;fi
printf '%s\n%s\n%s\n' "$ordinary" "$critical" "$other" >"$root/input"
filter_matching_errors "$root/input" "$root/matches"
[[ $(wc -l <"$root/matches") == 2 ]]
grep -Fq "$critical" "$root/matches";grep -Fq "$other" "$root/matches"
# Historical ordinary findings reclassify from explicit source evidence; critical
# findings retain severity/review despite the same native ignore marker.
jq -n --arg a "$ordinary" --arg b "$critical" '{schema:1,incidents:{ordinary:{example:$a,severity:"WARNING",requiresAttention:false},critical:{example:$b,severity:"CRITICAL",requiresAttention:true}}}' >"$STATE_DIR/incidents.json"
syslog_reconcile_expected_incidents
jq -e '.incidents.ordinary.disposition=="ignored-by-fcp" and .incidents.critical.requiresAttention==true and .incidents.critical.disposition==null' "$STATE_DIR/incidents.json" >/dev/null
printf 'Dynamic explicit FCP ignore marker, source attribution, future/unignored messages and critical bypass passed\n'

#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/tools/host_health_coordination.sh"
source "$root/tools/host_health_probes.sh"
HH_STATE='{"conditions":{},"baselines":{"network":{}}}';HH_NOW=1000000;HH_OBSERVATIONS='[]'
hh_lifecycle;[[ -z "$HH_PENDING_BODY" ]]
HH_OBSERVATIONS='[{"id":"gpu:a","title":"Intel GPU","severity":"critical","confirmations":1,"detail":"Render device missing","action":"Check mapping. No reset attempted."},{"id":"gpu:b","title":"Intel GPU","severity":"critical","confirmations":1,"detail":"Driver unavailable","action":"Check mapping. No reset attempted."}]'
hh_lifecycle
[[ $(grep -c '^-' <<<"$HH_PENDING_BODY") == 1 ]]
grep -q 'Needs attention: 2' <<<"$HH_PENDING_BODY";grep -q 'Action taken:' <<<"$HH_PENDING_BODY";grep -q 'Next step: Check mapping' <<<"$HH_PENDING_BODY"
! grep -q 'No reset' <<<"$HH_PENDING_BODY"
for i in 1 2;do HH_NOW=$((HH_NOW+300));HH_OBSERVATIONS='[{"id":"gpu:a","title":"Intel GPU","severity":"ok","detail":"Render device restored"},{"id":"gpu:b","title":"Intel GPU","severity":"ok","detail":"Driver restored"}]';hh_lifecycle;done
grep -q 'RECOVERED' <<<"$HH_PENDING_BODY";! grep -q 'Next step:' <<<"$HH_PENDING_BODY"
# Daily composition keeps actual actions separate from recommendations and does
# not append routine capacity or sleeping-device lists to recovery email.
source "$root/user_script/host_health_monitor.sh"
HEALTH_ALERTS_SECTION='NEEDS ATTENTION
- Cache
  Next step: Inspect storage.'
NOTIFICATION_RECOVERY_SECTION='RECOVERED
- Disk temperature restored'
HOST_HEALTH_COVERAGE_LINE='Coverage: 2 disks; unverified=1'
HOST_HEALTH_COVERAGE='{"devices":[{"label":"disk1","status":"deferred","reason":"sleeping","nextEligibleAttempt":"later"},{"label":"cache","status":"unverified","reason":"collector unavailable","nextEligibleAttempt":"retry next collection"}]}'
FINDING_CRITICAL_COUNT=1;FINDING_WARNING_COUNT=0;NOTIFICATION_RESOLVED_COUNT=1;STORAGE_TOP_LINES='Routine pool totals'
SMART_TEST_STARTED_THIS_RUN=1;DOCKER_SCRUB_STARTED=0
compose_notification
[[ "$NOTIFY_BODY" == 'HOST HEALTH REPORT'* ]]
grep -q 'Action taken: Available health evidence collected' <<<"$NOTIFY_BODY"
grep -q 'SMART self-tests started: 1; completion remains pending' <<<"$NOTIFY_BODY"
grep -q 'Coverage gap: cache' <<<"$NOTIFY_BODY";! grep -q 'sleeping\|Routine pool totals' <<<"$NOTIFY_BODY"
printf 'Host grouping, quiet healthy runs, verified recovery, action/next-step distinction and bounded coverage passed\n'
bash -euo pipefail -s -- "$root" <<'SYSLOG_FIXTURE'
 root=$1
 source "$root/user_script/host_health_watchdog.sh"
 f=$(mktemp -d);trap 'cleanup_temp_files;rm -rf "$f"' EXIT
 STATE_DIR=$f;TEMP_FILES=();SYSLOG_FILE=$f/input
 printf '%s\n' 'Dec  3 10:00:01 Hubble app[11]: import error' 'Dec  3 10:00:02 Hubble app[12]: import error' 'Dec  3 10:00:03 Hubble kernel: GPU HANG' >"$SYSLOG_FILE"
 build_new_syslog_chunk(){ cp "$SYSLOG_FILE" "$1"; }
 filter_matching_errors(){ cp "$1" "$2";INCIDENT_NEXT="$STATE_DIR/next";: >"$INCIDENT_NEXT"; }
 log(){ :; };write_cursor(){ :; }
 notify_unraid(){ printf '%s' "$3" >"$f/email"; }
 check_syslog_errors
 grep -q 'Events: 3 | Related groups: 2' "$f/email"
 grep -q '2 occurrence(s)' "$f/email";grep -q 'Action taken:' "$f/email";grep -q 'Next step:' "$f/email"
 [[ $(grep -n 'CRITICAL' "$f/email"|head -1|cut -d: -f1) -lt $(grep -n 'WARNING' "$f/email"|head -1|cut -d: -f1) ]]
SYSLOG_FIXTURE
printf 'Syslog groups repeated timestamp/PID variants, preserves counts and prioritizes critical evidence\n'

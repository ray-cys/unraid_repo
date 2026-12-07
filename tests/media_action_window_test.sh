#!/usr/bin/env bash
# Exhaustive clock fixtures only: no APIs, state changes or actual recovery.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export repo
bash <<'MONITOR'
set -euo pipefail
source <(awk '/^# LOCK$/{exit} {print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
START_TIME=1000
# Verify the configured timezone independently of the machine's timezone.
date(){ [[ "$TZ" == Asia/Singapore ]];case "${@: -1}" in +%H) printf '%02d\n' "$test_hour";; +%M) printf '%02d\n' "$test_minute";; *) return 99;;esac; }
for ((test_hour=0;test_hour<24;test_hour++));do
 for ((test_minute=0;test_minute<60;test_minute++));do
  actual=0;automation_window_open && actual=1
  expected=0;if ((test_hour%2==1 && test_minute>=5 && test_minute<15));then expected=1;fi
  [[ "$actual" == "$expected" ]] || { echo "Wrong monitor gate: $test_hour:$test_minute";exit 1; }
 done
done
MONITOR
bash <<'INTEGRITY'
set -euo pipefail
source "$repo/user_script/media_integrity_audit.sh"
date(){ [[ "$TZ" == Asia/Singapore ]];case "${@: -1}" in +%H) printf '%02d\n' "$test_hour";; +%M) printf '%02d\n' "$test_minute";; *) return 99;;esac; }
for ((test_hour=0;test_hour<24;test_hour++));do
 for ((test_minute=0;test_minute<60;test_minute++));do
  actual=0;recovery_window_open && actual=1
  expected=0;if ((test_hour%2==1 && test_minute>=5 && test_minute<15));then expected=1;fi
  [[ "$actual" == "$expected" ]] || { echo "Wrong recovery gate: $test_hour:$test_minute";exit 1; }
  actual=0;recovery_new_window_open && actual=1
  expected=0;if ((test_hour%2==1 && test_minute>=5 && test_minute<12));then expected=1;fi
  [[ "$actual" == "$expected" ]] || { echo "Wrong new-grab guard: $test_hour:$test_minute";exit 1; }
 done
done
INTEGRITY
printf 'All 1,440 Singapore clock minutes checked for monitor, delegated recovery and final-three-minute new-grab reserve\n'

#!/bin/bash
# shellcheck disable=SC2034
set -euo pipefail
[[ $(uname -s) == Linux ]] || { echo 'Linux /proc fixture required';exit 0; }
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d /tmp/integrity-admission-test.XXXXXX)
trap 'rm -rf "$work"' EXIT
export BASELINE_ADMISSION_LOCK=$work/admit.lock BASELINE_ADMISSION_REQUEST=$work/request.json BASELINE_ADMISSION_WAIT_SECONDS=8
source "$root/tools/media_integrity_admission.sh"
# Active worker completes; baseline waits and reserves against further workers.
(flock -x 9;touch "$work/active";sleep 3) 9>"$work/run.lock" & holder=$!
while [[ ! -f "$work/active" ]];do sleep .1;done
(
 exec 9>"$work/run.lock"
 trap integrity_baseline_release EXIT
 integrity_baseline_acquire
 touch "$work/acquired"
) & baseline=$!
for i in {1..20};do integrity_baseline_pending && break;sleep .1;done
integrity_baseline_pending
# A duplicate must not take another turn or remove the first reservation.
(exec 9>"$work/run.lock";rc=0;integrity_baseline_acquire || rc=$?;[[ $rc == 76 ]])
integrity_baseline_pending
wait "$holder";wait "$baseline"
[[ -f "$work/acquired" && ! -f "$BASELINE_ADMISSION_REQUEST" ]]
! integrity_baseline_pending
# A timeout preserves the active owner and removes only its own reservation.
(flock -x 9;touch "$work/active2";sleep 4) 9>"$work/run.lock" & holder=$!
while [[ ! -f "$work/active2" ]];do sleep .1;done
(exec 9>"$work/run.lock";BASELINE_ADMISSION_WAIT_SECONDS=1;rc=0;integrity_baseline_acquire || rc=$?;[[ $rc == 75 ]])
kill -0 "$holder";[[ ! -f "$BASELINE_ADMISSION_REQUEST" ]];wait "$holder"
# Marker alone cannot block admission, even with a live owner and valid identity.
pid=$BASHPID;token=$(integrity_process_start "$pid")
jq -n --argjson pid "$pid" --arg start "$token" --arg boot "$(cat /proc/sys/kernel/random/boot_id)" --argjson expires "$(( $(date +%s)+30 ))" '{schema:1,role:"media_integrity_audit",mode:"baseline",pid:$pid,start:$start,boot:$boot,expires:$expires}' >"$BASELINE_ADMISSION_REQUEST"
! integrity_baseline_pending
# Cancellation releases reservation and makes priority work eligible immediately.
rm "$BASELINE_ADMISSION_REQUEST"
(flock -x 9;touch "$work/active3";sleep 5) 9>"$work/run.lock" & holder=$!
while [[ ! -f "$work/active3" ]];do sleep .1;done
(
 exec 9>"$work/run.lock"
 trap 'integrity_baseline_release;exit 143' TERM
 integrity_baseline_acquire
) & baseline=$!
for i in {1..20};do integrity_baseline_pending && break;sleep .1;done
integrity_baseline_pending;kill -TERM "$baseline";wait "$baseline" || [[ $? == 143 ]]
! integrity_baseline_pending
wait "$holder"
echo 'PASS: handoff, priority yielding, duplicate, timeout, stale reservation and cancellation'

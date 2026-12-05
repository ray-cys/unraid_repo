#!/usr/bin/env bash
# Isolated operational-log fixtures: no mounts, Docker, APIs or producer actions.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export PATH="/opt/homebrew/opt/coreutils/libexec/gnubin:/opt/homebrew/opt/findutils/libexec/gnubin:/opt/homebrew/bin:$PATH"
WORK=$(mktemp -d /tmp/run-logging-test.XXXXXX)
writer=''
trap '[[ -z "$writer" ]] || kill "$writer" 2>/dev/null || true; rm -rf -- "${WORK:?}"' EXIT
export MODULE="$ROOT/tools/run_logging.sh" LOG_ROOT="$WORK/owner"
mkdir -p "$LOG_ROOT"
for n in 1 2 3 4 5 6 7;do
  code=0;[[ $n != 5 ]] || code=9
  run_rc=0
  bash -c 'source "$MODULE";usr_run_log_start "$LOG_ROOT" || exit $?;printf "run=%s outcome=%s\n" "$1" "$2" >>"$LOG_ROOT/logs/current.log";exit "$2"' fixture "$n" "$code" || run_rc=$?
  [[ $run_rc == "$code" ]]
done
source "$MODULE"
[[ $(find "$LOG_ROOT/logs/archive" -type f -name 'run-*.log.gz' | wc -l) == 4 ]]
[[ $(cat "$LOG_ROOT/logs/current.log") == 'run=7 outcome=0' ]]
gzip -dc "$LOG_ROOT"/logs/archive/run-*.log.gz >"$WORK/retained"
for n in 3 4 5 6;do grep -q "run=$n " "$WORK/retained";done
! grep -qE 'run=(1|2) ' "$WORK/retained"
grep -q 'run=5 outcome=9' "$WORK/retained"
# Active writers must not lose or rotate their current file.
export READY="$WORK/ready" STOP="$WORK/stop"
bash -c 'source "$MODULE";usr_run_log_start "$LOG_ROOT";printf live >"$LOG_ROOT/logs/current.log";touch "$READY";while [[ ! -f "$STOP" ]];do sleep .05;done' &
writer=$!
for ((i=0;i<100;i++));do [[ ! -f "$READY" ]] || break; sleep .05;done
[[ -f "$READY" ]]
rc=0;bash -c 'source "$MODULE";usr_run_log_start "$LOG_ROOT"' 2>"$WORK/contention" || rc=$?
[[ $rc == 75 && $(cat "$LOG_ROOT/logs/current.log") == live ]]
touch "$STOP";wait "$writer";writer=''
# Idempotent setup in the same process must not clear its already written lines.
bash -c 'source "$MODULE";usr_run_log_start "$LOG_ROOT";printf kept >>"$LOG_ROOT/logs/current.log";usr_run_log_start "$LOG_ROOT";[[ $(cat "$LOG_ROOT/logs/current.log") == kept ]]'
# Bounds keep the active inode, so existing append descriptors remain attached.
printf '%020000d' 1 >"$LOG_ROOT/logs/current.log"
exec 8>>"$LOG_ROOT/logs/current.log"
usr_run_log_bound "$LOG_ROOT/logs/current.log" 4096
printf last-line >&8;exec 8>&-
[[ $(stat -c %s "$LOG_ROOT/logs/current.log") -lt 4096 ]]
grep -q last-line "$LOG_ROOT/logs/current.log"
# Symlink refusal must leave the target unchanged.
mkdir "$WORK/unsafe";mkdir "$WORK/unsafe/logs"
printf protected >"$WORK/protected"
ln -s "$WORK/protected" "$WORK/unsafe/logs/current.log"
if bash -c 'source "$MODULE";usr_run_log_start "$1"' fixture "$WORK/unsafe";then exit 1;fi
[[ $(cat "$WORK/protected") == protected ]]
printf 'Per-run logs passed: five-run retention, failed-run preservation, active-owner protection, idempotence, bounds and symlink refusal\n'

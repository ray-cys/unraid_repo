#!/usr/bin/env bash
# Synthetic local mirrors only. SSH, mount checks and rsync are isolated stubs.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export REAL_RSYNC_BIN
REAL_RSYNC_BIN=$(command -v rsync)
fixture=$(mktemp -d /tmp/media-backup-checks.XXXXXX)
fixture=$(realpath "$fixture")
trap 'rm -rf -- "$fixture"' EXIT
export VAULT_MOUNT="$fixture" DRILL_ROOT="$fixture/staging" LOG_DIR="$fixture/logs" LOCK_FILE="$fixture/drill.lock"
mkdir -p "$LOG_DIR/receipts" "$fixture/bin" "$fixture/source/movies" "$fixture/source/series" "$fixture/mirror/movies" "$fixture/mirror/series" "$LOG_DIR"
printf 'movie bytes\n' >"$fixture/source/movies/Movie [2026].mkv"
printf 'episode bytes\n' >"$fixture/source/series/Show S01E01.mkv"
cp -R "$fixture/source/." "$fixture/mirror/"
cat >"$fixture/bin/mountpoint" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat >"$fixture/bin/ssh" <<'STUB'
#!/usr/bin/env bash
[[ "${FAIL_SSH:-0}" != 1 ]] || exit 255
if [[ "${REAL_RSYNC_MODE:-0}" == 1 ]];then
    while (($#));do
        case "$1" in -l|-p|-o) shift 2;;root@iss|iss) shift;break;;*) exit 64;;esac
    done
    exec bash -c "$*"
fi
# Last argument is the guarded remote command; return only its exact path.
cmd=${!#}; path=${cmd##*realpath -e -- }
eval "printf '%s\n' $path"
STUB
cat >"$fixture/bin/rsync" <<'STUB'
#!/usr/bin/env bash
[[ "${REAL_RSYNC_MODE:-0}" != 1 ]] || exec "$REAL_RSYNC_BIN" "$@"
[[ "${FAIL_COPY:-0}" != 1 ]] || exit 23
[[ "${STALL_COPY:-0}" != 1 ]] || sleep 40
count=$#;eval 'src=${'"$((count-1))"'}';eval 'dest=${'"$count"'}'
src=${src#*:};cp -- "$src" "$dest"
[[ "${CHANGE_SOURCE:-0}" != 1 ]] || printf x >>"$CHANGE_SOURCE_PATH"
STUB
chmod +x "$fixture/bin/"*
export PATH="$fixture/bin:$PATH"
# Plan validator rejects non-/mnt roots. Place fixture under /mnt only through
# a private string adapter in the sourced validation fixture, never in production.
source "$repo/user_script/backup_restore_drill.sh"
md_validate_plan_original=$(declare -f md_validate_plan)
eval "${md_validate_plan_original/md_validate_plan/md_validate_plan_real}"
jq -n --arg source "$fixture/source" --arg dest "$fixture/mirror" \
 '{schema:1,run:"fixture",remote:"root@iss",lease:"fixture",sshOptions:[],jobs:[{source:$source,destination:$dest}],maxBytes:1048576,maxFiles:2,seconds:30}' >"$fixture/plan.json"
md_validate_plan(){ jq '.jobs|=map(.source="/mnt/source"|.destination="/mnt/mirror")' "$1" >"$fixture/validation.json";md_validate_plan_real "$fixture/validation.json"; }
mkdir "$fixture/work"
md_sample_worker "$fixture/plan.json" "$fixture/work" "$fixture/result.json"
jq -e '.status=="OK" and .verified==2 and .bytes>0 and (.files|length)==2' "$fixture/result.json" >/dev/null
[[ ! -e "$fixture/work/restored.payload" ]]
cmp "$fixture/source/movies/Movie [2026].mkv" "$fixture/mirror/movies/Movie [2026].mkv"
printf 'different bytes\n' >"$fixture/mirror/movies/Movie [2026].mkv"
md_sample_worker "$fixture/plan.json" "$fixture/work" "$fixture/mismatch.json"
jq -e '.status=="FAILED" and any(.files[];.status=="CHECKSUM_MISMATCH")' "$fixture/mismatch.json" >/dev/null
export FAIL_COPY=1
md_sample_worker "$fixture/plan.json" "$fixture/work" "$fixture/failure.json"
jq -e '.status=="FAILED" and .verified==0' "$fixture/failure.json" >/dev/null
unset FAIL_COPY
cp "$fixture/source/movies/Movie [2026].mkv" "$fixture/mirror/movies/Movie [2026].mkv"
export CHANGE_SOURCE=1 CHANGE_SOURCE_PATH="$fixture/source/movies/Movie [2026].mkv"
md_sample_worker "$fixture/plan.json" "$fixture/work" "$fixture/race.json"
jq -e '.status=="UNVERIFIED" and .sourceChanges>0 and all(.files[];.status!="CHECKSUM_MISMATCH")' "$fixture/race.json" >/dev/null
unset CHANGE_SOURCE
# Missing video files must not establish verification.
mv "$fixture/source/movies/Movie [2026].mkv" "$fixture/source/movies/Movie.txt"
mv "$fixture/source/series/Show S01E01.mkv" "$fixture/source/series/Show.txt"
md_sample_worker "$fixture/plan.json" "$fixture/work" "$fixture/empty.json"
jq -e '.status=="UNVERIFIED" and .verified==0' "$fixture/empty.json" >/dev/null
jq '.maxFiles=99' "$fixture/plan.json" >"$fixture/invalid.json"
if md_validate_plan "$fixture/invalid.json";then echo 'Invalid budget accepted';exit 1;fi
source "$repo/tools/media_backup_measurements.sh"
{
 mp_record Hubble $'at\t100\ncpu\t1000\t600\t100\nnet\teth0\t0\t0\t2500\tfull\t1\ndisk\tsda\t0\t0\t0\n'
 mp_record Hubble $'at\t110\ncpu\t2000\t1100\t200\nnet\teth0\t1000\t2000\t2500\tfull\t1\ndisk\tsda\t20\t40\t5000\n'
 # Counter reset produces no negative/invented rate.
 mp_record Hubble $'at\t120\ncpu\t500\t200\t10\nnet\teth0\t10\t20\t2500\tfull\t1\ndisk\tsda\t1\t1\t1\n'
} >"$fixture/perf.jsonl"
mp_report "$fixture/perf.jsonl" "$fixture/perf.json" 1 false
jq -e '.missingSamples==1 and .hosts[0].meanCpuBusyPct==40 and .hosts[0].meanIowaitPct==10 and .hosts[0].network[0].meanTxBytesPerSecond==200 and .hosts[0].network[0].intervals==1 and .hosts[0].disks[0].meanUtilizationPct==50 and .hosts[0].links[0].speedMbps==2500' "$fixture/perf.json" >/dev/null
BACKUP_TMP="$fixture";RUN_STAMP=fixture
cp "$fixture/perf.jsonl" "$BACKUP_TMP/performance.jsonl"
printf '{"label":"Media","attempt":1,"seconds":10,"bytesSent":10485760}\n' >"$BACKUP_TMP/job-timings.jsonl"
mp_snapshot(){ printf 'at\t130\ncpu\t3000\t1600\t300\n'; }
backup_ssh(){ cat >/dev/null;mp_snapshot; }
log(){ :; }
sleep 0.05 & MP_PID=$!
mp_finish
jq -e '.run=="fixture" and (.jobAttempts|length)==1 and (.hosts|length)==2' "$LOG_DIR/receipts/performance-latest.json" >/dev/null
[[ "$MP_SUMMARY" == *'1 MiB/s sent'* ]]
if [[ $(uname -s) == Linux ]];then
    MEDIA_PERFORMANCE_INTERVAL=30
    # The sampler must release inherited lock handles even before normal cleanup.
    exec {test_fd}>"$fixture/sampler.lock"
    flock -n "$test_fd"
    mp_start
    exec {test_fd}>&-
    sleep 1
    flock -n "$fixture/sampler.lock" true
    mp_finish
    [[ -z "$MP_PID" && -f "$LOG_DIR/receipts/performance-latest.json.previous" ]]
    # Exercise the real CLI worker/timeout/cleanup on Linux with only private
    # fixture paths permitted. Production validator is separately checked above.
    sed -e "s|startswith(\"/mnt/\")|startswith(\"$fixture/\")|g" \
      -e "s|/run/hubble-iss-backup.lock.owner|$fixture/lease.owner|g" "$repo/user_script/backup_restore_drill.sh" >"$fixture/drill.sh"
    mv "$fixture/source/movies/Movie.txt" "$fixture/source/movies/Movie [2026].mkv"
    mv "$fixture/source/series/Show.txt" "$fixture/source/series/Show S01E01.mkv"
    cp "$fixture/source/movies/Movie [2026].mkv" "$fixture/mirror/movies/Movie [2026].mkv"
    bash "$fixture/drill.sh" --media-mirror-plan "$fixture/plan.json" "$fixture/cli.json"
    jq -e '.status=="OK" and .verified==2' "$fixture/cli.json" >/dev/null
    [[ $(find "$DRILL_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'media-sample.*'|wc -l) == 0 ]]
    # Real local rsync client/server protocol through a fake SSH transport.
    # This exercises protected paths, spaces and the remote lease guard.
    printf 'fixture\n' >"$fixture/lease.owner"
    export REAL_RSYNC_MODE=1
    bash "$fixture/drill.sh" --media-mirror-plan "$fixture/plan.json" "$fixture/protocol.json"
    jq -e '.status=="OK" and .verified==2' "$fixture/protocol.json" >/dev/null
    unset REAL_RSYNC_MODE
    export REAL_TIMEOUT
    REAL_TIMEOUT=$(command -v timeout)
    cat >"$fixture/bin/timeout" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == --signal=TERM && "${SIM_TIMEOUT:-0}" == 1 ]];then exit 124;fi
exec "$REAL_TIMEOUT" "$@"
STUB
    chmod +x "$fixture/bin/timeout"
    export SIM_TIMEOUT=1
    if bash "$fixture/drill.sh" --media-mirror-plan "$fixture/plan.json" "$fixture/cli.json";then echo 'Timeout counted as pass';exit 1;fi
    jq -e '.status=="UNVERIFIED" and .verified==0' "$fixture/cli.json" >/dev/null
    [[ -f "$fixture/cli.json.previous" ]]
    [[ $(find "$DRILL_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'media-sample.*'|wc -l) == 0 ]]
    unset SIM_TIMEOUT
fi
echo 'Media restore success, mismatch, failure, source race, empty selection, budgets and telemetry reset fixtures passed'

#!/usr/bin/env bash
# Synthetic state only; no installers, containers, native settings or emails.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d /tmp/update-journal-test.XXXXXX)
trap 'rm -rf -- "$fixture"' EXIT
export repo fixture
bash <<'PRODUCER'
set -euo pipefail
source "$repo/user_script/system_update_coordinator.sh"
STATE_EXPORT_LOCK="$fixture/export.lock"
mkdir -p "$fixture/ram" "$fixture/vault"
target="$fixture/vault/state.json"
printf '{"schema":1,"jobs":{},"generation":0}\n' >"$target"
# Simulate a slow cross-filesystem copy. Readers must see the old complete
# document until the finished sibling is renamed over it.
cat(){
    local file=${!#}
    if [[ "$file" == "$fixture/ram/next" ]];then
        head -c 16 "$file";sleep 0.02;tail -c +17 "$file"
    else command cat "$@";fi
}
mv(){
    local from=${@: -2:1} to=${@: -1}
    [[ "${from%/*}" == "${to%/*}" ]] || { echo 'Non-atomic publication attempted' >&2;return 1; }
    command mv "$@"
}
(
    for generation in {1..12};do
        jq -n --argjson n "$generation" '{schema:1,jobs:{},generation:$n,padding:([range(0;4096)]|map("x")|join(""))}' >"$fixture/ram/next"
        publish "$fixture/ram/next" "$target"
    done
) & writer=$!
while kill -0 "$writer" 2>/dev/null;do
    jq -e '.schema==1 and (.jobs|type)=="object"' "$target" >/dev/null
done
wait "$writer"
jq -e '.generation==12' "$target" >/dev/null
before=$(sha256sum "$target")
cat(){ return 1; }
printf '{"schema":1,"jobs":{}}' >"$fixture/ram/next"
if publish "$fixture/ram/next" "$target";then echo 'Failed copy accepted';exit 1;fi
[[ "$before" == "$(sha256sum "$target")" ]]
[[ $(find "$fixture/vault" -maxdepth 1 -name '.update-publish.*'|wc -l) == 0 ]]
PRODUCER
bash <<'CONSUMER'
set -euo pipefail
source "$repo/user_script/docker_service_watchdog.sh"
TMP_DIR="$fixture/reader";mkdir -p "$TMP_DIR" "$fixture/bin" "$fixture/maintenance"
DOCKER_MAINTENANCE_DIR="$fixture/maintenance"
UPDATE_COORDINATOR_STATE_FILE="$fixture/journal"
export JOURNAL_READ_COUNTER="$fixture/read-counter"
cat >"$fixture/bin/cat" <<'CAT'
#!/usr/bin/env bash
if [[ "${JOURNAL_TRANSIENT:-false}" == true ]];then
    count=0;[[ ! -f "$JOURNAL_READ_COUNTER" ]] || read -r count <"$JOURNAL_READ_COUNTER"
    count=$((count+1));printf '%s\n' "$count" >"$JOURNAL_READ_COUNTER"
    if ((count==1));then printf '{"schema":';exit 0;fi
fi
exec /bin/cat "$@"
CAT
chmod +x "$fixture/bin/cat"
export PATH="$fixture/bin:$PATH" JOURNAL_TRANSIENT=true
printf '{"schema":1,"jobs":{"one":{"kind":"docker","name":"sonarr","status":"VERIFYING"}}}' >"$UPDATE_COORDINATOR_STATE_FILE"
watchdog_update_snapshot "$UPDATE_COORDINATOR_STATE_FILE"
[[ $(command cat "$JOURNAL_READ_COUNTER") -ge 2 ]]
unset JOURNAL_TRANSIENT
maintenance_active sonarr
if maintenance_active radarr;then echo 'Independent app incorrectly held';exit 1;fi
calls=0;observe(){ calls=$((calls+1));SEEN["$1"]=1; }
printf '{"schema":' >"$UPDATE_COORDINATOR_STATE_FILE"
maintenance_active sonarr || true
maintenance_active radarr || true
[[ "$calls" == 1 && "${RECOVERY_BLOCKED[sonarr]}" == 1 && "${RECOVERY_BLOCKED[radarr]}" == 1 ]]
printf '{"schema":1,"jobs":{}}' >"$UPDATE_COORDINATOR_STATE_FILE"
# Invalid evidence holds the current run; fresh valid evidence on the next
# run releases the journal protection without deleting any updater jobs.
UPDATE_JOURNAL_READ_FAILED=false
if maintenance_active sonarr;then echo 'Completed journal retained maintenance';exit 1;fi
ln -s "$UPDATE_COORDINATOR_STATE_FILE" "$fixture/link"
if watchdog_update_snapshot "$fixture/link";then echo 'Symlink journal trusted';exit 1;fi
CONSUMER
printf 'Atomic publication, concurrent readers, failed-copy preservation, bounded retry and fail-closed journal guards passed\n'

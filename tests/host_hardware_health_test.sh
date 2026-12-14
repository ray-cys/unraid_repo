#!/bin/bash
set -uo pipefail
dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$dir/../user_script/host_health_watchdog.sh"
tmp=$(mktemp -d) || exit 1
trap 'rm -r -- "$tmp"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
expect() { jq -e "$1" <<< "$2" >/dev/null || fail "$1"; }

# Exercise the actual chronological filter, not a paraphrase of its regex.
STATE_DIR="$tmp"
syslog_record_incidents() { return 0; }
syslog_reconcile_expected_incidents() { return 0; }
printf '%s\n' 'Dec 14 10:00:00 host kernel: nvme nvme0: I/O 19 QID 1 timeout, aborting' >"$tmp/chunk"
filter_matching_errors "$tmp/chunk" "$tmp/matches" || fail 'first timeout scan'
[[ ! -s "$tmp/matches" ]] || fail 'a lone timeout must not email'
commit_incident_delivery || fail 'first observation commit'
filter_matching_errors "$tmp/chunk" "$tmp/matches" || fail 'replayed timeout'
[[ ! -s "$tmp/matches" ]] || fail 'replayed timeout must not count twice'
printf '%s\n' \
    'Dec 14 10:05:00 host kernel: nvme nvme0: I/O 20 QID 1 timeout, aborting' \
    'Dec 14 10:05:01 host kernel: nvme nvme0: resetting controller' \
    'Dec 14 10:05:02 host kernel: nvme nvme1: I/O 17 QID 1 timeout, aborting' >"$tmp/chunk"
filter_matching_errors "$tmp/chunk" "$tmp/matches" || fail 'repeat timeout scan'
[[ $(wc -l <"$tmp/matches" | tr -d ' ') == 1 && $(<"$tmp/matches") == *'nvme0:'* ]] || fail 'one warning per controller'
commit_incident_delivery || fail 'warning commit'
printf '%s\n' 'Dec 14 10:06:00 host kernel: nvme nvme0: controller is down; will reset' >"$tmp/chunk"
filter_matching_errors "$tmp/chunk" "$tmp/matches" || fail 'controller failure scan'
[[ -s "$tmp/matches" && $(syslog_incident_severity "$(<"$tmp/matches")") == CRITICAL ]] || fail 'controller down escalates'
filter_matching_errors "$tmp/chunk" "$tmp/matches" || fail 'failed delivery retry'
[[ -s "$tmp/matches" ]] || fail 'uncommitted delivery must retry'
commit_incident_delivery || fail 'critical commit'
filter_matching_errors "$tmp/chunk" "$tmp/matches" || fail 'successful delivery replay'
[[ ! -s "$tmp/matches" ]] || fail 'critical replay must deduplicate'
printf '%s\n' 'Dec 14 10:07:00 host kernel: nvme nvme2: pci function 0000:04:00.0' >"$tmp/chunk"
filter_matching_errors "$tmp/chunk" "$tmp/matches" || fail 'ordinary NVMe boot line'
[[ ! -s "$tmp/matches" ]] || fail 'enumeration must not alert'

HH_BOOT=boot1 HH_NOW=1797250000 HH_STATE='{"conditions":{}}'
platform='{"board":"A","bios":"1","cpu":"A","ramKiB":32000000,"dimms":"old"}'
slots='{"cache":{"device":"nvme0n1","id":"disk-a"}}'
HH_STATE=$(hh_inventory_update "$platform" "$slots") || fail 'initial inventory'
expect '.hardware.pending==[]' "$HH_STATE"
HH_STATE=$(hh_inventory_update '{}' '{"cache":{"device":"nvme2n1","id":"disk-a"}}') || fail 'renumber'
expect '.hardware.pending==[] and .hardware.slots.cache.device=="nvme2n1"' "$HH_STATE"
HH_STATE=$(hh_inventory_update '{}' '{}') || fail 'unavailable inventory'
expect '.hardware.slots.cache.id=="disk-a"' "$HH_STATE"
HH_STATE=$(jq -c '.conditions={"cpu:old":{active:true},"memory:edac":{active:true}}' <<<"$HH_STATE")
HH_STATE=$(hh_inventory_update '{"cpu":"B","board":"B","bios":"2","ramKiB":64000000,"dimms":"new"}' \
    '{"cache":{"device":"nvme2n1","id":"disk-b"}}') || fail 'hardware replacement'
expect '(.hardware.pending|length)==2 and (.hardware.pending[0]|contains("DIMM inventory")) and .hardware.replaced.cache.id=="disk-b" and (.conditions|has("cpu:old")|not) and .conditions["memory:edac"].active' "$HH_STATE"

HH_DISKS_INI="$tmp/disks.ini"
printf '%s\n' '["cache"]' 'type="Cache"' 'status="DISK_OK"' 'device="nvme0n1"' 'id="Model_123"' \
    '["disk1"]' 'type="Data"' 'status="DISK_OK"' 'device="sda"' 'id="Model_456"' >"$HH_DISKS_INI"
HH_STATE='{"conditions":{},"hardware":{"platformBoot":"boot1"}}'
hh_inventory started || fail 'first inventory observation'
expect '.hardware.slots==null' "$HH_STATE"
hh_inventory started || fail 'second inventory observation'
expect '(.hardware.slots|length)==2' "$HH_STATE"
hh_inventory stopped || fail 'stopped array'
expect '(.hardware.slots|length)==2 and .hardware.pending==[]' "$HH_STATE"

HH_OBSERVATIONS='[]'
HH_STATE='{"hardware":{"slots":{"cache":{"device":"nvme0n1","id":"b"}},"slotCandidate":{"cache":{"device":"nvme0n1","id":"b"}},"replaced":{"cache":{"id":"b","at":1000}}}}'
HH_NOW=200000
HC_DAILY_SNAPSHOT='{"schedule":"enabled","coverage":{"devices":[]}}'
hh_replacement_coverage || fail 'missing replacement SMART sample'
expect '.[0].severity=="warning"' "$HH_OBSERVATIONS"
HC_DAILY_SNAPSHOT='{"schedule":"enabled","coverage":{"devices":[{"slot":"cache","device":"/dev/nvme0n1","identitySource":"wwn","lastSuccessfulReadEpoch":1200}]}}'
HH_OBSERVATIONS='[]'
hh_replacement_coverage || fail 'fresh replacement SMART sample'
expect '.[0].severity=="ok"' "$HH_OBSERVATIONS"

HH_SYS_ROOT="$tmp/sys"
HH_OBSERVATIONS='[]' HH_STATE='{}'
hh_memory_reliability || fail 'unavailable EDAC'
expect '.[0].severity=="unsupported"' "$HH_OBSERVATIONS"
edac="$HH_SYS_ROOT/devices/system/edac/mc/mc0"
mkdir -p "$edac"
printf '0\n' >"$edac/ce_count"; printf '1\n' >"$edac/ue_count"
HH_OBSERVATIONS='[]'
hh_memory_reliability || fail 'EDAC error scan'
expect '.[0].severity=="critical"' "$HH_OBSERVATIONS"
printf '0\n' >"$edac/ue_count"
HH_OBSERVATIONS='[]' HH_STATE='{"conditions":{"memory:edac":{"active":true}}}'
hh_memory_reliability || fail 'EDAC after counter reset'
expect '.[0].severity=="unknown"' "$HH_OBSERVATIONS"
printf 'PASS: NVMe filtering, retry and deduplication; platform and storage replacement; SMART coverage; EDAC.\n'

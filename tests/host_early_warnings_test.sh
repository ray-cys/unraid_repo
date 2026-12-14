#!/bin/bash
set -uo pipefail
dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

(
    source "$dir/../user_script/host_health_watchdog.sh"
    HH_STATE='{"conditions":{},"baselines":{"network":{}}}'
    HH_NOW=10000
    for stamp in 10000 10000 10300 10600; do
        HH_NOW=$stamp
        HH_OBSERVATIONS='[]'
        hh_observe disk-temperature:test warning 'Near limit' 'Within 5 C' 1 "$stamp" || exit 1
        hh_lifecycle || exit 1
        if (( stamp<10600 )); then
            jq -e '.conditions["disk-temperature:test"].active==false' <<<"$HH_STATE" >/dev/null || exit 1
        fi
    done
    jq -e '.conditions["disk-temperature:test"]|.bad==3 and .pending=="RAISED"' <<<"$HH_STATE" >/dev/null || exit 1
    for stamp in 10900 10900 11200; do
        HH_NOW=$stamp
        HH_OBSERVATIONS='[]'
        hh_observe disk-temperature:test ok 'Cooled' 'Below the recovery threshold' 1 "$stamp" || exit 1
        hh_lifecycle || exit 1
        if (( stamp<11200 )); then
            jq -e '.conditions["disk-temperature:test"].active==true' <<<"$HH_STATE" >/dev/null || exit 1
        fi
    done
    jq -e '.conditions["disk-temperature:test"]|.active==false and .pending=="RECOVERED"' <<<"$HH_STATE" >/dev/null || exit 1
    HH_NOW=11500
    HH_OBSERVATIONS='[]'
    hh_observe disk-temperature:test critical 'Overheating' 'Critical limit reached' 1 11500 || exit 1
    hh_lifecycle || exit 1
    jq -e '.conditions["disk-temperature:test"]|.active==true and .severity=="critical"' <<<"$HH_STATE" >/dev/null
) || { printf 'FAIL: fresh heat warnings and recovery\n' >&2; exit 1; }

(
    source "$dir/../user_script/host_health_monitor.sh"
    nvme_spare_near_limit 15 10 && ! nvme_spare_near_limit 16 10 &&
        ! nvme_spare_near_limit 9 10 && ! nvme_spare_near_limit 08 10 &&
        ! nvme_spare_near_limit 5 '' || exit 1
    log() { :; }
    record_alert() { printf '%s %s\n' "$1" "$2"; }
    SMART_STATE=([/dev/nvme0n1]=OK)
    PREV_ATTR=(['/dev/nvme0n1|nvme_percent_used']=18)
    CUR_ATTR=(['/dev/nvme0n1|nvme_percent_used']=2)
    FRESH_SMART=()
    [[ -z "$(detect_counter_resets)" ]] || exit 1
    FRESH_SMART=([/dev/nvme0n1]=1)
    [[ "$(detect_counter_resets)" == 'warning Firmware Reset' ]] || exit 1

    # The production link collector uses GNU date on Unraid.
    if date -d yesterday '+%F' >/dev/null 2>&1; then
        tmp=$(mktemp -d) || exit 1
        trap 'rm -r -- "$tmp"' EXIT
        SATA_LINK_HISTORY_FILE="$tmp/links"
        RUN_EPOCH=$(date +%s)
        today=$(date '+%F'); yesterday=$(date -d yesterday '+%F')
        printf '%s disk-id max=6.0 current=3.0\n' "$yesterday" "$today" >"$SATA_LINK_HISTORY_FILE"
        DEVICE_PATH_BY_ID=([disk-id]=/dev/sda)
        FRESH_SMART=([/dev/sda]=1)
        CUR_ATTR=(['/dev/sda|sata_link_current']=3.0 ['/dev/sda|sata_link_max']=6.0)
        [[ "$(analyze_sata_link_trends)" == 'warning SATA Link Instability' ]] || exit 1
        CUR_ATTR['/dev/sda|sata_link_current']=6.0
        [[ -z "$(analyze_sata_link_trends)" ]] || exit 1
    fi
) || { printf 'FAIL: early spare limit or fresh wear regression\n' >&2; exit 1; }

printf 'PASS: distinct heat samples and recovery; immediate critical heat; spare margin, verified wear regression, and SATA downshift.\n'

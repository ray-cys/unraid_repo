#!/bin/bash
# Isolated native metadata fixture: no disk wakes, mail or Mover actions.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/user_script/host_health_watchdog.sh"
work=$(mktemp -d);trap 'rm -rf "$work"' EXIT
HH_DISKS_INI="$work/disks.ini";HH_SYS_ROOT="$work/sys"
HH_NOW=10000;fixture_stamp=$HH_NOW;mover_active=true
stat(){ if [[ "$*" == "-c %Y $HH_DISKS_INI" ]];then echo "$fixture_stamp";else command stat "$@";fi; }
pgrep(){ [[ "$mover_active" == true ]]; }
hc_device_label(){ echo 'data NVMe'; }
reset(){ HH_STATE='{"conditions":{},"baselines":{"network":{}}}';HH_OBSERVATIONS='[]'; }
observe(){
 local temp=$1 advance=${2:-300};HH_NOW=$((HH_NOW+advance));fixture_stamp=$HH_NOW
 printf '["data"]\ndevice="nvme0n1"\nid="fixture-drive"\ntemp="%s"\n' "$temp" > "$HH_DISKS_INI"
 HH_OBSERVATIONS='[]';hc_disk_temperatures;hh_lifecycle
}
assert(){ jq -e "$1" <<< "$HH_STATE" >/dev/null || { echo "FAIL: $2" >&2;exit 1; }; }
reset
for n in 1 2 3 4;do observe 66;done
assert 'all(.conditions[];.active==false and (.pending//"")=="")' 'Early advisory must stay silent during Mover'
observe 70
observe 71
assert 'all(.conditions[];.active==false)' 'Warning waits for ten sustained minutes'
observe 70
assert 'any(.conditions[];.active and .pending=="RAISED" and .peakTemperature==71)' 'Sustained warning retains peak'
[[ "$HH_PENDING_BODY" == *'Mover=active'* && "$HH_PENDING_BODY" == *'Peak=71C'* ]] || exit 1
HH_STATE=$(jq --argjson now "$HH_NOW" '.conditions[]|=. + {pending:"",notifiedAt:$now}' <<< "$HH_STATE")
observe 65
# Same native metadata timestamp must not advance cooldown.
HH_OBSERVATIONS='[]';hc_disk_temperatures;hh_lifecycle
assert 'any(.conditions[];.good==1 and .active)' 'Duplicate reading cannot prove cooling'
observe '*'
assert 'any(.conditions[];.active and .good==0)' 'Sleeping reading cannot resolve or continue cooldown'
mover_active=false
for n in 1 2 3;do observe 65;done
assert 'any(.conditions[];.active)' 'Recovery needs fifteen minutes and four cool observations'
observe 66
assert 'any(.conditions[];.active and .good==0 and (.pending//"")=="")' 'Hysteresis resets partial cooldown without another email'
for n in 1 2 3 4;do observe 65;done
assert 'any(.conditions[];(.active|not) and .pending=="RECOVERED")' 'Sustained cooldown resolves delivered incident once'
reset;mover_active=true;observe 80
assert 'any(.conditions[];.active and .severity=="critical" and .pending=="RAISED")' 'Critical remains immediate during Mover'
reset;observe 66
id=$(jq -r '.conditions|keys[0]' <<< "$HH_STATE")
HH_STATE=$(jq --arg id "$id" '.conditions[$id]+={active:true,severity:"warning",pending:"",notifiedAt:1}|del(.conditions[$id].thermalPolicy)' <<< "$HH_STATE")
observe 66
assert 'any(.conditions[];(.active|not) and .pending=="" and .policyReconciledAt>0)' 'Old advisory retires silently without false recovery'
# An undelivered new incident must not reuse an older episode's mail timestamp.
reset;observe 80
HH_STATE=$(jq '.conditions[]|=. + {pending:"",notifiedAt:1}' <<< "$HH_STATE")
for n in 1 2 3 4;do observe 65;done
assert 'all(.conditions[];(.active|not) and .pending=="")' 'No recovery email for an incident never delivered'
reset;observe 70 1;observe 70 1;observe 70 1
assert 'all(.conditions[];.active==false)' 'Rapid observations cannot bypass ten-minute duration'
echo 'PASS: log-only warmth, sustained heat/cooldown, distinct metadata, immediate critical heat, Mover context and old-advisory reconciliation'

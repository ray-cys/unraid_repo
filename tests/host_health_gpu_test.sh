#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/tools/host_health_coordination.sh"
source "$repo/tools/host_health_probes.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
HH_SYS_ROOT=$f/sys;HH_DEV_ROOT=$f/dev;HH_STATE='{"conditions":{}}';HH_OBSERVATIONS='[]'
d=$HH_SYS_ROOT/bus/pci/devices/0000:00:02.0
mkdir -p "$d/drm/renderD128" "$HH_DEV_ROOT/dri" "$f/drivers/i915"
printf '0x030000\n' >"$d/class";printf '0x8086\n' >"$d/vendor";ln -s "$f/drivers/i915" "$d/driver"
# A native character device alias is enough; no GPU operation is performed.
ln -s /dev/null "$HH_DEV_ROOT/dri/renderD128"
hh_gpu
jq -e 'any(.[];.id=="gpu:0000:00:02.0" and .severity=="ok") and any(.[];.id=="gpu:temperature:coverage" and .severity=="unsupported")' <<<"$HH_OBSERVATIONS" >/dev/null
rm "$HH_DEV_ROOT/dri/renderD128";HH_OBSERVATIONS='[]';hh_gpu
jq -e 'any(.[];.id=="gpu:0000:00:02.0" and .severity=="warning")' <<<"$HH_OBSERVATIONS" >/dev/null
rm "$d/driver";HH_OBSERVATIONS='[]';hh_gpu
jq -e 'any(.[];.title=="GPU driver unavailable")' <<<"$HH_OBSERVATIONS" >/dev/null
HH_STATE='{"conditions":{"gpu:0000:00:03.0":{"active":true}}}';HH_OBSERVATIONS='[]';hh_gpu
jq -e 'any(.[];.id=="gpu:0000:00:03.0" and .severity=="warning")' <<<"$HH_OBSERVATIONS" >/dev/null
ln -s "$f/drivers/vfio-pci" "$d/driver";HH_OBSERVATIONS='[]';hh_gpu
jq -e 'any(.[];.id=="gpu:0000:00:02.0" and .severity=="unsupported")' <<<"$HH_OBSERVATIONS" >/dev/null
s=$HH_SYS_ROOT/class/hwmon/hwmon1;mkdir -p "$s";printf 'i915\n' >"$s/name";printf '100000\n' >"$s/temp1_input";printf '90000\n' >"$s/temp1_max";printf '99000\n' >"$s/temp1_crit";printf 'GPU\n' >"$s/temp1_label"
HH_OBSERVATIONS='[]';hh_gpu
jq -e 'any(.[];.title=="GPU temperature" and .severity=="critical")' <<<"$HH_OBSERVATIONS" >/dev/null
source "$repo/user_script/host_health_watchdog.sh"
[[ $(syslog_incident_severity 'kernel: i915 0000:00:02.0: GPU HANG: ecode') == CRITICAL ]]
[[ $(syslog_incident_severity 'kernel: i915: GPU reset failed') == CRITICAL ]]
printf 'Native GPU discovery, missing render/driver, missing adapter, VM delegation, sensor limits and critical hang/reset classification passed\n'

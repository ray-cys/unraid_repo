#!/bin/bash
# Isolated telemetry fixtures: no application/host configuration changes.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/media_integrity_audit.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
INTEGRITY_HOST_HEALTH_RECEIPT=$f/health.json
cat(){ if [[ "$1" == /proc/sys/kernel/random/boot_id ]];then printf fixture-boot;else command cat "$@";fi; }
health(){ jq -n --argjson now "$(date +%s)" --arg severity "$1" --arg id "$2" '{schema:1,bootId:"fixture-boot",observedAt:$now,observations:[{id:"memory",severity:"ok"},{id:"mount:/mnt/user",severity:"ok"},{id:"monitor:disk-state",severity:"ok"},{id:"gpu:coverage",severity:"ok"},{id:$id,severity:$severity}]}' >"$INTEGRITY_HOST_HEALTH_RECEIPT"; }
health ok gpu:device;recovery_host_health_ready
health unsupported gpu:temperature:coverage;recovery_host_health_ready
health warning gpu:device;if recovery_host_health_ready;then exit 1;fi
health critical memory;if recovery_host_health_ready;then exit 1;fi
health critical btrfs:/mnt/cache;if recovery_host_health_ready;then exit 1;fi
health critical network:link;recovery_host_health_ready # unrelated to decoder proof
health ok gpu:device;jq '.observedAt-=901' "$INTEGRITY_HOST_HEALTH_RECEIPT" >"$f/next";mv "$f/next" "$INTEGRITY_HOST_HEALTH_RECEIPT"
if recovery_host_health_ready;then exit 1;fi
printf 'Fresh-boot health proof, storage/memory/GPU fault veto and unsupported/unrelated observation allowances passed\n'

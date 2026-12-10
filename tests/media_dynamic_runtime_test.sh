#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd);source "$repo/tools/media_dynamic_runtime.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
md_query(){ printf '{"schema":1,"roles":{"bazarr":[{"container":"renamed","id":"abc"}],"sonarr":[]}}'; }
docker(){ printf abc; };timeout(){ shift;"$@"; };md_role bazarr WORKER;[[ "$WORKER" == renamed ]];if md_role sonarr APP;then exit 1;fi
MEDIA_DYNAMIC_RECEIPT="$f/policy.json";now=$(date +%s)
jq -n --argjson now "$now" '{schema:1,valid:true,observedAt:$now,validUntil:($now+900),protectedSlots:[{name:"backup_cache_appdata",at:($now+600)}]}' >"$MEDIA_DYNAMIC_RECEIPT"
md_budget 7200 media_integrity_audit;((MD_WORK_SECONDS<=480 && MD_WORK_SECONDS>=470));[[ "$MD_BUDGET_REASON" == *'capped'* ]]
md_budget 7200 backup_cache_appdata;[[ "$MD_WORK_SECONDS" == 7200 ]]
jq '.validUntil=1' "$MEDIA_DYNAMIC_RECEIPT" >"$f/old";mv "$f/old" "$MEDIA_DYNAMIC_RECEIPT";md_budget 7200 media_integrity_audit;[[ "$MD_WORK_SECONDS" == 7200 ]]
printf 'Per-invocation role cache, fresh maintenance horizon, owner exclusion and stale-evidence fallback passed\n'

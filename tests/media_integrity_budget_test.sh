#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/tools/media_action_budget.sh"
fixture=$(mktemp -d);trap 'rm -rf "$fixture"' EXIT
USR_OPS_SHARED_BUDGET_ACTIVE=true;MEDIA_ACTION_BUDGET_ROOT=$fixture;MEDIA_ACTION_BUDGET_LOCK=$fixture/lock;STATE_EXPORT_LOCK=$fixture/export
MEDIA_INTEGRITY_RECOVERY_FILE=$fixture/no-journal
OPS_SCRIPT_ID=media_integrity_audit;MEDIA_AUTOMATION_RUN_ID=repair-one
for i in 1 2 3 4;do usr_ops_arr_reserve "integrity:$i" Radarr "$i";done
if usr_ops_arr_reserve integrity:5 Radarr 5;then exit 1;fi
for batch in two three;do MEDIA_AUTOMATION_RUN_ID=repair-$batch;for i in 1 2 3 4;do usr_ops_arr_reserve "integrity:$batch:$i" Sonarr "$i";done;done
MEDIA_AUTOMATION_RUN_ID=repair-four
if usr_ops_arr_reserve integrity:13 Radarr 13;then exit 1;fi
OPS_SCRIPT_ID=media_health_monitor;MEDIA_AUTOMATION_RUN_ID=ordinary-one
usr_ops_arr_reserve ordinary:1 Radarr 1;usr_ops_arr_reserve ordinary:2 Radarr 2
if usr_ops_arr_reserve ordinary:3 Radarr 3;then exit 1;fi
MEDIA_AUTOMATION_RUN_ID=ordinary-two
usr_ops_arr_reserve ordinary:3 Radarr 3;usr_ops_arr_reserve ordinary:4 Radarr 4
MEDIA_AUTOMATION_RUN_ID=ordinary-three
if usr_ops_arr_reserve ordinary:5 Radarr 5;then exit 1;fi
jq -e '.actions|length==16' "$fixture/action-budget.json" >/dev/null
printf 'Independent repair 4/run 12/day and ordinary 2/run 4/day lanes, durable cap and isolation passed\n'

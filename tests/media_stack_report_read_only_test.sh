#!/usr/bin/env bash
# Normal/report-only modes must never inspect capabilities or edit app config.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d /tmp/metadata-read-only.XXXXXX)
trap 'rm -rf -- "$fixture"' EXIT
export repo fixture
for mode in normal weekly;do
export mode
bash <<'FIXTURE'
set -euo pipefail
source "$repo/user_script/media_stack_report.sh"
STATE_DIR="$fixture/$mode";STATUS_DIR="$fixture/status-$mode";mkdir -p "$STATE_DIR" "$STATUS_DIR"
STATE_EXPORT_LOCK="$fixture/export.lock";ARR_BACKUP_GATE="$fixture/appdata.lock"
mountpoint(){ return 0; }
appdata_backup_deferred(){ return 1; }
app_update_requested(){ return 1; }
weekly_media_report(){ [[ "$1" == false ]];printf checked >"$STATE_DIR/report-called"; }
docker(){ printf 'Unexpected app access\n' >&2;touch "$STATE_DIR/unexpected-docker";return 99; }
if [[ "$mode" == normal ]];then main;else main --weekly-report;fi
trap - EXIT
stack_report_finish 0
[[ -f "$STATE_DIR/report-called" && ! -e "$STATE_DIR/unexpected-docker" && ! -e "$STATE_DIR/state.json" ]]
jq -e '.status=="OK" and .phase=="weekly-report" and .weeklyReportStatus=="OK" and (.summary|contains("Weekly operational report"))' "$STATUS_DIR/media_stack_report.json" >/dev/null
FIXTURE
done
if grep -Eq 'kometa_output_lock|NATIVE_RECONCILIATION|KOMETA_CONFIG_ROOT|safe_dump|STACK_REPORT_PHASE=reconciliation|output\.lock' "$repo/user_script/media_stack_report.sh";then
    echo 'Obsolete configuration writer remains' >&2;exit 1
fi
printf 'Default/weekly modes are report-only; no producer capability requirement, configuration writer or reconciliation state remains\n'

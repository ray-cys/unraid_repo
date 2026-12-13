#!/bin/bash
# Isolated release-proof, archive read-back and history-cache fixtures.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
f=$(mktemp -d /tmp/audit-followups.XXXXXX);trap 'rm -rf "$f"' EXIT
(
 source "$repo/tools/production_validation.sh"
 STATE_DIR="$f/audit";STATUS_DIR="$f/status";NOW=2000;mkdir -p "$STATE_DIR/receipts" "$STATUS_DIR/execution"
 printf '{"scripts":{"media_cleanup":{"version":"1.2.3","reviewedAt":1000,"executionEvidenceVersioned":true},"retired":{"version":"1.0.0"}}}' >"$STATUS_DIR/deployments.json"
 audit_script_active(){ [[ "$1" != retired ]]; };ACTIONS=();finding(){ echo "unexpected finding: $*";return 1; }
 audit_production_validation
 jq -e '.checks.media_cleanup.status=="WAITING_PRODUCTION_RUN" and .checks.media_cleanup.enrolledAt==1000 and .checks.retired==null' "$STATE_DIR/receipts/production-validation.json" >/dev/null
 printf '{"schema":1,"name":"media_cleanup","scriptVersion":"1.2.2","startedAt":1100,"finishedAt":1200,"executionStatus":"COMPLETED","lastExitCode":0}' >"$STATUS_DIR/execution/media_cleanup.json"
 audit_production_validation
 jq -e '.checks.media_cleanup.status=="WAITING_PRODUCTION_RUN"' "$STATE_DIR/receipts/production-validation.json" >/dev/null
 jq '.scriptVersion="1.2.3"' "$STATUS_DIR/execution/media_cleanup.json" >"$f/next";mv "$f/next" "$STATUS_DIR/execution/media_cleanup.json"
 audit_production_validation
 jq -e '.checks.media_cleanup.status=="PASSED"' "$STATE_DIR/receipts/production-validation.json" >/dev/null
)
(
 source "$repo/user_script/ram_logs_watchdog.sh"
 STATE_DIR="$f/ram";mkdir -p "$STATE_DIR";dir="$f/archive";mkdir -p "$dir"
 archive_generation_valid(){ [[ "$1" == "$dir" ]]; }
 printf test >"$dir/manifest.json";printf payload | gzip >"$dir/payload.tar.gz"
 (cd "$dir";sha256sum payload.tar.gz manifest.json >SHA256SUMS)
 verify_retained_ramlog_payload "$dir"
 [[ -f "$STATE_DIR/retained-verification.json" ]]
 rm "$STATE_DIR/retained-verification.json";printf corrupt >>"$dir/payload.tar.gz"
 if verify_retained_ramlog_payload "$dir";then echo 'Corrupt archive incorrectly passed';exit 1;fi
 [[ "$ARCHIVE_LAST_ERROR" == *checksum* && -f "$dir/payload.tar.gz" ]]
)
# Source only the exact wrapper; never run an embedded native cleanup workflow.
awk '/^fetch_arr_history_for_download\(\) \{/{on=1} /^fetch_arr_history_for_download_uncached\(\) \{/{exit} on{print}' "$repo/user_script/media_cleanup.sh" >"$f/cache.sh"
(
 source "$f/cache.sh";TMP_DIR="$f";calls=0
 fetch_arr_history_for_download_uncached(){ calls=$((calls+1));printf '{"records":[],"totalRecords":0}' >"$3"; }
 fetch_arr_history_for_download Sonarr one "$f/history.json"
 fetch_arr_history_for_download Sonarr one "$f/history.json"
 [[ "$calls" == 1 ]]
 fetch_arr_history_for_download Radarr one "$f/history.json"
 [[ "$calls" == 2 ]]
 fetch_arr_history_for_download_uncached(){ return 1; }
 if fetch_arr_history_for_download Sonarr new "$f/history.json";then exit 1;fi
)
echo 'Dynamic release enrollment, exact version proof, preserved corrupt archives and bounded history-cache fixtures passed'
(
 source "$repo/user_script/backup_cache_appdata.sh"
 TEMP_DIR="$f/profile-work";LOG_DIR="$f/profile";mkdir -p "$TEMP_DIR" "$LOG_DIR/receipts"
 APP_ARCHIVE_BYTES=([plex-media-server]=1000);APP_COMPRESSION_SECONDS=([plex-media-server]=60);APP_VERIFICATION_SECONDS=([plex-media-server]=5);APP_COMPRESSION_PROFILE=([plex-media-server]='compressor CPU=0.93 core(s); engine=gzip')
 publish_appdata_profile
 jq -e '.apps[0].app=="plex-media-server" and .apps[0].compressionSeconds==60 and .apps[0].verificationSeconds==5' "$LOG_DIR/receipts/performance-latest.json" >/dev/null
)
(
 source "$repo/user_script/backup_restore_drill.sh"
 STATUS_DIR="$f/drill";FINAL_DIR="$f/no-payload";SQLITE_DETAILS_FILE='';CHECKED_NAMES=(plex-media-server pihole);DATABASES_PASSED=7;FLASH_ARCHIVE_FILES=10;FLASH_CHECKSUM_STATUS=VERIFIED
 write_receipt OK fixture
 jq -e '.restoreCoverage.applications==["plex-media-server","pihole"] and .restoreCoverage.bootFiles==10 and .databases.passed==7' "$STATUS_DIR/backup_restore_drill.json" >/dev/null
)
echo 'Measured appdata profiles and structured restore coverage passed'
(
 source "$repo/tools/operations_contract.sh"
 USR_OPS_EXECUTION_ROOT="$f/execution-versions";USR_OPS_VAULT_MOUNT="$f/not-mounted"
 OPS_SCRIPT_ID=media_cleanup;MC_VERSION=1.29.1;SCRIPT_VERSION=2.18.1
 usr_ops_execution_record start "$(date +%s)" "$$"
 jq -e '.scriptVersion=="1.29.1"' "$USR_OPS_EXECUTION_ROOT/media_cleanup.json" >/dev/null
 OPS_SCRIPT_ID=media_plex_dbrepair;unset SCRIPT_VERSION;VERSION=3.9.1
 usr_ops_execution_record start "$(date +%s)" "$$"
 jq -e '.scriptVersion=="3.9.1"' "$USR_OPS_EXECUTION_ROOT/media_plex_dbrepair.json" >/dev/null
)
echo 'Wrapper/module version identities remain distinct in execution receipts'
(
 source "$repo/user_script/backup_health_audit.sh"
 STATUS_DIR="$f/external-status";USER_SCRIPTS_PHYSICAL_ROOT="$f/external-scripts";USR_OPS_EXECUTION_ROOT="$f/external-execution"
 mkdir -p "$STATUS_DIR" "$USER_SCRIPTS_PHYSICAL_ROOT/addon" "$USER_SCRIPTS_PHYSICAL_ROOT/core"
 printf '#!/bin/bash\nexit 0\n' >"$USER_SCRIPTS_PHYSICAL_ROOT/addon/script"
 cp "$USER_SCRIPTS_PHYSICAL_ROOT/addon/script" "$USER_SCRIPTS_PHYSICAL_ROOT/core/script"
 printf '{"scripts":{"core":{"executionEvidenceVersioned":true}}}' >"$STATUS_DIR/deployments.json"
 if audit_execution_contract_expected addon addon;then echo 'External job incorrectly enrolled in core receipt cadence';exit 1;fi
 audit_execution_contract_expected core core
)
echo 'External jobs without shared receipts are delegated; reviewed core contracts remain strict'

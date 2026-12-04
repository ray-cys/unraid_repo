#!/usr/bin/env bash
# Small native manifests and synthetic receipts; no backup or media actions.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/backup_health_audit.sh"
f=$(mktemp -d /tmp/production-validation.XXXXXX);f=$(realpath "$f");trap 'rm -rf -- "$f"' EXIT
STATE_DIR="$f/audit";STATUS_DIR="$f/status";mkdir -p "$STATE_DIR/receipts" "$STATUS_DIR" "$f/backups"
audit_validation_backup_busy(){ [[ "${fixture_backup_busy:-false}" == true ]]; }
NOW=1000;audit_script_active(){ return 0; };FINDINGS=();ACTIONS=()
printf '{"scripts":{"backup_cache_appdata":{"version":"3.16.4"},"media_integrity_audit":{"version":"4.2.4"}}}' >"$STATUS_DIR/deployments.json"
validation="$STATE_DIR/receipts/production-validation.json"
audit_production_validation
jq -e 'all(.checks[];.status=="WAITING_PRODUCTION_RUN")' "$validation" >/dev/null
[[ ${#FINDINGS[@]} == 0 ]]
make_generation(){ mkdir -p "$f/backups/$1";printf '# script_version=3.16.4\nfixture\n' >"$f/backups/$1/backup_manifest.tsv";(cd "$f/backups/$1";sha256sum backup_manifest.tsv >backup_manifest.tsv.sha256); }
make_generation backup_20261205_053800
NOW=1100
jq -n --arg root "$f/backups" --arg artifact "$f/backups/backup_20261205_053800" '{schema:1,producers:{backup_cache_appdata:{verified:true,observedAt:1100,root:$root,artifact:$artifact}}}' >"$STATUS_DIR/producer-paths.json"
fixture_backup_busy=true;FINDINGS=();audit_production_validation
jq -e '.checks.backup_cache_appdata.status=="DEFERRED"' "$validation" >/dev/null
[[ ${#FINDINGS[@]} == 0 ]]
fixture_backup_busy=false
audit_production_validation
jq -e '.checks.backup_cache_appdata.status=="ATTENTION"' "$validation" >/dev/null
make_generation backup_20261203_053800
FINDINGS=();audit_production_validation
jq -e '.checks.backup_cache_appdata.status=="PASSED"' "$validation" >/dev/null
[[ ${#FINDINGS[@]} == 0 ]]
printf damaged >>"$f/backups/backup_20261203_053800/backup_manifest.tsv"
audit_production_validation
jq -e '.checks.backup_cache_appdata.status=="ATTENTION"' "$validation" >/dev/null
make_generation backup_20261203_053800
receipt="$STATUS_DIR/media_integrity_audit.json"
scan(){ jq -n --arg version "$1" --argjson budget "$2" --argjson ranges "$3" --arg status "$4" '{schema:1,scriptVersion:$version,epoch:1100,mode:"scan",status:$status,coverage:{knownFiles:10},stats:{budgetSeconds:$budget,inventoryComplete:true,sampleFilesPassed:1,sampleRangesPassed:$ranges,segmentsPassed:0}}' >"$receipt";FINDINGS=();audit_production_validation; }
scan 2.12.0 7200 1 OK
jq -e '.checks.media_integrity_audit.status=="WAITING_PRODUCTION_RUN"' "$validation" >/dev/null
scan 4.2.4 300 1 OK
jq -e '.checks.media_integrity_audit.status=="WAITING_PRODUCTION_RUN"' "$validation" >/dev/null
scan 4.2.4 7200 0 OK
jq -e '.checks.media_integrity_audit.status=="ATTENTION"' "$validation" >/dev/null
scan 4.2.4 7200 2 WARNING
jq -e '.checks.media_integrity_audit.status=="PASSED" and (.checks.media_integrity_audit.detail|contains("producer status=WARNING"))' "$validation" >/dev/null
[[ ${#FINDINGS[@]} == 0 ]]
scan 4.2.4 300 1 OK
jq -e '.checks.media_integrity_audit.status=="PASSED"' "$validation" >/dev/null
scan 4.2.4 7200 0 DEFERRED
jq -e '.checks.media_integrity_audit.status=="DEFERRED"' "$validation" >/dev/null
[[ ${#FINDINGS[@]} == 0 ]]
NOW=1200;jq '.scripts.media_integrity_audit.version="4.2.5"' "$STATUS_DIR/deployments.json" >"$f/next";mv "$f/next" "$STATUS_DIR/deployments.json"
audit_production_validation
jq -e '.checks.media_integrity_audit.status=="WAITING_PRODUCTION_RUN" and .checks.media_integrity_audit.enrolledAt==1200' "$validation" >/dev/null
printf 'Production enrollment, two valid generations, corrupt manifests, release/budget checks, real decode progress and retained validation passed\n'

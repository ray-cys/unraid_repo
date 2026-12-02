#!/bin/bash
# Local manifests/requests only; no archive payload reads, Docker, SSH or wake.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
f=$(mktemp -d /tmp/producer-discovery.XXXXXX);trap 'rm -rf -- "$f"' EXIT
f=$(realpath "$f")
source "$repo/tools/path_discovery.sh"
export PATH_DISCOVERY_REGISTRY="$f/producer-paths.json"
STATUS_DIR="$f";ISS_REQUEST_FILE="$f/iss-backup-request.json"
root="$f/backups";old="$root/backup_20261128_000000";new="$root/backup_20261201_000000"
mkdir -p "$old" "$new"
for generation in "$old" "$new";do printf '# archive_count=1\nfixture\n' >"$generation/backup_manifest.tsv";(cd "$generation" && sha256sum backup_manifest.tsv >backup_manifest.tsv.sha256);done
pd_publish_backup backup_cache_appdata "$root" "$old" appdata
digest=$(sha256sum "$new/backup_manifest.tsv"|awk '{print $1}')
jq -n --arg generation "$new" --arg digest "$digest" --argjson at "$(date +%s)" '{schema:1,generation:$generation,manifestSha256:$digest,completedAt:$at}' >"$ISS_REQUEST_FILE"
rm -rf -- "$old"
[[ $(pd_backup_root backup_cache_appdata) == "$root" ]]
# Discovery is read-only and does not rewrite producer/delivery timestamps.
jq -e --arg old "$old" '.producers.backup_cache_appdata.artifact==$old' "$PATH_DISCOVERY_REGISTRY" >/dev/null
cp "$ISS_REQUEST_FILE" "$f/request.saved"
jq '.manifestSha256=("0"*64)' "$ISS_REQUEST_FILE" >"$f/bad";mv "$f/bad" "$ISS_REQUEST_FILE"
if pd_backup_root backup_cache_appdata 2>/dev/null;then exit 1;fi
cp "$f/request.saved" "$ISS_REQUEST_FILE"
printf 'modified\n' >>"$new/backup_manifest.tsv"
if pd_backup_root backup_cache_appdata 2>/dev/null;then exit 1;fi
(cd "$new" && sha256sum backup_manifest.tsv >backup_manifest.tsv.sha256)
# A matching sidecar alone cannot replace the producer request's exact digest.
if pd_backup_root backup_cache_appdata 2>/dev/null;then exit 1;fi
# Repair is explicit producer publication; no fixed backup path is introduced.
pd_publish_backup backup_cache_appdata "$root" "$new" appdata
[[ $(pd_backup_root backup_cache_appdata) == "$root" ]]
printf 'Retained-generation discovery uses exact completed-request proof; changed manifests/digests fail; producer records remain read-only\n'
# An unavailable appdata source must not prevent independent boot/mirror checks.
(
 source "$repo/user_script/backup_health_audit.sh"
 STATUS_DIR="$f/status";mkdir "$STATUS_DIR";APPDATA_ROOT='';FLASH_ROOT=''
 boot="$f/boot";mkdir "$boot";touch "$boot/test-boot-backup-fixture.zip" "$boot/test-boot-backup-fixture.zip.sha256"
 pd_backup_root(){ if [[ "$1" == backup_cache_appdata ]];then printf 'fixture missing generation\n' >&2;return 1;else printf '%s\n' "$boot";fi; }
 finding(){ printf '%s\n' "$*" >>"$f/findings"; }
 check_age(){ printf '%s\n' "$1" >>"$f/age-checks"; }
 audit_record_evidence(){ :; }
 audit_backups
 grep -q 'Appdata backup path unverified: fixture missing generation' "$f/findings"
 grep -q '^Flash$' "$f/age-checks"
 grep -q 'Media mirror: structured last-success receipt missing' "$f/findings"
)
printf 'One unverified producer does not suppress independent backup evidence\n'

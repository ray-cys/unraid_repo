#!/bin/bash
# Checkpoint/manifest fixtures only; no archive, Docker or ISS operation.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d /tmp/appdata-handoff-gate.XXXXXX);trap 'rm -rf "$f"' EXIT
source "$repo/user_script/backup_cache_appdata.sh"
DEST_DIR="$f/vault";APPDATA_BACKUP_PATH="$DEST_DIR/backup_20261208_053801";mkdir -p "$APPDATA_BACKUP_PATH" "$f/state"
printf 'verified producer manifest\n' >"$APPDATA_BACKUP_PATH/backup_manifest.tsv"
ISS_REQUEST_FILE="$f/request.json";APPDATA_RECOVERY_FILE="$f/state/recovery.json";APPDATA_RECOVERY_ACTIVE=true
APPDATA_FAILED=0;APPDATA_FINALIZE_FAILED=0;RESTART_FAILED=0;CONTAINERS_NEED_RESTART=false
log(){ :; };manifest_checksum_valid(){ [[ ! -e "$f/bad-manifest" ]]; };pd_publish_backup(){ printf '%s\n' "$*" >>"$f/published"; }
jq -n --arg id "$(printf '%064d' 1)" '{schema:1,producer:"backup_cache_appdata",runId:"fixture",startedAt:1,targetAt:100,owner:{boot:"fixture",pid:1,processStart:"1"},status:"pending",containers:{app:{id:$id,initialRunning:true,role:"independent",state:"stopped",attempts:0}}}' >"$APPDATA_RECOVERY_FILE"
if publish_iss_request;then echo 'Pending recovery handed to ISS';exit 1;fi
[[ ! -e "$ISS_REQUEST_FILE" && ! -e "$f/published" ]]
jq '.status="complete"|.containers.app.state="ready"' "$APPDATA_RECOVERY_FILE" >"$f/next";mv "$f/next" "$APPDATA_RECOVERY_FILE"
publish_iss_request
jq -e --arg generation "$APPDATA_BACKUP_PATH" --arg hash "$(sha256sum "$APPDATA_BACKUP_PATH/backup_manifest.tsv"|cut -d ' ' -f1)" '.generation==$generation and .manifestSha256==$hash' "$ISS_REQUEST_FILE" >/dev/null
before=$(sha256sum "$ISS_REQUEST_FILE")
for reason in restart finalize minimum manifest;do
 RESTART_FAILED=0;APPDATA_FINALIZE_FAILED=0;MAX_BACKUPS=2;rm -f "$f/bad-manifest"
 case "$reason" in restart) RESTART_FAILED=1;;finalize) APPDATA_FINALIZE_FAILED=1;;minimum) MAX_BACKUPS=1;;manifest) touch "$f/bad-manifest";;esac
 if publish_iss_request;then echo "Invalid $reason checkpoint handed to ISS";exit 1;fi
 [[ $(sha256sum "$ISS_REQUEST_FILE") == "$before" ]]
done
printf 'ISS handoff requires completed recovery, valid manifest, finalized generation and retention minimum; failed checkpoints preserve prior request\n'

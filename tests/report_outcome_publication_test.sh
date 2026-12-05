#!/usr/bin/env bash
# Isolated publication; no notifier or application operations.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/media_stack_report.sh"
f=$(mktemp -d /tmp/outcome-publish.XXXXXX);trap 'rm -rf "$f"' EXIT
file="$f/latest.txt"
printf '[Sonarr] One episode\nFinding: Download rejected.\nAction taken: Payload retained.\nResult: Import unverified.\nNext step: Automatic retry.\nX-Api-Key: abcdefghijklmnop\n' >"$file"
touch -d '@1700000000' "$file"
usr_report_format_file "$file"
[[ $(stat -c %s "$file") -le 921600 && $(stat -c %Y "$file") == 1700000000 ]]
[[ $(stat -c %a "$file.details.json") == 600 ]]
jq -e '.schema==1 and .sourceObservedAt==1700000000 and (.text|contains("[REDACTED]")) and (.text|contains("abcdefghijklmnop")|not)' "$file.details.json" >/dev/null
jq -rj .text "$file.details.json"|sha256sum|cut -d' ' -f1 >"$f/hash"
[[ $(cat "$f/hash") == "$(jq -r .sourceSha256 "$file.details.json")" ]]
detail=$(sha256sum "$file.details.json")
usr_report_format_file "$file"
[[ "$detail" == "$(sha256sum "$file.details.json")" ]]
printf '[Radarr] Preview\nFinding: Still pending.\nResult: Unverified.\n' >"$f/input"
usr_report_format_file "$f/input" "$f/preview.txt" true
[[ ! -e "$f/preview.txt.details.json" ]]
printf '\377invalid' >"$f/invalid.txt"
before=$(sha256sum "$f/invalid.txt")
if usr_report_format_file "$f/invalid.txt";then exit 1;fi
[[ "$before" == "$(sha256sum "$f/invalid.txt")" && ! -e "$f/invalid.txt.details.json" ]]
printf 'Bounded TXT, complete redacted local detail, source fingerprint, unchanged observation time, stable repeat, read-only preview and failure preservation passed\n'

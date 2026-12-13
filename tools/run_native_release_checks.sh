#!/bin/bash
# Isolated GNU/Linux fixture checks; no live workflow invocations.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
result=${1:?Usage: run_native_release_checks.sh RECEIPT_JSON}
work=$(mktemp -d /tmp/native-release-checks.XXXXXX);trap 'rm -rf "$work"' EXIT
before=$(sha256sum "$root/user_script/versions.json"|cut -d ' ' -f1)
failed=0
while IFS= read -r name;do
 rc=0;timeout 150 bash "$root/tests/${name}_test.sh" >"$work/$name.log" 2>&1 || rc=$?
 printf '%s exit=%s\n' "$name" "$rc"
 if ((rc));then tail -n 8 "$work/$name.log";failed=1;fi
done < <(jq -r '.[]' "$root/tools/native_release_checks.json")
((failed==0)) || exit 1
[[ $(sha256sum "$root/user_script/versions.json"|cut -d ' ' -f1) == "$before" ]]
while IFS=$'\t' read -r name hash;do [[ $(sha256sum "$root/user_script/$name.sh"|cut -d ' ' -f1) == "$hash" ]] || exit 1;done < <(jq -r '.scripts|to_entries[]|[.key,.value.sha256]|@tsv' "$root/user_script/versions.json")
jq -n --slurpfile versions "$root/user_script/versions.json" --slurpfile checks "$root/tools/native_release_checks.json" --argjson now "$(date +%s)" '{schema:1,status:"PASSED",scope:"native",checkedAt:$now,checks:$checks[0],scripts:$versions[0].scripts}' >"$result"

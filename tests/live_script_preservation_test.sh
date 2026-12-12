#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
printf '#!/bin/bash\n' >"$f/live";printf '#!/bin/bash\n' >"$f/public"
for name in SONARR_URL SONARR_API_KEY RADARR_URL RADARR_API_KEY SAB_URL SAB_API_KEY;do
 printf '%s="private-%s"\n' "$name" "$name" >>"$f/live"
 printf '%s="REDACTED"\n' "$name" >>"$f/public"
done
printf 'echo old\n' >>"$f/live";printf 'echo new\n' >>"$f/public"
php -d auto_prepend_file= -d auto_append_file= "$repo/tools/prepare_live_script.php" media_health_monitor "$f/live" "$f/public" "$f/staged" >"$f/result"
jq -e '.preservedAssignments==6' "$f/result" >/dev/null
! grep -q 'private-' "$f/result"
grep -q 'echo new' "$f/staged"
! grep -q REDACTED "$f/staged"
rm "$f/staged"
sed '/^SONARR_API_KEY=/d' "$f/public" >"$f/drift"
if php -d auto_prepend_file= -d auto_append_file= "$repo/tools/prepare_live_script.php" media_health_monitor "$f/live" "$f/drift" "$f/staged" 2>"$f/error";then exit 1;fi
[[ ! -e "$f/staged" ]]
! grep -q 'private-' "$f/error"
printf 'Reviewed private-setting preservation, credential-free output and assignment-drift refusal passed\n'

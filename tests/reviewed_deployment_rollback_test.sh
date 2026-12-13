#!/bin/bash
# Fixture deployment only: no Docker, native APIs, cron, production locks/state.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
mkdir -p "$f/scripts/media_health_monitor"
live="$f/scripts/media_health_monitor/script"
printf '#!/bin/bash\n' >"$live"
for n in SONARR_URL SONARR_API_KEY RADARR_URL RADARR_API_KEY SAB_URL SAB_API_KEY;do printf '%s="fixture-private"\n' "$n" >>"$live";done
printf 'exit 0\n' >>"$live"
cp "$live" "$f/public";sed -i '/exit 0/d' "$f/public"
cat >>"$f/public" <<'CODE'
if [[ "${1:-}" == --version ]];then echo 'media_health_monitor.sh 1.0.0';exit;fi
if [[ "${1:-}" == --validate-connections && "$0" == */script && "${FAIL_POST:-0}" == 1 ]];then exit 1;fi
exit 0
CODE
printf 'User description<br>' >"$f/scripts/media_health_monitor/description"
hash=$(sha256sum "$live"|cut -d ' ' -f1)
jq -n --arg h "$hash" '{schema:1,scripts:{media_health_monitor:{sha256:$h}}}' >"$f/registry"
cp "$f/registry" "$f/before-registry";cp "$live" "$f/before-script"
export DEPLOY_FIXTURE_MODE=true
export DEPLOY_SCRIPT_ROOT="$f/scripts" DEPLOY_REGISTRY="$f/registry" DEPLOY_LOCK="$f/deploy.lock" DEPLOY_RUN_LOCK="$f/run.lock" STATE_EXPORT_LOCK="$f/export.lock" DEPLOY_ROLLBACK_ROOT="$f/rollback"
if FAIL_POST=1 bash "$repo/tools/deploy_reviewed_script.sh" media_health_monitor "$f/public" 1234567890123456789012345678901234567890 >"$f/out" 2>&1;then exit 1;fi
cmp "$live" "$f/before-script";cmp "$f/registry" "$f/before-registry"
[[ $(cat "$f/scripts/media_health_monitor/description") == 'User description<br>' ]]
FAIL_POST=0 bash "$repo/tools/deploy_reviewed_script.sh" media_health_monitor "$f/public" 1234567890123456789012345678901234567890 >"$f/out" 2>&1
jq -e '.scripts.media_health_monitor.privateSettingsPreserved==true and .scripts.media_health_monitor.version=="1.0.0" and .scripts.media_health_monitor.repoSha256!=null' "$f/registry" >/dev/null
printf 'Failed post-install proof restores previous code/registry; successful deployment preserves description/private settings passed\n'

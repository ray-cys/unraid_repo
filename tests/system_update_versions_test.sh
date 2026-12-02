#!/bin/bash
# Synthetic image/HTTP evidence only. No Docker changes, API writes or installer.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/system_update_coordinator.sh"
f=$(mktemp -d /tmp/update-version-test.XXXXXX);trap 'rm -rf -- "$f"' EXIT
STATE_FILE="$f/state";TMP_DIR="$f";STATE_EXPORT_LOCK="$f/export.lock"
mock_labels='{"org.opencontainers.image.version":"7.2.0-ls10","org.opencontainers.image.revision":"abcdef1234567890"}'
current_container=container-old;mock_native=7.2.0;calls=0
docker_cmd(){
 case "$1" in
 image) jq -nc --argjson labels "$mock_labels" '[{Id:"sha256:old-image",Config:{Labels:$labels}}]';;
 inspect) jq -nc --arg id "$current_container" '[{Id:$id,Image:"sha256:old-image",State:{Running:true}}]';;
 *) return 1;;esac
}
update_native_version(){ printf '%s' "$mock_native"; }
before=$(update_capture_version radarr container-old sha256:old-image)
jq -e '.version=="7.2.0" and .versionSource=="native-api" and .imageVersion=="7.2.0-ls10" and .revision=="abcdef1234567890"' <<<"$before" >/dev/null
mock_native='';label=$(update_capture_version unknown container-old sha256:old-image)
jq -e '.version=="7.2.0-ls10" and .versionSource=="image-label"' <<<"$label" >/dev/null
# A superseding container cannot supply native evidence for an earlier image.
current_container=container-new;mock_native=9.9.9
label=$(update_capture_version radarr container-old sha256:old-image)
jq -e '.versionSource=="image-label" and .version!="9.9.9"' <<<"$label" >/dev/null
mock_labels='{}';unknown=$(update_capture_version unknown container-old sha256:old-image)
jq -e '.version==null and .versionSource=="unavailable"' <<<"$unknown" >/dev/null
mock_labels='{"org.opencontainers.image.version":"https://host/?token=private","org.opencontainers.image.revision":"not-a-revision"}'
bad=$(update_capture_version unknown container-old sha256:old-image)
jq -e '.version==null and .revision==null' <<<"$bad" >/dev/null
# Shared formatter reports semantic versions, channel builds and digest fallbacks.
jq -n --argjson before "$before" --argjson after "$label" '{kind:"docker",previous:"sha256:11111111111111111111",candidate:"sha256:22222222222222222222",versionBefore:$before,versionAfter:$after}' >"$f/job"
text=$(jq -r "$(update_version_format_jq)"'version_transition(.)' "$f/job")
[[ "$text" == *'Version: 7.2.0 -> 7.2.0-ls10 (image)'* && "$text" == *'Build: abcdef123456 -> abcdef123456'* ]]
jq -n '{kind:"docker",previous:"sha256:11111111111111111111",candidate:"sha256:22222222222222222222"}' >"$f/job"
[[ $(jq -r "$(update_version_format_jq)"'version_transition(.)' "$f/job") == *'version unavailable [sha256:111111111111]'* ]]
jq -n '{kind:"plugin",previous:"2026.11.01",candidate:"2026.12.01"}' >"$f/job"
[[ $(jq -r "$(update_version_format_jq)"'version_transition(.)' "$f/job") == 'Version: 2026.11.01 -> 2026.12.01' ]]
# Notification context adds transitions only after final verification.
jq -n --argjson before "$before" --argjson after "$label" '{jobs:{one:{kind:"docker",name:"radarr",status:"COMPLETED",startedAt:1,verifiedAt:5,previous:"old",candidate:"new",versionBefore:$before,versionAfter:$after}}}' >"$STATE_FILE"
printf '[{"subject":"Update verified","importance":"normal","detail":"radarr: application ready","at":6}]' >"$f/notices"
annotate_notification_context "$f/notices"
jq -e '.[0].detail|contains("Version: 7.2.0 -> 7.2.0-ls10 (image)")' "$f/notices" >/dev/null
jq '.jobs.one.status="VERIFYING"' "$STATE_FILE" >"$f/next";mv "$f/next" "$STATE_FILE"
printf '[{"subject":"Startup pending","importance":"normal","detail":"radarr: waiting","at":6}]' >"$f/notices"
annotate_notification_context "$f/notices"
jq -e '.[0].detail=="radarr: waiting"' "$f/notices" >/dev/null
printf 'Native/image versions, exact image/container binding, safe unknown fallback, plugin transitions and verified-only notification context passed\n'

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
[[ "$text" == *'Image updated; application version comparison unavailable.'* && "$text" == *'Image build: 7.2.0-ls10 -> 7.2.0-ls10'* ]]
jq -n '{kind:"docker",previous:"sha256:11111111111111111111",candidate:"sha256:22222222222222222222"}' >"$f/job"
[[ $(jq -r "$(update_version_format_jq)"'version_transition(.)' "$f/job") == 'Image updated; application version comparison unavailable.' ]]
jq -n '{kind:"plugin",previous:"2026.11.01",candidate:"2026.12.01"}' >"$f/job"
[[ $(jq -r "$(update_version_format_jq)"'version_transition(.)' "$f/job") == 'Version: 2026.11.01 -> 2026.12.01' ]]
# Rendering transitions shares the existing version formatter; delivery grouping
# is covered by the notification/outcome reducer fixtures.
printf 'Native/image versions, exact image/container binding, safe unknown fallback and plugin transitions passed\n'

# Publisher-qualified rebuilds are distinct from application releases. Arbitrary
# '-ls' labels from an unknown publisher cannot establish an application version.
mock_native='';current_container=container-old
mock_labels='{"org.opencontainers.image.version":"v1.6.2-ls375","build_version":"Linuxserver.io version:- v1.6.2-ls375"}'
build=$(update_capture_version bazarr container-old sha256:old-image)
jq -e '.schema==2 and .applicationVersion=="1.6.2" and .applicationVersionSource=="linuxserver-image-label"' <<<"$build" >/dev/null
mock_labels='{"org.opencontainers.image.version":"v1.6.2-ls375"}'
unqualified=$(update_capture_version bazarr container-old sha256:old-image)
jq -e '.applicationVersion==null' <<<"$unqualified" >/dev/null
jq -nc --argjson e "$build" '{kind:"docker",previous:"old",candidate:"new",versionBefore:($e|.imageVersion="v1.6.2-ls374"),versionAfter:$e}' >"$f/job"
[[ $(jq -r "$(update_version_format_jq)"'update_classification(.)' "$f/job") == image_rebuild ]]
[[ $(jq -r "$(update_version_format_jq)"'version_transition(.)' "$f/job") == *'Image rebuild; application version unchanged: 1.6.2'* ]]
jq '.versionAfter.applicationVersion="1.6.3"' "$f/job" >"$f/change"
[[ $(jq -r "$(update_version_format_jq)"'update_classification(.)' "$f/change") == application_version_changed ]]
# Provider-specific evidence never changes acceptance or candidate digest identity.
printf 'Application release / publisher rebuild / unavailable classification passed\n'

# Release candidates and unfamiliar publisher tags must still emit one object.
current_container=container-old;mock_native=''
for tag in 5.2.0RC3-ls383 5.2.0rc3-ls383 v5.2.0-beta.2-ls384 nightly-ls385 develop;do
    mock_labels=$(jq -nc --arg tag "$tag" '{"org.opencontainers.image.version":$tag,"build_version":"Linuxserver.io version:- fixture"}')
    evidence=$(update_capture_version sabnzbd container-old sha256:old-image)
    jq -es --arg tag "$tag" 'length==1 and .[0].schema==2 and .[0].imageVersion==$tag' <<<"$evidence" >/dev/null
    case "$tag" in
        5.2.0RC3-ls383) [[ $(jq -r .applicationVersion <<<"$evidence") == 5.2.0RC3 ]];;
        nightly-ls385|develop) jq -e '.applicationVersion==null' <<<"$evidence" >/dev/null;;
    esac
done
mock_labels='{"org.opencontainers.image.version":"5.2.0RC3-ls383","build_version":123,"org.opencontainers.image.vendor":[]}'
evidence=$(update_capture_version sabnzbd container-old sha256:old-image)
jq -e '.applicationVersion==null and .schema==2' <<<"$evidence" >/dev/null
# Optional metadata is not a dispatch safety gate. Even exit-zero/no-output,
# malformed data, errors and multiple objects safely become JSON null.
(
 log(){ printf '%s\n' "$*"; }
 for raw in '' bad '{"schema":2} {"schema":2}' '{"schema":1}';do
    update_capture_version(){ printf '%s' "$raw"; }
    [[ $(update_capture_version_safe sabnzbd container-old sha256:old-image 2>/dev/null) == null ]]
 done
 update_capture_version(){ return 1; }
 [[ $(update_capture_version_safe sabnzbd container-old sha256:old-image 2>/dev/null) == null ]]
 update_capture_version(){ printf '{"schema":2,"applicationVersion":"5.2.0RC3"}'; }
 jq -e '.applicationVersion=="5.2.0RC3"' <<<"$(update_capture_version_safe sabnzbd container-old sha256:old-image)" >/dev/null
)
printf 'SAB RC labels, unknown tags, malformed vendor labels and optional metadata failure isolation passed\n'

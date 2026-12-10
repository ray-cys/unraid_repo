#!/bin/bash
# Isolated discovery admission: no library access, network, notifications or moves.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd);f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
source "$repo/user_script/media_cleanup.sh"
VERIFY_RUNTIME_DIR="$f";APP_CONTEXT=RADARR;WORK_STATE="$f/state.json";MC_ROTATING_IDS="$f/rotation";: >"$MC_ROTATING_IDS"
MC_POLICY_FINGERPRINT=policy;MC_SIDECAR_EVIDENCE=unchanged;MC_TMP="$f"
path=/mnt/user/media/movies/Example;media='["Example.mkv"]';sha=$(printf '%064d' 1);now=$(date +%s)
api=$(printf '%s\0' radarr "$path" /mnt/user/media/movies "$media" policy unchanged | sha256sum|cut -d ' ' -f1)
jq -nc --arg path "$path" --arg sha "$sha" --arg api "$api" --argjson at "$((now-100))" '{sidecarManifests:{"1":{mediaPath:$path,files:[{relativePath:"poster.jpg",size:1,sha256:$sha}]}},performance:{entities:{"1":{fingerprint:$sha,apiFingerprint:$api,fullAt:$at}}}}' >"$WORK_STATE"
mc_optional_sidecar_refresh_allowed(){ return 1; }
# Every candidate-filesystem entry point is observable; settled reuse must call none.
capture_kodi_sidecars(){ printf capture >>"$f/fs";printf '[]'; }
mc_sidecar_fingerprint(){ printf fingerprint >>"$f/fs";printf '%s\n' "$sha" >"$4"; }
find(){ printf find >>"$f/fs";return 0; }
mc_capture_sidecars radarr "$path" /mnt/user/media/movies "$media" 1 "$f/out"
[[ ! -s "$f/out" && ! -e "$f/fs" ]];grep -q '^api-skipped$' "$f/RADARR.sidecar-work"
# Optional cold rotation is deferred; the physical-capture time cannot advance.
printf '1\n' >"$MC_ROTATING_IDS"
mc_capture_sidecars radarr "$path" /mnt/user/media/movies "$media" 1 "$f/out"
[[ ! -e "$f/fs" ]];tail -1 "$f/RADARR.sidecar-hints.jsonl"|jq -e --argjson at "$((now-100))" '.value.fullAt==$at and .value.optionalRefreshPending==true' >/dev/null
# API changes do not reuse the settled hint. Optional discovery may still wait.
MC_SIDECAR_EVIDENCE=changed
mc_capture_sidecars radarr "$path" /mnt/user/media/movies "$media" 1 "$f/out"
[[ ! -e "$f/fs" ]]
mc_optional_sidecar_refresh_allowed(){ return 0; }
mc_capture_sidecars radarr "$path" /mnt/user/media/movies "$media" 1 "$f/out"
[[ -s "$f/fs" ]];rm "$f/fs"
# Pending retirement never uses the fast reuse path, even with asleep metadata.
mc_optional_sidecar_refresh_allowed(){ return 1; }
jq '.movieRetirements["1"]={startedAt:1}' "$WORK_STATE" >"$f/next";mv "$f/next" "$WORK_STATE"
mc_capture_sidecars radarr "$path" /mnt/user/media/movies "$media" 1 "$f/out"
[[ -s "$f/fs" ]];rm "$f/fs"
# Fresh saved captures can enroll without touching the original path; no new scan claimed.
jq 'del(.movieRetirements)|.performance.entities["1"].apiFingerprint=""' "$WORK_STATE" >"$f/next";mv "$f/next" "$WORK_STATE";: >"$MC_ROTATING_IDS"
mc_capture_sidecars radarr "$path" /mnt/user/media/movies "$media" 1 "$f/out"
[[ ! -e "$f/fs" ]];tail -1 "$f/RADARR.sidecar-hints.jsonl"|jq -e --argjson at "$((now-100))" '.value.fullAt==$at and (.value.apiFingerprint|length)==64' >/dev/null
printf 'Settled API reuse, cold rotation, changed-source admission, pending-proof bypass and truthful warm enrollment passed\n'
# Test real RAM-only power admission in a fresh shell; all candidate paths can be absent.
(
 source "$repo/user_script/media_cleanup.sh"
 VERIFY_RUNTIME_DIR="$f/power";mkdir "$VERIFY_RUNTIME_DIR";APP_CONTEXT=RADARR;MC_NATIVE_DISK_STATE_FILE="$f/disks.ini"
 printf '["disk1"]\nrotational="1"\nspundown="1"\nstatus="DISK_OK"\n["cache"]\nrotational="0"\nspundown="0"\nstatus="DISK_OK"\n' >"$MC_NATIVE_DISK_STATE_FILE"
 if mc_optional_sidecar_refresh_allowed /mnt/user/media/absent;then exit 1;fi
 if mc_optional_sidecar_refresh_allowed /mnt/disk1/media/absent;then exit 1;fi
 mc_optional_sidecar_refresh_allowed /mnt/cache/media/absent
 rm "$VERIFY_RUNTIME_DIR/RADARR.sidecar-power.json";sed -i 's/spundown="1"/spundown="0"/' "$MC_NATIVE_DISK_STATE_FILE"
 mc_optional_sidecar_refresh_allowed /mnt/user/media/absent
 rm "$VERIFY_RUNTIME_DIR/RADARR.sidecar-power.json";touch -d '2 minutes ago' "$MC_NATIVE_DISK_STATE_FILE"
 if mc_optional_sidecar_refresh_allowed /mnt/user/media/absent;then exit 1;fi
 if mc_optional_sidecar_refresh_allowed /mnt/unknown/media;then exit 1;fi
)
printf 'Native cached asleep/awake/NVMe, stale metadata and unknown-location admission passed\n'

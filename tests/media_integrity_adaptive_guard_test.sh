#!/bin/bash
# Synthetic host/API state only; never calls the real Docker daemon or media.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/media_integrity_audit.sh"
f=$(mktemp -d /tmp/integrity-guard.XXXXXX);trap 'rm -rf -- "$f"' EXIT
TMP_DIR=$f;LOG_FILE=$f/log;MEDIA_HOST_ROOT=$f/media;DOCKER_MAINTENANCE_DIR=$f/maintenance;mkdir -p "$MEDIA_HOST_ROOT"
mountpoint(){ return 0; };pgrep(){ return 1; }
backup=none;pressure=normal;playback=0
probe_lock(){ case "$backup:$1" in appdata:/tmp/backup_cache_appdata.lock|remote:/tmp/backup_media_remote.lock)return 1;;esac;return 0; }
timeout(){ if [[ "$2" == /usr/local/sbin/mdcmd ]];then printf 'mdState=STARTED\nmdResync=0\nmdResyncPos=0\n';else shift;"$@";fi; }
docker(){
 if [[ "$1" == top ]];then printf 'PID COMMAND\n100 Plex Transcoder\n'
 elif [[ "$2" == --format ]];then printf 'true\n'
 else jq -nc --arg path "$MEDIA_HOST_ROOT" --arg dest "$MEDIA_CONTAINER_ROOT" '[{State:{Running:true},Mounts:[{Type:"bind",Source:$path,Destination:$dest}]}]';fi
}
plex_playback_transcode_guard(){ return "$playback"; }
integrity_resource_pressure(){ RESOURCE_PRESSURE=$pressure; }
workload_guard;[[ "$WORKLOAD_THROTTLED" == false && "$GPU_WORK_ALLOWED" == true ]]
playback=1;workload_guard;[[ "$WORKLOAD_THROTTLED" == true && "$GPU_WORK_ALLOWED" == false && -z "$GUARD_REASON" ]]
playback=0;backup=remote;workload_guard;[[ "$WORKLOAD_THROTTLED" == true ]]
backup=appdata;if workload_guard;then exit 1;fi;[[ "$GUARD_REASON" == 'Backup/maintenance lock active:'* ]]
backup=none;pressure=pause;if workload_guard;then exit 1;fi;[[ "$GUARD_REASON" == 'Host CPU/memory/storage pressure' ]]
pressure=normal;workload_guard;[[ "$WORKLOAD_THROTTLED" == false && -z "$GUARD_REASON" ]]
printf 'Playback/remote-backup throttling, appdata protection, pressure pause and guard recovery passed\n'

#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/media_integrity_audit.sh"
fixture=$(mktemp -d /tmp/integrity-playback.XXXXXX);trap 'rm -rf "$fixture"' EXIT
TMP_DIR=$fixture
mkdir -p "$fixture/config/Library/Application Support/Plex Media Server"
printf '<Preferences PlexOnlineToken="fixture-token" />' >"$fixture/config/Library/Application Support/Plex Media Server/Preferences.xml"
timeout(){ shift; "$@"; }
docker(){ jq -n --arg config "$fixture/config" '[{Mounts:[{Destination:"/config",Type:"bind",Source:$config}],HostConfig:{NetworkMode:"host"},NetworkSettings:{Networks:{host:{IPAddress:""}}}}]'; }
curl(){ [[ "${transport_failed:-false}" != true ]] || return 1;cat "$fixture/sessions"; }
# Background transcoder with complete empty playback list is safe to coexist.
printf '<MediaContainer size="0" />' >"$fixture/sessions"
plex_playback_transcode_guard fixture
# Direct play and remux are not playback transcoding.
printf '<MediaContainer size="1"><Video><Media videoDecision="copy" audioDecision="directplay"/><TranscodeSession videoDecision="copy" audioDecision="copy"/></Video></MediaContainer>' >"$fixture/sessions"
plex_playback_transcode_guard fixture
for decision in videoDecision audioDecision;do
 printf '<MediaContainer size="1"><Video><Media %s="transcode"/></Video></MediaContainer>' "$decision" >"$fixture/sessions"
 rc=0;plex_playback_transcode_guard fixture || rc=$?;[[ $rc == 1 ]]
done
printf '<MediaContainer size="1"><Video videoDecision="transcode"/></MediaContainer>' >"$fixture/sessions"
rc=0;plex_playback_transcode_guard fixture || rc=$?;[[ $rc == 1 ]]
for xml in '<html>Login</html>' '<MediaContainer size="1"/>' '<MediaContainer size="abc"/>';do
 printf '%s' "$xml" >"$fixture/sessions"
 rc=0;plex_playback_transcode_guard fixture || rc=$?;[[ $rc == 2 ]]
done
transport_failed=true;rc=0;plex_playback_transcode_guard fixture || rc=$?;[[ $rc == 2 ]]
[[ ! -e "$fixture/plex-session-request" ]]
printf 'Plex background/direct-play allowance, active video/audio/root-session veto and malformed/unavailable-session protection passed\n'

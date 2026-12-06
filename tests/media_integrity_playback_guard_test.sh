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
printf '<MediaContainer size="1"><Video><Media videoDecision="copy" audioDecision="transcode"/><TranscodeSession videoDecision="copy" audioDecision="transcode"/></Video></MediaContainer>' >"$fixture/sessions"
plex_playback_transcode_guard fixture
for xml in '<MediaContainer size="1"><Video><Player state="paused"/><TranscodeSession videoDecision="transcode" throttled="1" speed="0"/></Video></MediaContainer>' '<MediaContainer size="1"><Video><Player state="playing"/><TranscodeSession videoDecision="transcode" transcodeHwRequested="0"/></Video></MediaContainer>'; do
 printf '%s' "$xml" >"$fixture/sessions";plex_playback_transcode_guard fixture
done
for xml in '<MediaContainer size="1"><Video><Media videoDecision="transcode"/></Video></MediaContainer>' '<MediaContainer size="1"><Video><Player state="paused"/><TranscodeSession videoDecision="transcode" throttled="0" speed="2"/></Video></MediaContainer>'; do
 printf '%s' "$xml" >"$fixture/sessions";rc=0;plex_playback_transcode_guard fixture || rc=$?;[[ $rc == 1 ]]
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

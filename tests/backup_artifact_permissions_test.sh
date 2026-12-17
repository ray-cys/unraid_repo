#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/tools/backup_artifact_permissions.sh"
f=$(mktemp -d /tmp/backup-ownership-test.XXXXXX);trap 'rm -rf "$f"' EXIT
mkdir "$f/generation" "$f/generation/private"
printf archive >"$f/generation/app.tar.gz";printf checksum >"$f/generation/backup_manifest.tsv.sha256"
printf private >"$f/generation/private/settings.json";chmod 600 "$f/generation/private/settings.json";chmod 700 "$f/generation/private"
chown(){ printf '%s\n' "$*" >>"$f/owners"; }
backup_artifact_permissions "$f/generation"
[[ $(stat -c %a "$f/generation") == 750 && $(stat -c %a "$f/generation/app.tar.gz") == 640 ]]
[[ $(stat -c %a "$f/generation/private") == 700 && $(stat -c %a "$f/generation/private/settings.json") == 600 ]]
[[ $(grep -c '99:100' "$f/owners") == 3 ]]
ln -s "$f/generation" "$f/link"
! backup_artifact_permissions "$f/link"
ln "$f/generation/app.tar.gz" "$f/hardlink"
! backup_artifact_permissions "$f/generation"
printf 'Shallow archive ownership, private-subtree preservation, symlink and hardlink guards passed\n'

# On native root hosts, prove that changing the archive's outer metadata leaves
# its checksum and original member ownership/modes intact on a real restore.
if (( EUID==0 ));then
    unset -f chown
    mkdir -p "$f/source/app" "$f/artifacts" "$f/restored"
    printf secret >"$f/source/app/root.conf"
    printf data >"$f/source/app/user.db"
    chown 0:0 "$f/source/app/root.conf";chmod 600 "$f/source/app/root.conf"
    chown 99:100 "$f/source/app/user.db";chmod 640 "$f/source/app/user.db"
    chown 99:100 "$f/source/app";chmod 750 "$f/source/app"
    tar -czf "$f/artifacts/app.tar.gz" -C "$f/source" app
    digest=$(sha256sum "$f/artifacts/app.tar.gz" | cut -d ' ' -f1)
    backup_artifact_permissions "$f/artifacts"
    [[ $(stat -c '%u:%g:%a' "$f/artifacts") == 99:100:750 ]]
    [[ $(stat -c '%u:%g:%a' "$f/artifacts/app.tar.gz") == 99:100:640 ]]
    [[ $(sha256sum "$f/artifacts/app.tar.gz" | cut -d ' ' -f1) == "$digest" ]]
    tar -xzpf "$f/artifacts/app.tar.gz" -C "$f/restored" --numeric-owner --keep-old-files --delay-directory-restore
    for member in app app/root.conf app/user.db;do
        [[ $(stat -c '%u:%g:%a' "$f/source/$member") == "$(stat -c '%u:%g:%a' "$f/restored/$member")" ]]
    done
    cmp "$f/source/app/root.conf" "$f/restored/app/root.conf"
    cmp "$f/source/app/user.db" "$f/restored/app/user.db"
    printf 'Native nobody:users artifact modes, unchanged checksum and original numeric owner/mode restore passed\n'
fi

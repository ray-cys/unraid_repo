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
[[ $(grep -c '0:100' "$f/owners") == 3 ]]
ln -s "$f/generation" "$f/link"
! backup_artifact_permissions "$f/link"
ln "$f/generation/app.tar.gz" "$f/hardlink"
! backup_artifact_permissions "$f/generation"
printf 'Shallow archive ownership, private-subtree preservation, symlink and hardlink guards passed\n'

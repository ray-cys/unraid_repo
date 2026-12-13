#!/bin/bash
# Run on Hubble from a private staging directory with prepare_live_script.php.
# Keeps descriptions/private settings; verifies drift and fresh API access;
# failed post-install validation restores the previous code/registry entry.
set -euo pipefail
name=${1:?Usage: deploy_reviewed_script.sh NAME PUBLIC_SCRIPT COMMIT}
public=$(realpath -e "${2:?}");commit=${3:?}
[[ "$name" =~ ^(media_health_monitor|media_cleanup|media_stack_report|media_integrity_audit)$ && "$commit" =~ ^[a-f0-9]{40}$ ]] || exit 2
root=${DEPLOY_SCRIPT_ROOT:-/boot/config/plugins/user.scripts/scripts}
registry=${DEPLOY_REGISTRY:-/mnt/vault/cloud/logs/script/user_scripts_status/deployments.json}
helper=$(cd "$(dirname "$0")" && pwd)/prepare_live_script.php
work=$(mktemp -d /tmp/reviewed-script.XXXXXX);chmod 700 "$work";trap 'rm -rf "$work"' EXIT
exec {lock}>"${DEPLOY_LOCK:-/run/user-script-deployment.lock}";flock -w 60 "$lock"
# Monitor uses the same runtime lock for code/state access; cleanup/report use
# the configured single-run locks. No active process is stopped or bypassed.
case "$name" in media_integrity_audit) lockfile=/run/media_integrity_audit.lock;;media_health_monitor) lockfile=/tmp/media_health_monitor.lock;;media_cleanup) lockfile=/run/media_cleanup.lock;;media_stack_report) lockfile=/mnt/vault/cloud/logs/script/media_stack_report/report.lock;;esac
lockfile=${DEPLOY_RUN_LOCK:-$lockfile}
exec {runlock}>"$lockfile";flock -w 120 "$runlock"
exec {export}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}";flock -w 60 "$export"
[[ ! -L "$root/$name/script" && ! -L "$registry" && -f "$root/$name/description" ]]
expected=$(jq -er --arg n "$name" '.scripts[$n].sha256' "$registry")
[[ $(sha256sum "$root/$name/script"|cut -d ' ' -f1) == "$expected" ]] || { echo 'Live code/configuration drift; deployment refused' >&2;exit 1; }
php -d auto_prepend_file= -d auto_append_file= "$helper" "$name" "$root/$name/script" "$public" "$work/staged" >"$work/prepared.json"
bash -n "$work/staged"
if [[ "$name" == media_health_monitor ]];then bash "$work/staged" --validate-connections;fi
rollback=${DEPLOY_ROLLBACK_ROOT:-/mnt/vault/backup/script_deployments}/$(date +%Y%m%d_%H%M%S)_${name}
mkdir -p "$rollback";chmod 700 "$rollback"
cp -p "$root/$name/script" "$root/$name/description" "$registry" "$rollback/"
next=$(mktemp "$root/$name/.script.XXXXXX");cp "$work/staged" "$next";chmod --reference="$root/$name/script" "$next";chown --reference="$root/$name/script" "$next";mv "$next" "$root/$name/script"
if [[ "$name" == media_health_monitor ]] && ! bash "$root/$name/script" --validate-connections;then
 next=$(mktemp "$root/$name/.script.XXXXXX");cp -p "$rollback/script" "$next";mv "$next" "$root/$name/script"
 echo 'Post-deployment API validation failed; previous script restored; registry unchanged' >&2;exit 1
fi
cmp "$root/$name/description" "$rollback/description"
version=$(bash "$root/$name/script" --version|awk '{print $2}')
next=$(mktemp "${registry%/*}/.deployments.XXXXXX")
jq --slurpfile prepared "$work/prepared.json" --arg name "$name" --arg version "$version" --arg commit "$commit" --arg desc "$(sha256sum "$root/$name/description"|cut -d ' ' -f1)" --argjson now "$(date +%s)" '.commit=$commit|.reviewedAt=$now|.scripts[$name]+={sha256:$prepared[0].liveSha256,repoSha256:$prepared[0].publicSha256,commit:$commit,version:$version,descriptionSha256:$desc,privateSettingsPreserved:true,connectionValidation:(if $name=="media_health_monitor" then "fresh authenticated APIs before and after install" else "not a monitor; Bash syntax/version verified" end)}' "$registry" >"$next"
chmod --reference="$registry" "$next";chown --reference="$registry" "$next";mv "$next" "$registry"
printf '%s %s deployed; private settings/description preserved; rollback: %s\n' "$name" "$version" "$rollback"

#!/usr/bin/env bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="1.0.0"
if [[ "${1:-}" == --version && $# == 1 ]]; then
  printf 'formula1_maintenance.sh %s\n' "$SCRIPT_VERSION"
  exit 0
fi
set -Eeuo pipefail
umask 077

audit=/mnt/vault/cloud/logs/script/media_integrity_audit/state/state.json.gz
state=/mnt/vault/cloud/logs/script/formula1_maintenance
importer=/config/scripts/formula1_sabnzbd.sh
rss=/config/scripts/formula1_rss.py
notify=/usr/local/emhttp/webGui/scripts/notify
mode=${1:---apply}
[[ $# -le 1 && ( "$mode" == --apply || "$mode" == --check ) ]] || exit 2

docker_run() {
  timeout 160 docker exec -u 99:100 -i sabnzbd "$@"
}

# Check the changed container runtime and the deployed importer before opening
# RSS admission. Log failures locally and deduplicate Unraid notifications.
run_maintenance() {
  local runtime fingerprint previous="" output
  runtime=$(timeout 8 docker inspect -f '{{if .State.Running}}{{.Id}} {{.State.StartedAt}}{{end}}' sabnzbd) || return 1
  [[ -n "$runtime" ]] || return 1
  fingerprint=$(docker_run sha256sum "$importer" "$rss") || return 1
  fingerprint=$(printf '%s\n' "$runtime" "$fingerprint" | sha256sum) || return 1
  if [[ -f "$state/passed" ]]; then read -r previous < "$state/passed"; fi
  if [[ "$mode" == --check || "$previous" != "$fingerprint" ]]; then
    docker_run "$importer" --verify-tools || return 1
    docker_run "$importer" --self-test || return 1
    if [[ "$mode" == --apply ]]; then
      printf '%s\n' "$fingerprint" > "$state/.passed"
      mv -f -- "$state/.passed" "$state/passed"
    fi
  fi
  [[ -f "$audit" && ! -L "$audit" ]] || { printf 'No current media integrity checkpoint.\n' >&2; return 1; }
  local -a flags=()
  if [[ "$mode" == --apply ]]; then flags+=(--apply); fi
  output=$(timeout 20 gzip -dc -- "$audit" |
    jq -ec '.files | select(type == "object") | with_entries(select(.key | startswith("formula1/")))' |
    docker_run python3 -B "$rss" "${flags[@]}") || return 1
  printf '%s\n' "$output"
}

if [[ "$mode" == --check ]]; then
  run_maintenance
  exit
fi
mkdir -p -- "$state"
exec {lock}>/run/formula1-maintenance.lock
flock -n "$lock" || exit 0
if result=$(run_maintenance 2>&1); then
  printf '%s\n' "$result"
  rm -f -- "$state/alerted"
else
  printf '%s\n' "$result" >&2
  if [[ ! -f "$state/alerted" ]]; then
    if timeout 20 "$notify" -i warning -s 'Formula 1 SABnzbd' -d 'Maintenance check failed' \
      -m 'Finding: Formula 1 update verification or RSS reconciliation failed. Review the Formula 1 Maintenance User Script log on Hubble.'; then
      touch -- "$state/alerted"
    fi
  fi
  exit 1
fi

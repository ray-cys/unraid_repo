#!/usr/bin/env bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="1.2.0"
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
calendar=/config/scripts/formula1_calendar.py
scans=/config/scripts/formula1_scans.py
notify=/usr/local/emhttp/webGui/scripts/notify
mode=${1:---apply}
[[ $# -le 1 && ( "$mode" == --apply || "$mode" == --check ) ]] || exit 2

docker_run() {
  timeout 160 docker exec -u 99:100 -i sabnzbd "$@"
}

# Check the changed container runtime and the deployed importer before opening
# RSS admission. Log failures locally and deduplicate Unraid notifications.
run_maintenance() {
  local runtime fingerprint previous="" output notices key message calendar_failure feed_stale
  runtime=$(timeout 8 docker inspect -f '{{if .State.Running}}{{.Id}} {{.State.StartedAt}}{{end}}' sabnzbd) || return 1
  [[ -n "$runtime" ]] || return 1
  fingerprint=$(docker_run sha256sum "$importer" "$rss" "$calendar" "$scans") || return 1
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
  jq -r '"Formula 1 RSS checked. Scheduled sessions: \(.schedule). Confirmed recovery slots: \(.recovery). Missing-session fallback slots: \(.fallback). Successful feed scans in the past 24 hours: \(.recent_scans)."' <<< "$output" || return 1
  calendar_failure=$(jq -r '.calendar_failures | join(", ")' <<< "$output") || return 1
  if [[ -n "$calendar_failure" ]]; then
    printf 'No fresh Formula 1 calendar for %s. Skipped missing-session admission for that season.\n' "$calendar_failure" >&2
    return 1
  fi
  feed_stale=$(jq -r '.feed_stale' <<< "$output") || return 1
  if [[ "$feed_stale" == true ]]; then
    message='A Formula 1 session is missing and no recent successful Formula 1 feed scan was recorded. Check the feed status and log in SABnzbd. New fallback slots wait for three successful scans.'
    printf '%s\n' "$message"
    if [[ "$mode" == --apply && ! -f "$state/rss-feed-alerted" ]]; then
      timeout 20 "$notify" -i warning -s 'Formula 1 SABnzbd' -d 'RSS feed needs attention' -m "$message" || return 1
      touch -- "$state/rss-feed-alerted" || return 1
    fi
  elif [[ "$mode" == --apply ]]; then
    rm -f -- "$state/rss-feed-alerted" || return 1
  fi
  notices=$(jq -r '.alerts[] | @tsv' <<< "$output") || return 1
  [[ -n "$notices" ]] || return 0
  while IFS=$'\t' read -r key message; do
    [[ "$key" =~ ^20[0-9]{2}-[0-9]{2}-[[:alnum:].]+$ ]] || return 1
    printf 'Overdue Formula 1 session: %s\n' "$message"
    if [[ "$mode" == --apply && ! -f "$state/missing-$key" ]]; then
      timeout 20 "$notify" -i warning -s 'Formula 1 SABnzbd' -d "Missing session: $message" \
        -m 'No matching Plex file or active SABnzbd download was found after 24 hours and a successful scan with the English-audio fallback open.' || return 1
      touch -- "$state/missing-$key" || return 1
    fi
  done <<< "$notices"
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

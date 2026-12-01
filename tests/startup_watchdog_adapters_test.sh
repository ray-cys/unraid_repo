#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d);trap 'rm -rf "$fixture"' EXIT
export STARTUP_ADAPTER_FIXTURE="$fixture" STARTUP_REPO="$repo"
bash <<'DOCKER'
set -euo pipefail
source "$STARTUP_REPO/user_script/docker_service_watchdog.sh"
DOCKER_MAINTENANCE_DIR="$STARTUP_ADAPTER_FIXTURE/leases";mkdir "$DOCKER_MAINTENANCE_DIR"
UPDATE_COORDINATOR_STATE_FILE="$STARTUP_ADAPTER_FIXTURE/no-update-journal"
docker_cmd(){
 case "$1" in inspect) printf '[{"Id":"fixture-container","RestartCount":0,"State":{"Status":"running","Running":true,"OOMKilled":false,"Paused":false}}]';;
 *) return 1;;esac
}
endpoint_healthy(){ PROBE_RESULT=ready;PROBE_MESSAGE='Fixture backend ready'; }
vpn_readiness_json(){ touch "$STARTUP_ADAPTER_FIXTURE/vpn-was-called";printf '{"ready":false,"classification":"failed","source":"fixture","detail":"unexpected"}'; }
plex_update_readiness(){ touch "$STARTUP_ADAPTER_FIXTURE/update-gate-was-called";return 1; }
startup_readiness_json qbittorrent >"$STARTUP_ADAPTER_FIXTURE/qbit.json"
jq -e '.ready==true' "$STARTUP_ADAPTER_FIXTURE/qbit.json" >/dev/null
[[ ! -e "$STARTUP_ADAPTER_FIXTURE/vpn-was-called" ]]
startup_readiness_json plex-media >"$STARTUP_ADAPTER_FIXTURE/plex.json"
jq -e '.ready==true' "$STARTUP_ADAPTER_FIXTURE/plex.json" >/dev/null
[[ ! -e "$STARTUP_ADAPTER_FIXTURE/update-gate-was-called" ]]
# Readiness never overrides an actual unhealthy Docker result.
docker_cmd(){ printf '[{"Id":"fixture-container","RestartCount":0,"State":{"Status":"running","Running":true,"OOMKilled":false,"Paused":false,"Health":{"Status":"unhealthy"}}}]'; }
startup_readiness_json metafusion >"$STARTUP_ADAPTER_FIXTURE/metafusion.json"
jq -e '.ready==false and .classification=="unhealthy"' "$STARTUP_ADAPTER_FIXTURE/metafusion.json" >/dev/null
# Pending native update verification is deferred, not certified successful.
printf '{"jobs":[{"kind":"docker","name":"qbittorrent","status":"VERIFYING"}]}' >"$UPDATE_COORDINATOR_STATE_FILE"
startup_readiness_json qbittorrent >"$STARTUP_ADAPTER_FIXTURE/maintenance.json"
jq -e '.ready==false and .classification=="maintenance"' "$STARTUP_ADAPTER_FIXTURE/maintenance.json" >/dev/null
printf 'Docker startup probes, historical/job/update gate separation and real Docker health passed\n'
DOCKER
bash <<'DNS'
set -euo pipefail
source "$STARTUP_REPO/user_script/dns_redundancy_watchdog.sh"
PRIMARY_DNS_IP=192.0.2.1;FALLBACK_DNS_IP=192.0.2.2
# Only read-only query results are supplied; no normal main/recovery path runs.
dns_query(){ QUERY_OK=false;[[ "$1" != 192.0.2.1 ]] || QUERY_OK=true;QUERY_REASON=fixture;QUERY_TIME_MS=1;QUERY_ANSWERS=192.0.2.10; }
startup_dns_probe >"$STARTUP_ADAPTER_FIXTURE/dns.json"
jq -e '.primary.ready==true and .fallback.ready==false and (.bootId|length)>0' "$STARTUP_ADAPTER_FIXTURE/dns.json" >/dev/null
# Missing DNS tooling cannot produce a false resolver-down result.
command(){ if [[ "$*" == '-v dig' ]];then return 1;else builtin command "$@";fi; }
if startup_dns_probe >"$STARTUP_ADAPTER_FIXTURE/no-tool.json";then exit 1;fi
[[ ! -s "$STARTUP_ADAPTER_FIXTURE/no-tool.json" ]]
printf 'Primary/fallback DNS independently reported; missing tooling remains unverified\n'
DNS

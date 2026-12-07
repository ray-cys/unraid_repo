#!/bin/bash
# Private synthetic Docker inventory only; no daemon or application is contacted.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d /tmp/appdata-recovery.XXXXXX);f=$(realpath "$f")
trap 'rm -rf -- "$f"' EXIT
export LOG_DIR="$f/log" DOCKER_MAINTENANCE_DIR="$f/leases" STATE_EXPORT_LOCK="$f/export.lock"
source "$repo/user_script/backup_cache_appdata.sh"
mkdir -p "$LOG_DIR/state" "$DOCKER_MAINTENANCE_DIR"
log(){ printf '%s %s %s\n' "$1" "$2" "$3" >>"$f/log.txt"; }
notify_unraid(){ printf '%s\n' "$*" >>"$f/notifications"; }
START_TIME=$(date +%s);RUN_STAMP=fixture
if [[ ! -r /proc/sys/kernel/random/boot_id ]];then
 ad_owner(){ jq -nc --argjson pid "$$" '{boot:"fixture",pid:$pid,processStart:"1"}'; }
 ad_alive(){ [[ $(jq -r .owner.pid "$APPDATA_RECOVERY_FILE") == "$$" ]]; }
fi
backup_maintenance_begin(){ return 0; }
is_exact_mountpoint(){ return 0; }
P=$(printf '%064d' 1);K=$(printf '%064d' 2);M=$(printf '%064d' 3);B=$(printf '%064d' 4);I=$(printf '%064d' 5);U=$(printf '%064d' 6)
jq -n --arg p "$P" --arg k "$K" --arg m "$M" --arg b "$B" --arg i "$I" --arg u "$U" '
 def row($n;$id;$image;$running):{Name:("/"+$n),Id:$id,Config:{Image:$image},State:{Running:$running}};
 [row("plex-main";$p;"linuxserver/plex";true),row("kometa";$k;"kometateam/kometa";true),row("metafusion";$m;"ray-cys/metafusion";true),row("bazarr";$b;"linuxserver/bazarr";true),row("imagemaid";$i;"kometateam/imagemaid";true),row("stopped-by-user";$u;"alpine";false)]' >"$f/docker.json"
export FIXTURE_DOCKER="$f/docker.json" FIXTURE_BACKEND="$f/plex-ready"
touch "$FIXTURE_BACKEND"
docker(){
 local op=$1 name;shift
 case "$op" in
 inspect)
   if [[ ${1:-} == -f ]];then name=${@: -1};jq -er --arg n "/$name" '.[]|select(.Name==$n)|.State.Running|tostring' "$f/docker.json";return;fi
   local names;names=$(printf '%s\n' "$@"|jq -Rsc 'split("\n")|map(select(length>0)|"/"+.)')
   jq -e --argjson names "$names" '[.[]|select(.Name as $n|$names|index($n)!=null)]|select(length>0)' "$f/docker.json";;
 start|stop)
   name=$1;if [[ "$name" =~ ^[a-f0-9]{64}$ ]];then name=$(jq -er --arg id "$name" '.[]|select(.Id==$id)|.Name|ltrimstr("/")' "$f/docker.json");fi;printf '%s %s\n' "$op" "$name" >>"$f/commands"
   jq --arg n "/$name" --argjson running "$( [[ "$op" == start ]] && printf true || printf false )" 'map(if .Name==$n then .State.Running=$running else . end)' "$f/docker.json" >"$f/next";mv "$f/next" "$f/docker.json";;
 *) echo "Unexpected fixture Docker command $op" >&2;return 99;;
 esac
}
DOCKER_WATCHDOG_SCRIPT="$f/provider"
cat >"$DOCKER_WATCHDOG_SCRIPT" <<'PROVIDER'
#!/bin/bash
if [[ "$1" == --update-readiness && -e "$FIXTURE_DOCKER.busy" ]];then echo '{"schema":1,"ready":false,"detail":"Job active"}';exit;fi
if [[ "$2" == plex-main && ! -e "$FIXTURE_BACKEND" ]];then echo '{"schema":1,"ready":false,"detail":"Plex warming up"}';exit;fi
echo '{"schema":1,"ready":true,"detail":"Backend verified"}'
PROVIDER
RUNNING_CONTAINERS=(plex-main kometa metafusion bazarr imagemaid)
TARGET_CONTAINERS=(plex-main kometa metafusion bazarr imagemaid)
for c in "${TARGET_CONTAINERS[@]}";do CONTAINER_STOPPED[$c]=false;CONTAINER_PENDING_APPS[$c]=1;APP_CONTAINERS[$c]=$c;done
ad_prepare
ad_valid
jq -e '.containers|length==5 and has("stopped-by-user")==false' "$APPDATA_RECOVERY_FILE" >/dev/null
# Busy native evidence defers all stops, rather than killing a scheduled job.
touch "$FIXTURE_DOCKER.busy";APPDATA_DEPENDENCY_WAIT_SECONDS=0
if ad_quiet_dependencies;then echo 'Busy metadata job stopped';exit 1;fi
[[ ! -e "$f/commands" ]]
rm "$FIXTURE_DOCKER.busy"
ad_quiet_dependencies
[[ $(grep -c '^stop ' "$f/commands") == 3 ]]
stop_containers_for_app plex-main
# Its own archive ending cannot resume Kometa while Plex is unavailable.
CONTAINER_PENDING_APPS[kometa]=0
start_container_with_retry kometa
[[ "${CONTAINER_STOPPED[kometa]}" == true ]]
stop_containers_for_app bazarr
CONTAINER_PENDING_APPS[bazarr]=0
start_container_with_retry bazarr
[[ "${CONTAINER_STOPPED[bazarr]}" == false ]]
# Simulate an interrupted owner and verify replay order, with no extra start.
ad_update '.owner.pid=99999999|.owner.processStart="1"'
APPDATA_READINESS_WAIT_SECONDS=1
rm "$FIXTURE_BACKEND"
if ad_recover false >"$f/warming.json";then echo 'Plex backend warming incorrectly released dependencies';exit 1;fi
jq -e '.status=="pending" and (.pending|index("kometa")!=null)' "$f/warming.json" >/dev/null
! grep -q '^start kometa$' "$f/commands"
# A still-live owner is not taken over, even with pending recovery.
if ad_recover false >"$f/live-owner.json";then exit 1;else [[ $? == 75 ]];fi
ad_update '.owner.pid=99999999|.owner.processStart="1"'
touch "$FIXTURE_BACKEND"
ad_recover false >"$f/recovered.json"
jq -e '.status=="complete" and .interruptedRecovery==true and .ownerAlive==true and (.pending|length)==0' "$f/recovered.json" >/dev/null
[[ $(grep '^start ' "$f/commands"|head -n 2|tail -n 1) == 'start plex-main' ]]
! grep -q 'stopped-by-user' "$f/commands"
starts=$(grep -c '^start ' "$f/commands")
ad_recover false >"$f/no-replay.json" || [[ $? == 75 ]]
[[ $(grep -c '^start ' "$f/commands") == "$starts" ]]
# Changed identities never inherit a stop/restart permit.
ad_update --arg k "$K" '.status="pending"|.owner.pid=99999999|.owner.processStart="1"|.containers.kometa.state="stopped"|.containers.kometa.attempts=0'
jq --arg id "$(printf '%064d' 99)" 'map(if .Name=="/kometa" then .Id=$id|.State.Running=false else . end)' "$f/docker.json" >"$f/next";mv "$f/next" "$f/docker.json"
if ad_recover false >"$f/blocked.json";then echo 'Recreated container accepted as original';exit 1;fi
jq -e '.status=="pending" and .holds.kometa!=null' "$f/blocked.json" >/dev/null
[[ $(grep -c '^start ' "$f/commands") == "$starts" ]]
# A matching identity still cannot exceed the durable three-start allowance.
jq --arg id "$K" 'map(if .Name=="/kometa" then .Id=$id else . end)' "$f/docker.json" >"$f/next";mv "$f/next" "$f/docker.json"
ad_update '.owner.pid=99999999|.owner.processStart="1"|.containers.kometa.attempts=3'
if ad_recover false >"$f/capped.json";then echo 'Start cap bypassed';exit 1;fi
[[ $(grep -c '^start ' "$f/commands") == "$starts" ]]
# Failed durable storage prevents a new Docker stop.
is_exact_mountpoint(){ return 1; }
if stop_container_for_appdata bazarr;then echo 'Stop accepted without journal storage';exit 1;fi
[[ $(grep -c '^start ' "$f/commands") == "$starts" ]]
[[ $(grep -c '^stop bazarr$' "$f/commands") == 1 ]]
is_exact_mountpoint(){ return 0; }
# Invalid records cannot trigger recovery; the previous journal is untouched.
printf '{broken' >"$APPDATA_RECOVERY_FILE"
if ad_recover false >"$f/invalid.json";then exit 1;fi
jq -e '.status=="invalid" and .recoverable==false' "$f/invalid.json" >/dev/null
printf 'Dependency pause/order, independent recovery, durable identity, interruption, no replay/user-stop revival and invalid-journal guards passed\n'

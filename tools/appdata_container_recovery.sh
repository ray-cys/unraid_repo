# Persistent, exact-container recovery for backup-owned stops only. No archive,
# import, application configuration or image changes occur in recovery mode.
APPDATA_RECOVERY_FILE="${APPDATA_RECOVERY_FILE:-$LOG_DIR/state/container-recovery.json}"
APPDATA_MAINTENANCE_SECONDS="${APPDATA_MAINTENANCE_SECONDS:-4620}"
APPDATA_DEPENDENCY_WAIT_SECONDS="${APPDATA_DEPENDENCY_WAIT_SECONDS:-900}"
APPDATA_RECOVERY_ACTIVE=false
APPDATA_RESCUE_MODE=false

ad_owner() {
    local start boot
    boot=$(cat /proc/sys/kernel/random/boot_id) || return 1
    start=$(sed 's/.*) //' "/proc/$$/stat" | awk '{print $20}')
    [[ "$start" =~ ^[0-9]+$ ]] || return 1
    jq -nc --arg boot "$boot" --arg start "$start" --argjson pid "$$" '{boot:$boot,pid:$pid,processStart:$start}'
}
ad_valid() {
    [[ -f "$APPDATA_RECOVERY_FILE" && ! -L "$APPDATA_RECOVERY_FILE" && $(stat -c %s "$APPDATA_RECOVERY_FILE") -le 524288 && $(stat -c %u "$APPDATA_RECOVERY_FILE") == "$(id -u)" ]] || return 1
    jq -e '.schema==1 and .producer=="backup_cache_appdata" and (.runId|type=="string") and
      (.startedAt|type=="number" and .>0) and (.targetAt|type=="number" and .>0) and
      (.owner.boot|type=="string") and (.owner.pid|type=="number" and .>0 and .==floor) and
      (.owner.processStart|type=="string" and test("^[0-9]+$")) and
      (.status|IN("active","pending","complete","attention")) and
      (.containers|type=="object" and length<=256 and all(to_entries[];
        (.key|test("^[A-Za-z0-9][A-Za-z0-9_.-]*$")) and (.value.id|test("^[a-f0-9]{64}$")) and
        .value.initialRunning==true and (.value.role|IN("plex","dependent","independent")) and
        (.value.state|IN("planned","stop_intent","stopped","start_intent","running","ready","blocked","untouched","retired")) and
        (.value.attempts|type=="number" and .>=0 and .<=3)))' "$APPDATA_RECOVERY_FILE" >/dev/null 2>&1
}
ad_alive() {
    local pid start boot actual
    read -r pid start boot < <(jq -r '.owner|[.pid,.processStart,.boot]|@tsv' "$APPDATA_RECOVERY_FILE")
    [[ "$boot" == "$(cat /proc/sys/kernel/random/boot_id)" ]] && kill -0 "$pid" 2>/dev/null || return 1
    actual=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}')
    [[ -n "$actual" && "$actual" == "$start" ]]
}
ad_write() (
    local tmp fd export_fd
    is_exact_mountpoint "$DEST_MOUNT_ROOT" || return 1
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 1
    flock -s -w 5 "$export_fd" || return 1
    [[ ! -L "${APPDATA_RECOVERY_FILE%/*}" && ! -L "$APPDATA_RECOVERY_FILE" ]] || return 1
    mkdir -p "${APPDATA_RECOVERY_FILE%/*}" || return 1
    exec {fd}>"$APPDATA_RECOVERY_FILE.lock";flock -w 5 "$fd" || { exec {fd}>&-;return 1; }
    tmp=$(mktemp "${APPDATA_RECOVERY_FILE%/*}/.container-recovery.XXXXXX") || { exec {fd}>&-;return 1; }
    if cat >"$tmp" && jq -e 'type=="object"' "$tmp" >/dev/null && chmod 600 "$tmp" && sync -f "$tmp" && mv -f "$tmp" "$APPDATA_RECOVERY_FILE";then
      exec {fd}>&-;return 0
    fi
    rm -f "$tmp";exec {fd}>&-;return 1
)

ad_update() {
    local tmp
    tmp=$(mktemp /tmp/appdata-recovery-update.XXXXXX) || return 1
    jq "$@" "$APPDATA_RECOVERY_FILE" >"$tmp" && ad_write <"$tmp"
    local rc=$?;rm -f "$tmp";return "$rc"
}
ad_status() {
    if [[ ! -e "$APPDATA_RECOVERY_FILE" ]];then printf '{"schema":1,"present":false}\n';return;fi
    if ! ad_valid;then printf '{"schema":1,"present":true,"status":"invalid","ownerAlive":false,"recoverable":false}\n';return;fi
    local live=false now
    ad_alive && live=true;now=$(date +%s)
    jq -c --argjson live "$live" --argjson now "$now" '{schema:1,present:true,runId,status,ownerAlive:$live,holds:(.containers|with_entries(select(.value.state|IN("stop_intent","stopped","start_intent","blocked")))|map_values(.id)),
      recoverable:(($live|not) and .status!="complete"),interruptedRecovery:(.interruptedRecovery // false),
      overdue:(.status!="complete" and $now>.targetAt),startedAt,targetAt,
      restored:[.containers|to_entries[]|select(.value.state=="ready" or .value.state=="running")|.key],
      pending:[.containers|to_entries[]|select(.value.state|IN("stop_intent","stopped","start_intent","blocked"))|.key]}' "$APPDATA_RECOVERY_FILE"
}
ad_prepare() {
    local inventory targets rows owner count started allowance
    (( ${#TARGET_CONTAINERS[@]}>0 )) || return 0
    inventory=$(docker inspect "${RUNNING_CONTAINERS[@]}") || return 1
    targets=$(printf '%s\n' "${TARGET_CONTAINERS[@]}" | jq -Rsc 'split("\n")|map(select(length>0))') || return 1
    rows=$(jq -c --argjson targets "$targets" 'def role:
      ((.Config.Image // "")|ascii_downcase) as $s | (.Config.Labels["unraid.media.role"]//"") as $label |
      if ($label|IN("kometa","metafusion","imagemaid")) or ($s|test("(?:^|/)(?:kometa|metafusion|imagemaid)(?::|@|$)")) then "dependent"
      elif (.Config.Labels["unraid.media.plex"]=="true") or ($s|test("(?:^|/)(?:plex|plexmediaserver|pms-docker|arch-plex(?:pass)?)(?::|@|$)")) then "plex" else "independent" end;
      [.[]|select(.State.Running==true)|{key:(.Name|ltrimstr("/")),value:{id:.Id,initialRunning:true,role:role,state:"planned",attempts:0}}] as $rows |
      ($rows|map(select(.value.role=="plex" and (.key as $k|$targets|index($k)!=null)))|length>0) as $plex |
      $rows|map(select((.key as $k|$targets|index($k)!=null) or ($plex and .value.role=="dependent")))|from_entries' <<<"$inventory") || return 1
    count=$(jq '[.[]|select(.role=="plex")]|length' <<<"$rows")
    if ((count==0));then rows=$(jq 'with_entries(.value.role="independent")' <<<"$rows");fi
    local name
    while IFS= read -r name;do
      if array_contains "$name" "${SKIP_CONTAINERS[@]}";then log DOCKER ERROR "Skipped Plex dependency $name prevents a coordinated backup";return 1;fi
      if ! array_contains "$name" "${TARGET_CONTAINERS[@]}";then TARGET_CONTAINERS+=("$name");CONTAINER_PENDING_APPS["$name"]=0;CONTAINER_STOPPED["$name"]=false;fi
    done < <(jq -r 'to_entries[]|select(.value.role=="dependent")|.key' <<<"$rows")
    owner=$(ad_owner) || return 1
    started=$(date +%s)
    allowance=$(sd_allowance total "$APPDATA_MAINTENANCE_SECONDS" "$APPDATA_MAINTENANCE_SECONDS" "${APPDATA_MAINTENANCE_MAX_SECONDS:-14400}" backup_cache_appdata) || allowance=$APPDATA_MAINTENANCE_SECONDS
    # One previous compact journal, never an unbounded per-run directory.
    [[ ! -f "$APPDATA_RECOVERY_FILE" ]] || cp -p "$APPDATA_RECOVERY_FILE" "$APPDATA_RECOVERY_FILE.previous" || return 1
    jq -n --arg run "$RUN_STAMP" --argjson now "$(date +%s)" --argjson seconds "$allowance" --argjson maximum "${APPDATA_MAINTENANCE_MAX_SECONDS:-14400}" --argjson started "$started" --argjson owner "$owner" --argjson rows "$rows" \
      '{schema:1,producer:"backup_cache_appdata",runId:$run,owner:$owner,startedAt:$now,targetAt:($started+$seconds),hardTargetAt:($started+$maximum),progressAt:$now,status:"active",interruptedRecovery:false,containers:$rows}' | ad_write || return 1
    ad_valid || return 1
    APPDATA_RECOVERY_ACTIVE=true
}
ad_command_target() {
    if [[ "$APPDATA_RECOVERY_ACTIVE" == true ]];then jq -er --arg name "$1" '.containers[$name].id' "$APPDATA_RECOVERY_FILE";else printf '%s\n' "$1";fi
}
ad_verify_running() {
    [[ "$APPDATA_RECOVERY_ACTIVE" == true ]] || return 0
    local info;info=$(docker inspect "$1") || return 1
    jq -e --arg id "$(ad_command_target "$1")" 'length==1 and .[0].Id==$id and .[0].State.Running==true' <<<"$info" >/dev/null
}
ad_transition() {
    [[ "$APPDATA_RECOVERY_ACTIVE" == true ]] || return 0
    local name="$1" state="$2"
    ad_update --arg name "$name" --arg state "$state" --argjson now "$(date +%s)" \
      '.containers[$name].state=$state | .containers[$name].observedAt=$now | .progressAt=$now |
       if .hardTargetAt!=null and .targetAt<$now+300 then .targetAt=([.hardTargetAt,$now+900]|min) else . end |
       if $state=="stop_intent" then .containers[$name].stopIntentAt=$now
       elif $state=="stopped" then .containers[$name].stoppedAt=$now
       elif $state=="ready" or $state=="running" then .containers[$name].verifiedRunningAt=$now | .containers[$name].downtimeObservedSeconds=($now-(.containers[$name].stopIntentAt // $now)) else . end'
}
ad_before_stop() {
    [[ "$APPDATA_RECOVERY_ACTIVE" == true ]] || return 0
    local name="$1" info id
    info=$(docker inspect "$name") || return 1;id=$(jq -r --arg name "$name" '.containers[$name].id' "$APPDATA_RECOVERY_FILE")
    jq -e --arg id "$id" 'length==1 and .[0].Id==$id and .[0].State.Running==true' <<<"$info" >/dev/null || return 1
    ad_transition "$name" stop_intent
}
ad_plex_ready() {
    [[ "$APPDATA_RECOVERY_ACTIVE" == true ]] || return 0
    local name info provider="${DOCKER_WATCHDOG_SCRIPT:-/boot/config/plugins/user.scripts/scripts/docker_service_watchdog/script}" evidence
    while IFS= read -r name;do
      if [[ "$APPDATA_RESCUE_MODE" != true ]] && (( ${CONTAINER_PENDING_APPS[$name]:-0}>0 ));then return 1;fi
      info=$(docker inspect "$name") || return 1
      jq -e --arg id "$(jq -r --arg name "$name" '.containers[$name].id' "$APPDATA_RECOVERY_FILE")" '.[0].Id==$id and .[0].State.Running==true' <<<"$info" >/dev/null || return 1
      [[ -f "$provider" && ! -L "$provider" ]] || return 1
      evidence=$(timeout --kill-after=2 15 /bin/bash "$provider" --readiness "$name") || return 1
      jq -e '.schema==1 and .ready==true' <<<"$evidence" >/dev/null || return 1
    done < <(jq -r '.containers|to_entries[]|select(.value.role=="plex")|.key' "$APPDATA_RECOVERY_FILE")
}
ad_before_start() {
    [[ "$APPDATA_RECOVERY_ACTIVE" == true ]] || return 0
    local name="$1" role info id state attempts
    read -r id role state attempts < <(jq -r --arg name "$name" '.containers[$name]|[.id,.role,.state,.attempts]|@tsv' "$APPDATA_RECOVERY_FILE")
    if [[ "$role" == dependent ]] && ! ad_plex_ready;then log DOCKER INFO "Holding Plex-dependent scheduler until required local Plex backups and backend readiness complete: $name";return 75;fi
    info=$(docker inspect "$name") || return 1
    if ! jq -e --arg id "$id" 'length==1 and .[0].Id==$id' <<<"$info" >/dev/null;then ad_transition "$name" blocked;return 1;fi
    if jq -e '.[0].State.Running==true' <<<"$info" >/dev/null;then return 0;fi
    ((attempts<3)) || { ad_transition "$name" blocked;return 1; }
    ad_update --arg name "$name" --argjson now "$(date +%s)" '.containers[$name].state="start_intent" | .containers[$name].attempts+=1 | .containers[$name].lastAttemptAt=$now'
}
ad_quiet_dependencies() {
    [[ "$APPDATA_RECOVERY_ACTIVE" == true ]] || return 0
    local name evidence provider="${DOCKER_WATCHDOG_SCRIPT:-/boot/config/plugins/user.scripts/scripts/docker_service_watchdog/script}" deadline=$(( $(date +%s)+APPDATA_DEPENDENCY_WAIT_SECONDS )) ready
    # Check all native activity before stopping any dependent job.
    while :;do
      ready=true
      while IFS= read -r name;do
        [[ -f "$provider" && ! -L "$provider" ]] || return 1
        evidence=$(timeout --kill-after=2 20 /bin/bash "$provider" --update-readiness "$name") || evidence='{}'
        jq -e '.schema==1 and .ready==true' <<<"$evidence" >/dev/null || ready=false
      done < <(jq -r '.containers|to_entries[]|select(.value.role=="dependent")|.key' "$APPDATA_RECOVERY_FILE")
      [[ "$ready" != true ]] || break
      (( $(date +%s)<deadline )) || { log DOCKER ERROR 'Plex metadata job activity could not be safely quiesced within the configured allowance; no new backup stops sent';return 1; }
      sleep 5
    done
    while IFS= read -r name;do stop_container_for_appdata "$name" || return 1;done < <(jq -r '.containers|to_entries[]|select(.value.role=="dependent")|.key' "$APPDATA_RECOVERY_FILE")
}
ad_ordered_targets() {
    if [[ "$APPDATA_RECOVERY_ACTIVE" == true ]];then
      jq -r '.containers|to_entries|sort_by(if .value.role=="plex" then 0 elif .value.role=="independent" then 1 else 2 end)|.[].key' "$APPDATA_RECOVERY_FILE"
    else printf '%s\n' "${TARGET_CONTAINERS[@]}";fi
}
ad_finish() {
    [[ "$APPDATA_RECOVERY_ACTIVE" == true ]] || return 0
    ad_update --argjson now "$(date +%s)" '
      .status=(if any(.containers[];.state|IN("stop_intent","stopped","start_intent","blocked")) then "pending" else "complete" end) |
      .lastCheckedAt=$now | if .status=="complete" then .completedAt=(.completedAt // $now) else . end'
}
ad_recover() {
    local own_lock="${1:-false}" status live name state id info failed=0
    [[ "$own_lock" != true ]] || acquire_lock >/dev/null || return 75
    [[ -e "$APPDATA_RECOVERY_FILE" ]] || { ad_status;return 0; }
    ad_valid || { ad_status;return 1; }
    if ad_alive;then ad_status;return 75;fi
    [[ $(jq -r .status "$APPDATA_RECOVERY_FILE") != complete ]] || { ad_status;return 0; }
    APPDATA_RECOVERY_ACTIVE=true;APPDATA_RESCUE_MODE=true
    ad_update --argjson owner "$(ad_owner)" '.owner=$owner | .interruptedRecovery=true' || return 1
    while IFS= read -r name;do
      state=$(jq -r --arg n "$name" '.containers[$n].state' "$APPDATA_RECOVERY_FILE")
      case "$state" in planned|untouched|ready|running|retired) continue;;esac
      id=$(jq -r --arg n "$name" '.containers[$n].id' "$APPDATA_RECOVERY_FILE")
      if ! info=$(docker inspect "$name" 2>/dev/null);then ad_transition "$name" blocked;failed=1;continue;fi
      if ! jq -e --arg id "$id" 'length==1 and .[0].Id==$id' <<<"$info" >/dev/null;then ad_transition "$name" blocked;failed=1;continue;fi
      CONTAINER_STOPPED["$name"]=true;CONTAINER_STOP_STARTED["$name"]=$(jq -r --arg n "$name" '.containers[$n].observedAt // .startedAt' "$APPDATA_RECOVERY_FILE")
      start_container_with_retry "$name" || failed=1
    done < <(ad_ordered_targets)
    ad_finish || return 1
    if [[ $(jq -r .status "$APPDATA_RECOVERY_FILE") == complete ]];then
        local lease="$DOCKER_MAINTENANCE_DIR/backup-active.json"
        if [[ -f "$lease" ]] && jq -e '.producer=="backup_cache_appdata"' "$lease" >/dev/null;then rm -f "$lease";fi
    fi
    ad_status
    [[ $(jq -r .status "$APPDATA_RECOVERY_FILE") == complete && "$failed" == 0 ]]
}

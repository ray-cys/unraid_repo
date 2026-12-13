#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="3.29.1"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'docker_service_watchdog.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Monitor Docker availability and apply bounded service recovery.
# WORKFLOW: Discover current container identities; check health and native job cadence; allow
#   bounded measured startup time; recover only eligible failures.
# SAFETY LIMITS: Separate content errors from restart authority; preserve dependency order,
#   exact identities, retry caps and maintenance suppression; report backup overruns.
# COORDINATION: Coordinate with appdata backups, database repair and updates; delegate weekly
#   content findings to media_stack_report.
# REFERENCE: docs/script-reference-map.md links CLI commands, settings and workflows.
# END CURRENT OPERATIONAL PURPOSE
# BEGIN SYSTEM DYNAMIC POLICIES
# Bounded measured timing and native role discovery; safety ceilings remain explicit.
sd_timing_path() {
    local role="${1:-${OPS_SCRIPT_ID:-}}" root="${SD_TIMING_ROOT:-/mnt/vault/cloud/logs/script}"
    [[ "$role" =~ ^[a-z][a-z0-9_]*$ && "$root" == /* && ! -L "$root/$role" && ! -L "$root/$role/state" ]] || return 1
    printf '%s/%s/state/dynamic-timing.json\n' "${root%/}" "$role"
}

sd_record_timing() (
    local key="$1" duration="$2" rc="${3:-0}" role="${4:-${OPS_SCRIPT_ID:-}}" bytes="${5:-0}" file tmp fd export_fd now
    [[ "$key" =~ ^[A-Za-z0-9_./:-]{1,120}$ && "$duration" =~ ^[0-9]+$ && "$rc" == 0 ]] || return 0
    ((duration>0&&duration<=172800)) || return 0
    [[ "$bytes" =~ ^[0-9]+$ && ${#bytes} -le 16 ]] || return 0
    if [[ -z "${SD_TIMING_ROOT:-}" ]];then
        case "$0" in /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) ;; *) return 0;;esac
        mountpoint -q /mnt/vault || return 0
    fi
    file=$(sd_timing_path "$role") || return 0
    [[ ! -L "$file" ]] || return 0
    mkdir -p "${file%/*}" || return 0
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 0;flock -s -n "$export_fd" || return 0
    exec {fd}>"$file.lock" || return 0;flock -n "$fd" || return 0
    now=$(date +%s);tmp=$(mktemp "${file%/*}/.timing.XXXXXX") || return 0
    if [[ -f "$file" ]] && (( $(stat -c %s "$file")<=524288 ));then cat "$file" >"$tmp";else printf '{"schema":1,"samples":{}}' >"$tmp";fi
    jq -ce --arg key "$key" --argjson bytes "$bytes" --argjson seconds "$duration" --argjson at "$now" '
      select(.schema==1 and (.samples|type)=="object")|.samples[$key]=(((.samples[$key]//[])+[{at:$at,seconds:$seconds,bytes:$bytes,logicalBytesPerSecond:($bytes/$seconds)}])|unique_by(.at)|sort_by(.at)|.[-12:])|
      .samples|=with_entries(.value|=map(select(.at>=$at-7776000 and .at<=$at)))|
      .samples|=with_entries(select(.value|length>0))|.samples|= (to_entries|.[-128:]|from_entries)|.observedAt=$at' "$tmp" >"$tmp.next" && chmod 600 "$tmp.next" && mv "$tmp.next" "$file"
    rm -f "$tmp" "$tmp.next"
    return 0
)

sd_allowance() {
    local key="$1" fallback="$2" floor="$3" ceiling="$4" role="${5:-${OPS_SCRIPT_ID:-}}" file evidence='[]' execution
    file=$(sd_timing_path "$role") || { printf '%s\n' "$fallback";return; }
    if [[ -f "$file" && ! -L "$file" ]] && (( $(stat -c %s "$file")<=524288 ));then
        evidence=$(jq -ce --arg key "$key" --argjson now "$(date +%s)" '[.samples[$key][]?|select((.seconds|type)=="number" and .seconds>0 and .seconds<=172800 and .at>=$now-7776000 and .at<=$now)]' "$file") || evidence='[]'
    fi
    if [[ "$key" == total ]];then
        execution="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}/execution/$role.json"
        if [[ -f "$execution" && ! -L "$execution" ]] && (( $(stat -c %s "$execution")<=262144 ));then
            evidence=$(jq -c --argjson known "$evidence" --arg role "$role" --argjson now "$(date +%s)" '$known + (if .name==$role then [.,.previousRun]|map(select((.executionStatus//.status)=="COMPLETED" and (.lastExitCode//.exitCode)==0 and .finishedAt<=$now and .finishedAt>=$now-7776000 and .durationSeconds>0 and .durationSeconds<=172800)|{at:.finishedAt,seconds:.durationSeconds}) else [] end)|unique_by(.at)' "$execution") || evidence='[]'
        fi
    fi
    jq -nr --argjson rows "$evidence" --argjson fallback "$fallback" --argjson floor "$floor" --argjson cap "$ceiling" '
      (if ($rows|length)>0 then (($rows|map(.seconds)|max)*1.30+30|ceil) else $fallback end) as $measured|
      (if ($rows|length)<3 then [$measured,$fallback]|max else $measured end)|[.,$floor]|max|[.,$cap]|min'
}

sd_profile() {
    local name="$1" info
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 1
    if declare -F docker_cmd >/dev/null;then info=$(docker_cmd inspect "$name" 2>/dev/null) || return 1
    else info=$(timeout 8 docker inspect "$name" 2>/dev/null) || return 1;fi
    jq -er 'select(length==1)|.[0]|(.Config.Labels["unraid.media.role"]//"") as $label|
      if ($label|IN("sonarr","radarr","sabnzbd","qbittorrent","bazarr","kometa","metafusion","imagemaid","recyclarr","pihole","tautulli","seerr","prowlarr")) then $label
      elif (.Config.Image|test("(?:^|/)(?:plex|plexmediaserver|pms-docker|arch-plex(?:pass)?)(?::|@|$)";"i")) or .Config.Labels["unraid.media.plex"]=="true" then "plex"
      else (.Config.Image|ascii_downcase|capture("(?:^|/)(?<role>sonarr|radarr|sabnzbd|qbittorrent|bazarr|kometa|metafusion|imagemaid|recyclarr|pihole|tautulli|seerr|prowlarr)(?::|@|$)").role) end' <<<"$info"
}

sd_native_gap() {
    timeout 8 php /dev/stdin "$1" <<'SD_NATIVE_GAP'
<?php
function sdValues($s,$lo,$hi){$out=[];foreach(explode(',',$s) as $p){if(!preg_match('~^(\*|\d+(?:-\d+)?)(?:/(\d+))?$~D',$p,$m))throw new Exception('Unsupported cron');$step=(int)($m[2]??1);if($step<1)throw new Exception('Cron step');if($m[1]==='*'){[$a,$b]=[$lo,$hi];}elseif(str_contains($m[1],'-'))[$a,$b]=array_map('intval',explode('-',$m[1]));else{$a=(int)$m[1];$b=isset($m[2])?$hi:$a;}if($a<$lo||$b>$hi||$a>$b)throw new Exception('Cron bounds');for($i=$a;$i<=$b;$i+=$step)$out[$i]=true;}return $out;}
try{$f=$argv[1];if(is_link($f)||!is_file($f)||filesize($f)>1048576)throw new Exception('Invalid schedule snapshot');$v=json_decode(file_get_contents($f),true,512,JSON_THROW_ON_ERROR);if(($v['verified']??false)!==true||!is_array($v['events']??null)||count($v['events'])>128)throw new Exception('Unverified schedule');$slots=[];$now=time();foreach($v['events'] as $e){$p=preg_split('/\s+/',trim($e['cron']));if(count($p)!==5)throw new Exception('Cron count');$sets=[];foreach([[0,59],[0,23],[1,31],[1,12],[0,7]] as $i=>[$lo,$hi])$sets[$i]=sdValues($p[$i],$lo,$hi);$zone=new DateTimeZone($e['timezone']??'Asia/Singapore');$date=(new DateTimeImmutable('@'.$now))->setTimezone($zone)->setTime(0,0)->modify('-7 days');for($d=0;$d<22;$d++){$day=$date->modify('+'.$d.' days');$dom=isset($sets[2][(int)$day->format('j')]);$dow=(int)$day->format('w');$weekday=isset($sets[4][$dow])||($dow===0&&isset($sets[4][7]));if(!isset($sets[3][(int)$day->format('n')])||!($p[2]!=='*'&&$p[4]!=='*'?($dom||$weekday):($dom&&$weekday)))continue;foreach(array_keys($sets[1]) as $h)foreach(array_keys($sets[0]) as $m)$slots[$day->setTime($h,$m)->getTimestamp()]=true;}}
 $slots=array_keys($slots);sort($slots);$max=0;$last=0;$next=0;foreach($slots as $i=>$at){if($i)$max=max($max,$at-$slots[$i-1]);if($at<=$now)$last=$at;elseif(!$next)$next=$at;}if($v['events']&&!$max)throw new Exception('No recurring slots');echo json_encode(['verified'=>true,'maxGapSeconds'=>$max,'lastAt'=>$last,'nextAt'=>$next,'disabled'=>!$v['events']]);
}catch(Throwable $e){echo json_encode(['verified'=>false,'detail'=>$e->getMessage()]);exit(1);}
SD_NATIVE_GAP
}

sd_supervise() {
    local started=$(date +%s) rc=0
    usr_ops_supervise "$@" || rc=$?
    if ((rc==0));then
        case "$OPS_SCRIPT_ID" in backup_boot_disk|backup_cache_appdata|backup_media_remote|backup_vault_remote) ;;
          *) sd_record_timing total "$(( $(date +%s)-started ))" 0 || true;;esac
    fi
    return "$rc"
}
# END SYSTEM DYNAMIC POLICIES
# BEGIN EMBEDDED ARR API CONTRACT
# shellcheck shell=bash
arr_contract_get() {
    local url="$1" key="$2" output="$3" http
    http=$(curl --silent --show-error --connect-timeout 4 --max-time 15 --max-filesize 16777216 \
      --retry 0 --header "X-Api-Key: $key" --header 'Accept: application/json' \
      --output "$output" --write-out '%{http_code}' "$url" 2>/dev/null) || return 1
    [[ "$http" == 200 ]] && jq -e . "$output" >/dev/null
}

arr_contract_identity() {
    local app="$1" container
    case "$app" in Sonarr) container=${SONARR_CONTAINER:-sonarr};;Radarr) container=${RADARR_CONTAINER:-radarr};;*) return 1;;esac
    timeout 4 docker inspect --format '{{json .}}' "$container" 2>/dev/null | jq -ce '
      select((.Id|type)=="string" and (.Image|type)=="string")|{id:.Id,image:.Image}'
}

arr_contract_discover() {
    local app="$1" base="${2%/}" key="$3" work="$4" output="$5" current='' candidate selected='' version='' info status known identity='null'
    case "$app" in Sonarr) known='v5 v3';;Radarr) known=v3;;*) return 1;;esac
    [[ "$base" =~ ^https?://[^[:space:]]+$ && -n "$key" && -d "$work" ]] || return 1
    info="$work/arr-$app-api-info.json";status="$work/arr-$app-api-status.json"
    if arr_contract_get "$base/api" "$key" "$info" &&
       jq -e 'type=="object" and (.current|type)=="string" and (.current|test("^v[0-9]+$"))' "$info" >/dev/null;then
        current=$(jq -r .current "$info")
    else printf '{"current":null,"deprecated":[]}' >"$info";fi
    # Prefer the advertised contract only if implemented; then bounded known
    # compatibility contracts. A successful generic status is not write proof.
    for candidate in "$current" $known;do
        [[ " $known " == *" $candidate "* && -n "$candidate" ]] || continue
        if arr_contract_get "$base/api/$candidate/system/status" "$key" "$status" &&
           jq -e 'type=="object" and (.version|type)=="string" and (.version|test("^[0-9]+\\."))' "$status" >/dev/null;then
            selected="$candidate";version=$(jq -r .version "$status");break
        fi
    done
    identity=$(arr_contract_identity "$app") || identity=null
    jq -n --argjson identity "$identity" --slurpfile info "$info" --arg app "$app" --arg base "$base" --arg selected "$selected" \
      --arg version "$version" --argjson now "$(date +%s)" \
      '{schema:1,adapterRevision:2,containerIdentity:$identity,application:$app,applicationVersion:$version,advertised:($info[0].current // "unknown"),
        deprecated:($info[0].deprecated // []),selected:$selected,root:(if $selected=="" then null else $base+"/api/"+$selected end),
        ready:($selected!=""),checkedAt:$now}' >"$output" || return 1
    [[ -n "$selected" ]]
}

arr_contract_validate() {
    local app="$1" endpoint="${2%%\?*}" file="$3"
    endpoint="${endpoint#/api/v3}";endpoint="${endpoint#/api/v5}"
    case "$endpoint" in
      /queue) jq -e 'type=="object" and (.totalRecords|type)=="number" and .totalRecords>=0 and (.records|type)=="array" and all(.records[];(.id|type)=="number" and .id>0)' "$file" >/dev/null;;
      /history) jq -e 'type=="object" and (.records|type)=="array" and (.totalRecords|type)=="number"' "$file" >/dev/null;;
      /tag) jq -e 'type=="array" and all(.[];(.id|type)=="number" and .id>0 and .id==(.id|floor) and (.label|type)=="string" and (.label|length)>0) and ([.[].id]|unique|length)==length' "$file" >/dev/null;;
      /series|/movie|/episode|/episodefile|/moviefile|/qualityprofile|/customformat|/history/series|/history/movie|/command|/importlistexclusion|/exclusions|/autotagging)
        jq -e 'type=="array" and all(.[];type=="object" and (.id|type)=="number" and .id>0)' "$file" >/dev/null;;
      /health) jq -e 'type=="array" and all(.[];type=="object" and (.source|type)=="string" and (.type|type)=="string")' "$file" >/dev/null;;
      *) jq -e 'type=="object" or type=="array"' "$file" >/dev/null;;
    esac
}
# END EMBEDDED ARR API CONTRACT

# UI-only profiles use bounded native backend APIs for SABnzbd, Bazarr and Tautulli.
# Credentials stay inside containers; no configuration is changed.
# Unverified/disabled API authentication never authorizes an automatic restart.
clearLog=true
# Docker Service Watchdog -- Unraid service availability and bounded recovery.
# Optional schedule: every five minutes. Pi-hole and application-specific health
# remain owned by the DNS and Arr monitors. Recovery follows Hubble's existing
# per-service permissions; VPN/configuration findings never request restarts.
# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="docker_service_watchdog"
# shellcheck shell=bash
# Shared operational logs, notifications and execution receipts.
usr_ops_log_line() {
    local level="${1^^}" phase="$2" message="$3" line LC_ALL=C
    case "$level" in WARN) level=WARNING;; ERR|FATAL) level=ERROR;; NOTICE) level=INFO;; esac
    message=${message//$'\r'/};message=${message//$'\n'/ | }
    printf -v line '%s | %s | %s | run=%s | phase=%s | %s' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$OPS_SCRIPT_ID" "${OPS_RUN_ID:-$$}" "$phase" "$message"
    if ((${#line}>4096));then line="${line:0:4050} ... [truncated]";fi
    printf '%s\n' "$line"
}

usr_ops_incident_route() (
    [[ "${OPS_SCRIPT_ID:-}" != host_health_watchdog && "${1:-}" =~ ^(warning|alert)$ ]] || return 1
    local summary="$2" message="$3" diagnostic root="${USR_INFRA_ROOT:-/run/user-script-incidents}" file fd tmp id path now boot
    [[ ! -L "$root" && -f "$root/state.json" && ! -L "$root/state.json" ]] || return 1
    # Corruption, hardware, storage errors and unknown causes remain independent.
    if grep -Eqi 'corrupt|I/O error|read.only|SMART|uncorrectable|database|overheat|temperature|checksum' <<<"$summary $message";then return 1;fi
    diagnostic=$(printf '%s\n' "$message" | sed -E '/^(Status|Summary|Actions and findings|Log|State|Runtime|Details|Next step|Action taken):/Id;/^[[:space:]]*$/d')
    # Never delegate a mixed grouped email: unrelated findings must still notify.
    [[ $(printf '%s\n' "$diagnostic"|wc -l) == 1 ]] || return 1
    grep -Eqi '\b(remote|ISS)\b' <<<"$diagnostic" && return 1
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id) || return 1
    file="$root/state.json"
    while IFS=$'\t' read -r id path;do
        [[ "$path" == /mnt/* || "$path" == /boot ]] || continue
        [[ "$diagnostic" == *"$path"* ]] || continue
        grep -Eqi 'not mounted|mount (is )?(missing|unavailable)|missing (required )?mount|required mount.*(missing|unavailable)' <<<"$diagnostic" || continue
        exec {fd}>"$root/state.lock";flock -w 1 "$fd" || return 1
        jq -e --arg id "$id" --arg boot "$boot" --argjson now "$now" '.schema==1 and .owner=="host_health_watchdog" and .boot==$boot and .observedAt<=$now+60 and .expiresAt>=$now and .expiresAt<=.observedAt+600 and any(.roots[];.id==$id and .notifiedAt>0)' "$file" >/dev/null || return 1
        tmp=$(mktemp "$root/.related.XXXXXX") || return 1
        jq --arg id "$id" --arg script "$OPS_SCRIPT_ID" --arg summary "${summary:0:250}" --argjson now "$now" '.related=((.related//[])|map(select(.at>=$now-86400))) | if any(.related[];.root==$id and .script==$script and .summary==$summary) then . else .related+= [{root:$id,script:$script,summary:$summary,at:$now,pending:true}] end | .related=.related[-64:]' "$file" >"$tmp" && mv "$tmp" "$file" || return 1
        printf 'Related mount failure delegated to the existing host incident: %s; %s\n' "$id" "$OPS_SCRIPT_ID" >&2
        return 0
    done < <(jq -r --arg boot "$boot" --argjson now "$now" 'select(.schema==1 and .owner=="host_health_watchdog" and .boot==$boot and .observedAt<=$now+60 and .expiresAt>=$now and .expiresAt<=.observedAt+600)|.roots[]|select(.notifiedAt>0)|[.id,.path]|@tsv' "$file")
    return 1
)

usr_ops_notify() {
    local -a args=("$@")
    local i importance=normal summary='' message='' index=-1 status=UPDATE
    for ((i=0;i<${#args[@]};i++));do
        case "${args[$i]}" in
          -i) importance="${args[$((i+1))]:-normal}";;
          -d) summary="${args[$((i+1))]:-}";;
          -m) index=$((i+1));message="${args[$index]:-}";;
        esac
    done
    if usr_ops_incident_route "$importance" "$summary" "$message";then return 0;fi
    case "$importance" in alert|warning) status=ATTENTION;;esac
    if [[ "$message" != 'Status: '* ]];then
        message="Status: $status"$'\n'"Summary: $summary"$'\n\n'"Actions and findings:"$'\n'"${message:-$summary}"
        if ((index>=0));then args[$index]="$message";else args+=(-m "$message");fi
    fi
    # Every notifier has a termination escalation, including legacy callers.
    if [[ "${args[0]##*/}" == timeout ]];then
        if [[ " ${args[*]} " != *' --kill-after'* ]];then args=("${args[0]}" --kill-after=5 "${args[@]:1}");fi
    else args=(timeout --signal=TERM --kill-after=5 30 "${args[@]}");fi
    local delivery_rc=0
    "${args[@]}" || delivery_rc=$?
    return "$delivery_rc"
}

usr_ops_execution_record() (
    local phase="$1" started="$2" pid="$3" rc="${4:-0}" process_start root="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}" file tmp now boot old='{}' status
    local release="${SCRIPT_VERSION:-${VERSION:-unknown}}"
    [[ "${OPS_SCRIPT_ID:-}" != media_cleanup ]] || release="${MC_VERSION:-unknown}"
    [[ "${OPS_SCRIPT_ID:-}" =~ ^[a-z0-9_]+$ && ! -L "$root" ]] || return 1
    mkdir -p "$root" || return 1;file="$root/$OPS_SCRIPT_ID.json"
    [[ ! -L "$file" ]] || return 1
    if [[ -f "$file" ]];then old=$(jq -c 'select(.schema==1)' "$file") || old='{}';fi
    [[ -n "$old" ]] || old='{}'
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || printf unknown)
    process_start=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}')
    [[ "$phase" != finish ]] || process_start=$(jq -r '.processStart // ""' <<<"$old")
    status=RUNNING;[[ "$phase" != finish ]] || { status=COMPLETED;((rc==0)) || status=FAILED; }
    tmp=$(mktemp "$root/.execution.XXXXXX") || return 1;trap 'rm -f -- "$tmp"' EXIT
    jq -n --argjson old "$old" --arg processStart "$process_start" --arg name "$OPS_SCRIPT_ID" --arg version "$release" --arg boot "$boot" --arg status "$status" --argjson started "$started" --argjson at "$now" --argjson pid "$pid" --argjson rc "$rc" \
      '$old+{schema:1,name:$name,scriptVersion:$version,boot:$boot,executionStatus:$status,startedAt:$started,observedAt:$at,pid:$pid,processStart:$processStart,lastExitCode:$rc} |
       if $status!="RUNNING" then .finishedAt=$at|.durationSeconds=($at-$started)|.lastCompletedAt=$at|if $rc==0 then .lastSuccessAt=$at else . end
       else .previousRun={startedAt:$old.startedAt,finishedAt:$old.finishedAt,status:$old.executionStatus,exitCode:$old.lastExitCode,durationSeconds:$old.durationSeconds}|.finishedAt=null|.durationSeconds=null|.lastExitCode=null end' >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$file" || return 1
    local persistent="${USR_OPS_EXECUTION_PERSISTENT_ROOT:-/mnt/vault/cloud/logs/script/user_scripts_status/execution}" fd export_fd
    mountpoint -q "${USR_OPS_VAULT_MOUNT:-/mnt/vault}" || return 0
    [[ ! -L "$persistent" && $(realpath -m "$persistent") == "$persistent" ]] || return 1
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}";flock -s -n "$export_fd" || return 0
    mkdir -p "$persistent" || return 1
    tmp=$(mktemp "$persistent/.execution.XXXXXX") || return 1
    cp "$file" "$tmp" && chmod 600 "$tmp" && mv "$tmp" "$persistent/$OPS_SCRIPT_ID.json"
)

usr_ops_supervise() {
    local script="$1" started pid='' interrupted='' rc=0 receipt_fd record_owner=false
    # Repository/fixture executions must never publish production evidence.
    # Explicit test roots opt into supervision for isolated regression checks.
    case "$script" in
      /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) ;;
      *) if [[ -z "${USR_OPS_EXECUTION_ROOT:-}" ]];then USR_OPS_SUPERVISED="$OPS_SCRIPT_ID" /bin/bash "$script";return $?;fi;;
    esac
    local execution_root="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}"
    if [[ ! -L "$execution_root" ]] && mkdir -p "$execution_root";then
        exec {receipt_fd}>"$execution_root/$OPS_SCRIPT_ID.lock"
        flock -n "$receipt_fd" && record_owner=true
    fi
    # Register forwarding before launch or receipt I/O. Background Bash may
    # inherit ignored SIGINT, so interactive cancellation uses its TERM cleanup.
    trap 'interrupted=TERM;[[ -z "$pid" ]] || kill -TERM "$pid" 2>/dev/null || true' TERM HUP
    trap 'interrupted=INT;[[ -z "$pid" ]] || kill -TERM "$pid" 2>/dev/null || true' INT
    started=$(date +%s)
    USR_OPS_SUPERVISED="$OPS_SCRIPT_ID" OPS_RUN_ID="${OPS_RUN_ID:-${started}_$$}" /bin/bash "$script" &
    pid=$!
    [[ -z "$interrupted" ]] || kill -TERM "$pid" 2>/dev/null || true
    [[ "$record_owner" != true ]] || usr_ops_execution_record start "$started" "$pid" || printf 'Execution receipt unavailable for %s; workflow continues.\n' "$OPS_SCRIPT_ID" >&2
    wait "$pid" || rc=$?
    # A signal can interrupt wait while the producer is still restoring state.
    if kill -0 "$pid" 2>/dev/null;then wait "$pid" || rc=$?;fi
    if [[ "$interrupted" == INT ]];then rc=130;elif [[ "$interrupted" == TERM ]];then rc=143;fi
    [[ "$record_owner" != true ]] || usr_ops_execution_record finish "$started" "$pid" "$rc" || printf 'Completion receipt unavailable for %s (exit=%s).\n' "$OPS_SCRIPT_ID" "$rc" >&2
    trap - TERM HUP INT
    return "$rc"
}
# END EMBEDDED OPERATIONS CONTRACT
# BEGIN STORAGE LAYOUT
# LOG_DIR/STATE_DIR settings remain owner-root handles.
# Category directories only; never migrate or delete producer data at runtime.
usr_ops_storage_prepare() {
    local root="$1" part mount old resolved pool suffix
    [[ "$root" == /*/* && "$root" != /mnt && "$root" != /mnt/vault && "$root" != /mnt/user && ! -L "$root" ]] || return 1
    if [[ "$root" == /mnt/* ]];then
        resolved=$(realpath -m -- "$root") || return 1
        if [[ "$resolved" != "$root" ]];then
            # Unraid exclusive shares expose a native /mnt/user/SHARE alias
            # to the same SHARE/rest beneath a mounted pool. No guessed path.
            [[ "$root" == /mnt/user/* && "$resolved" == /mnt/* && "$resolved" != /mnt/user/* ]] || return 1
            suffix=${root#/mnt/user/};pool=${resolved#/mnt/};pool=${pool%%/*}
            [[ "$resolved" == "/mnt/$pool/$suffix" ]] || return 1
        fi
        root="$resolved"
        mount=$(findmnt -rn -T "${root%/*}" -o TARGET) || return 1
        [[ "$mount" == /mnt/* ]] && mountpoint -q "$mount" || return 1
        # Restoring an older flat layout must never create a fresh empty journal.
        # Migration is explicit and coordinated, never attempted by a running job.
        for old in state.json state.json.gz policy.json recovery.json notification-state.json weekly-report-state.json automation-actions.json pack-actions.json action-budget.json host-health.json incidents.json arr/sonarr-state.json arr/radarr-state.json sab/pending-operations.json quarantine/pending-operations.json;do
            if [[ -e "$root/$old" || -L "$root/$old" ]];then
                printf 'Storage layout migration required: %s; existing state retained, workflow not started.\n' "$root/$old" >&2
                return 1
            fi
        done
    fi
    mkdir -p -- "$root" || return 1
    for part in state receipts reports logs cache archive;do
        [[ ! -L "$root/$part" && ( ! -e "$root/$part" || -d "$root/$part" ) ]] || return 1
        mkdir -p -- "$root/$part" || return 1
    done
    if [[ "${OPS_SCRIPT_ID:-}" == media_cleanup ]];then
        for part in state/arr state/sab receipts/arr receipts/sab reports/arr reports/sab cache/arr cache/sab;do
            [[ ! -L "$root/$part" && ( ! -e "$root/$part" || -d "$root/$part" ) ]] || return 1
            mkdir -p -- "$root/$part" || return 1
        done
    fi
}
# END STORAGE LAYOUT
# BEGIN SCHEDULED EXECUTION SUPERVISOR
if [[ "${BASH_SOURCE[0]}" == "$0" && $# == 0 && "${USR_OPS_SUPERVISED:-}" != "$OPS_SCRIPT_ID" ]];then
    sd_supervise "$0";exit $?
fi
# END SCHEDULED EXECUTION SUPERVISOR
# BEGIN EMBEDDED USER SCRIPTS CATALOG
# Shared read-only installed User Scripts and native schedule catalogue.
usr_scripts_catalog() {
    local file="$1" root="${2:-$(dirname "$1")/scripts}" mode="${3:-live}" mapping='{}' native default_cron
    command -v php >/dev/null || { printf '{"schema":1,"valid":false,"detail":"Native PHP runtime unavailable"}\n';return 1; }
    if [[ "$mode" == live ]];then
        native=$(timeout --kill-after=2 8 crontab -c /etc/cron.d -l 2>/dev/null) || native=''
        default_cron=$(timeout --kill-after=2 8 crontab -l 2>/dev/null) || default_cron=''
        native+=$'\n'"$default_cron"
        mapping=$(awk 'NF>=6 && $0 !~ /^[[:space:]]*#/ && /run-parts/ {
          for(i=6;i<=NF;i++)if($i ~ /^\/etc\/cron\.(hourly|daily|weekly|monthly)$/){name=$i;sub(/^.*\./,"",name);print name "\t" $1 " " $2 " " $3 " " $4 " " $5}
        }' <<<"$native" | jq -Rsc 'split("\n")|map(select(length>0)|split("\t")|{key:.[0],value:.[1]})|from_entries') || return 1
    fi
    php /dev/stdin "$file" "$root" "$mode" "$mapping" "${USER_SCRIPTS_RUNNING_ROOT:-/tmp/user.scripts/running}" <<'US_CATALOG_PHP'
<?php
try {
    [$file,$root,$mode,$mapping,$runningRoot]=array_slice($argv,1);
    $mapping=json_decode($mapping,true,512,JSON_THROW_ON_ERROR);
    if(is_link($file)||!is_file($file)||!is_readable($file)||is_link($root)||!is_dir($root)||!is_readable($root))throw new RuntimeException('Schedule file or scripts directory unavailable');
    $raw=file_get_contents($file);$decoded=json_decode($raw,false,512,JSON_THROW_ON_ERROR);
    if(!is_object($decoded))throw new RuntimeException('Schedule root must be an object');
    $data=json_decode($raw,true,512,JSON_THROW_ON_ERROR);$sha=hash('sha256',$raw);$st=stat($root);
    $prefix='/boot/config/plugins/user.scripts/scripts/';$legacy='/usr/local/emhttp/plugins/user.scripts/scripts/';$jobs=[];$installed=[];$roles=[];
    $dir=opendir($root);if(!$dir)throw new RuntimeException('Script inventory unreadable');
    while(($name=readdir($dir))!==false){
        if($name==='.'||$name==='..')continue;$path=$root.'/'.$name.'/script';
        if(is_file($path)&&!is_link($path)&&!is_link(dirname($path))){if(!is_readable($path))throw new RuntimeException('Installed script unreadable');$installed[]=$name;$head=file_get_contents($path,false,null,0,65536);$roles[$name]=preg_match('/^OPS_SCRIPT_ID="([a-z0-9_]+)"\s*$/m',$head,$m)?$m[1]:$name;}
    }closedir($dir);sort($installed);
    $runningNames=[];$uncertainNames=[];
    if($mode==='live'&&is_dir($runningRoot))foreach(glob($runningRoot.'/*')?:[] as $marker){
        $name=basename($marker);if(!is_file($marker)||is_link($marker)||filesize($marker)>64)continue;
        $pid=trim(file_get_contents($marker));if(!ctype_digit($pid)||(int)$pid<=1||!is_dir('/proc/'.$pid))continue;
        $cmd=@file_get_contents('/proc/'.$pid.'/cmdline');if($cmd===false){$uncertainNames[]=$name;continue;}
        if(in_array('/tmp/user.scripts/tmpScripts/'.$name.'/script',explode("\0",$cmd),true)&&str_contains($cmd,'startBackground.php'))$runningNames[]=$name;
    }
    foreach($data as $key=>$entry){
        if(!is_array($entry)||!is_string($entry['frequency']??null))throw new RuntimeException('Schedule entry schema invalid');
        $path=$entry['script']??$key;if(!is_string($path))throw new RuntimeException('Script reference invalid');
        if(str_starts_with($path,$legacy))$path=$prefix.substr($path,strlen($legacy));
        if(!str_starts_with($path,$prefix)||!str_ends_with($path,'/script'))throw new RuntimeException('Script reference outside User Scripts');
        $name=substr($path,strlen($prefix),-strlen('/script'));
        if($name===''||$name==='.'||$name==='..'||preg_match('~[/\\\\\x00-\x1f]~',$name))throw new RuntimeException('Unsafe script name');
        if(str_starts_with((string)$key,$prefix)&&$key!==$path)throw new RuntimeException('Ambiguous schedule key/script identity');
        $physical=$root.'/'.$name.'/script';$present=is_file($physical)&&!is_link($physical)&&!is_link(dirname($physical));
        if((file_exists($physical)||is_link($physical))&&!$present)throw new RuntimeException('Unsupported script file type');
        if($present&&!is_readable($physical))throw new RuntimeException('Script file unreadable');
        $frequency=strtolower(trim($entry['frequency']));$enabled=!in_array($frequency,['','disabled'],true);$event=in_array($frequency,['boot','start','stop'],true);$cron=null;
        if($frequency==='custom'){
            if(!is_string($entry['custom']??null))throw new RuntimeException('Custom schedule missing');
            $value=trim($entry['custom']);$macros=['@hourly'=>'0 * * * *','@daily'=>'0 0 * * *','@midnight'=>'0 0 * * *','@weekly'=>'0 0 * * 0','@monthly'=>'0 0 1 * *','@yearly'=>'0 0 1 1 *','@annually'=>'0 0 1 1 *'];
            if($value==='')$enabled=false;elseif($value==='@reboot')$event=true;else {
                $value=$macros[$value]??$value;$fields=preg_split('/\s+/',$value);
                if(count($fields)!==5||preg_match('~[^0-9A-Za-z*,/\-\s]~',$value))throw new RuntimeException('Custom cron syntax invalid');
                $months=['jan'=>1,'feb'=>2,'mar'=>3,'apr'=>4,'may'=>5,'jun'=>6,'jul'=>7,'aug'=>8,'sep'=>9,'oct'=>10,'nov'=>11,'dec'=>12];$days=['sun'=>0,'mon'=>1,'tue'=>2,'wed'=>3,'thu'=>4,'fri'=>5,'sat'=>6];
                foreach([3=>$months,4=>$days] as $i=>$names)$fields[$i]=preg_replace_callback('/[A-Za-z]+/',function($m)use($names){$n=strtolower($m[0]);if(!isset($names[$n]))throw new RuntimeException('Unknown cron name');return (string)$names[$n];},$fields[$i]);
                foreach([[0,59],[0,23],[1,31],[1,12],[0,7]] as $i=>$limits){foreach(explode(',',$fields[$i]) as $part){if(!preg_match('~^(\\*|[0-9]+(?:-[0-9]+)?)(?:/([0-9]+))?$~D',$part,$q))throw new RuntimeException('Invalid cron field');if(isset($q[2])&&(int)$q[2]<1)throw new RuntimeException('Invalid cron step');if($q[1]!=='*'){$r=explode('-',$q[1]);if((int)$r[0]<$limits[0]||(int)end($r)>$limits[1]||(int)$r[0]>(int)end($r))throw new RuntimeException('Invalid cron range');}}}
                $cron=implode(' ',$fields);
            }
        }elseif(in_array($frequency,['hourly','daily','weekly','monthly'],true))$cron=$mapping[$frequency]??null;
        elseif($enabled&&!$event)throw new RuntimeException('Unknown native schedule frequency');
        $running=in_array($name,$runningNames,true);$unknown=in_array($name,$uncertainNames,true);
        $job=['name'=>$name,'role'=>$roles[$name]??$name,'path'=>$path,'physicalPath'=>$physical,'keys'=>[(string)$key],'present'=>$present,'enabled'=>$enabled,'frequency'=>$frequency,'cron'=>$cron,'event'=>$event,'running'=>$running,'runningUnknown'=>$unknown];
        if(isset($jobs[$path])){foreach(['frequency','cron','event'] as $field)if($jobs[$path][$field]!==$job[$field])throw new RuntimeException('Conflicting duplicate schedule references');$job['keys']=array_merge($jobs[$path]['keys'],$job['keys']);}
        $jobs[$path]=$job;
    }
    if(hash_file('sha256',$file)!==$sha)throw new RuntimeException('Schedule changed during inventory');
    echo json_encode(['schema'=>1,'valid'=>true,'source'=>$file,'sourceSha256'=>$sha,'rootIdentity'=>$st['dev'].':'.$st['ino'],'scriptsRoot'=>$root,'roles'=>(object)$roles,'runningNames'=>$runningNames,'uncertainRunningNames'=>$uncertainNames,'observedAt'=>time(),'installed'=>$installed,'jobs'=>(object)$jobs],JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR);
} catch(Throwable $e) {
    echo json_encode(['schema'=>1,'valid'=>false,'detail'=>$e->getMessage()]);exit(1);
}
US_CATALOG_PHP
}

usr_scripts_due_window() {
    php /dev/stdin "$1" "$2" "$3" "${4:-0}" "${5:-288000}" <<'US_DUE_PHP'
<?php
try {
    [$file,$role,$now,$grace,$fallback]=array_slice($argv,1);$now=(int)$now;$grace=(int)$grace;$fallback=(int)$fallback;
    $c=json_decode(file_get_contents($file),true,512,JSON_THROW_ON_ERROR);
    if(($c['valid']??false)!==true)throw new RuntimeException('Script catalogue unavailable');
    $jobs=array_values(array_filter($c['jobs'],fn($j)=>($j['role']===$role||$j['name']===$role)&&$j['present']&&$j['enabled']));
    if(count($jobs)!==1)throw new RuntimeException('Required job '.$role.' is absent, disabled or ambiguous; configure replacement protection. Existing backup data retained');
    $job=$jobs[0];if($job['event']){echo json_encode(['cutoff'=>$now-$fallback,'source'=>'Event-only job; existing freshness requirement retained']);exit;}
    if(!$job['cron'])throw new RuntimeException('Native job timing unavailable');
    $f=preg_split('/\s+/',$job['cron']);
    function dueValues($expr,$lo,$hi){$out=[];foreach(explode(',',$expr) as $part){if(!preg_match('~^(\*|[0-9]+(?:-[0-9]+)?)(?:/([0-9]+))?$~D',$part,$m))throw new RuntimeException('Invalid cron field');$step=isset($m[2])?(int)$m[2]:1;if($step<1)throw new RuntimeException('Invalid cron step');if($m[1]==='*'){$a=$lo;$b=$hi;}elseif(str_contains($m[1],'-')){[$a,$b]=array_map('intval',explode('-',$m[1]));}else{$a=(int)$m[1];$b=isset($m[2])?$hi:$a;}if($a<$lo||$b>$hi||$b<$a)throw new RuntimeException('Invalid cron range');for($v=$a;$v<=$b;$v+=$step)$out[$v]=true;}return array_keys($out);}
    $mins=dueValues($f[0],0,59);$hours=dueValues($f[1],0,23);$dom=dueValues($f[2],1,31);$months=dueValues($f[3],1,12);$dow=dueValues($f[4],0,7);if(in_array(7,$dow,true))$dow[]=0;
    rsort($mins);rsort($hours);$zone=new DateTimeZone('Asia/Singapore');$day=(new DateTimeImmutable('@'.$now))->setTimezone($zone)->setTime(0,0);$due=[];
    for($d=0;$d<800&&count($due)<2;$d++,$day=$day->modify('-1 day')){if(!in_array((int)$day->format('n'),$months,true))continue;$dm=in_array((int)$day->format('j'),$dom,true);$dw=in_array((int)$day->format('w'),$dow,true);$match=!str_starts_with($f[2],'*')&&!str_starts_with($f[4],'*')?($dm||$dw):($dm&&$dw);if(!$match)continue;foreach($hours as $h)foreach($mins as $m){$at=$day->setTime($h,$m)->getTimestamp();if($at<=$now-$grace){$due[]=$at;if(count($due)===2)break 2;}}}
    if(count($due)!==2)throw new RuntimeException('Recurring cadence could not be established');
    echo json_encode(['cutoff'=>$due[1],'lastDue'=>$due[0],'source'=>'User Scripts cron '.$job['cron'].'; one delayed run and '.($grace%3600===0?($grace/3600).'h':($grace%60===0?($grace/60).'min':$grace.'s')).' finish grace allowed']);
} catch(Throwable $e){echo json_encode(['valid'=>false,'source'=>$e->getMessage()]);exit(1);}
US_DUE_PHP
}

usr_scripts_reconcile() {
    local file="$1" root="$2" actor="$3" now="${4:-$(date +%s)}" catalog fd export_fd rc=0
    mountpoint -q "${USER_SCRIPTS_BOOT_MOUNT:-/boot}" && mountpoint -q "${USER_SCRIPTS_VAULT_MOUNT:-/mnt/vault}" || { printf '{"valid":true,"deferred":true,"detail":"Required mounts unavailable; schedule files preserved","events":[]}\n';return 0; }
    exec {fd}>"${USER_SCRIPTS_REGISTRY_LOCK:-/run/user-scripts-schedule-registry.lock}" || return 1
    if ! flock -n "$fd";then exec {fd}>&-;printf '{"valid":true,"deferred":true,"events":[]}\n';return 0;fi
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || { exec {fd}>&-;return 1; }
    if ! flock -s -n "$export_fd";then exec {fd}>&-;exec {export_fd}>&-;printf '{"valid":true,"deferred":true,"detail":"State export active; schedule files preserved","events":[]}\n';return 0;fi
    catalog=$(mktemp /tmp/user-script-catalog.XXXXXX) || { exec {fd}>&-;exec {export_fd}>&-;return 1; }
    if ! usr_scripts_catalog "$file" "$root" >"$catalog";then cat "$catalog";rm -f "$catalog";exec {fd}>&-;exec {export_fd}>&-;return 1;fi
    php /dev/stdin "$catalog" "$actor" "$now" "${USER_SCRIPTS_REGISTRY_FILE:-/run/user-scripts-schedule-registry.json}" "${USER_SCRIPTS_RUNTIME_SCHEDULE:-/tmp/user.scripts/schedule.json}" "${USER_SCRIPTS_CUSTOM_CRON:-$(dirname "$file")/customSchedule.cron}" "${USER_SCRIPTS_SCHEDULE_ROLLBACK:-/mnt/vault/backup/script_deployments/user-scripts-schedule.previous.json}" <<'US_RECONCILE_PHP'
<?php
try {
    [$catPath,$actor,$now,$statePath,$runtime,$cronPath,$rollback]=array_slice($argv,1);$now=(int)$now;
    $c=json_decode(file_get_contents($catPath),true,512,JSON_THROW_ON_ERROR);$file=$c['source'];$root=$c['scriptsRoot'];
    if($actor==='docker_service_watchdog')foreach($c['jobs'] as $job)if($job['role']==='system_update_coordinator'&&$job['present']&&$job['enabled']){echo json_encode(['valid'=>true,'delegated'=>true,'events'=>[]]);exit;}
    foreach([$file,$runtime,$cronPath,$statePath,$rollback] as $path)if(is_link($path))throw new RuntimeException('Symlink schedule/state path refused');
    $boot=file_get_contents($file);if(hash('sha256',$boot)!==$c['sourceSha256'])throw new RuntimeException('Schedule changed during observation; retry');
    $runtimeRaw=is_file($runtime)?file_get_contents($runtime):null;$cronRaw=is_file($cronPath)?file_get_contents($cronPath):null;
    $fingerprint=hash('sha256',$boot."\0".($runtimeRaw??'MISSING')."\0".($cronRaw??'MISSING')."\0".$c['rootIdentity']);
    $bootId=trim(file_get_contents('/proc/sys/kernel/random/boot_id'));
    $state=is_file($statePath)?json_decode(file_get_contents($statePath),true,512,JSON_THROW_ON_ERROR):['schema'=>1,'events'=>[]];
    if(($state['schema']??0)!==1)throw new RuntimeException('Schedule registry state invalid; original files preserved');
    if(($state['boot']??'')!==$bootId)$state=['schema'=>1,'events'=>[]];
    $same=($state['fingerprint']??'')===$fingerprint;
    $observations=$same?($state['observations']??1):1;$last=$same?($state['lastObserved']??$now):$now;
    if($same&&$now-$last>=60){$observations=min(2,$observations+1);$last=$now;}
    $state['boot']=$bootId;$state['fingerprint']=$fingerprint;$state['observations']=$observations;$state['lastObserved']=$last;
    $priorKnown=$state['knownScripts']??[];$known=$priorKnown;$retired=[];
    if($observations>=2)foreach($known as $name=>$role){if(!in_array($name,$c['installed'],true)&&!in_array($name,$c['runningNames'],true)&&!in_array($name,$c['uncertainRunningNames'],true)){$retired[]=$name;unset($known[$name]);}}
    foreach($c['roles'] as $name=>$role)$known[$name]=$role;
    $state['knownScripts']=(object)$known;
    $data=json_decode($boot,true,512,JSON_THROW_ON_ERROR);$bootObject=json_decode($boot,false,512,JSON_THROW_ON_ERROR);$removed=[];
    if($observations>=2)foreach($c['jobs'] as $job){
      if($job['present']||$job['running']||$job['runningUnknown'])continue;
      if(!preg_match('/^[A-Za-z0-9_.-]+$/D',$job['name']))continue;
      if(file_exists($job['physicalPath'])||is_link($job['physicalPath']))continue;
      foreach($job['keys'] as $key){unset($data[$key]);unset($bootObject->{$key});}$removed[]=$job['name'];
    }
    $desiredBoot=$removed?json_encode($bootObject,JSON_PRETTY_PRINT|JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR):$boot;
    $managed='';
    foreach($c['jobs'] as $job){
      if(in_array($job['name'],$removed,true)||!$job['enabled']||$job['frequency']!=='custom')continue;
      $entry=$data[$job['keys'][0]]??null;if(!$entry)continue;$custom=trim($entry['custom']);if($custom==='')continue;
      $path=$entry['script']??$job['path'];if(!preg_match('~^/[A-Za-z0-9_./-]+$~D',$path))$path=escapeshellarg($path);
      $managed.=$custom.' /usr/local/emhttp/plugins/user.scripts/startCustom.php '.$path." > /dev/null 2>&1\n";
    }
    // Preserve unrelated manual lines; rewrite only this native generated section.
    $extra='';foreach(explode("\n",$cronRaw??'') as $line){if(trim($line)===''||str_starts_with($line,'# Generated cron schedule for user.scripts'))continue;if(!str_starts_with(ltrim($line),'#')&&str_contains($line,'/usr/local/emhttp/plugins/user.scripts/startCustom.php'))continue;$extra.=$line."\n";}
    $desiredCron=$managed!==''||$extra!==''?"# Generated cron schedule for user.scripts\n".$managed.$extra."\n":null;
    $changes=[];if($desiredBoot!==$boot)$changes[$file]=$desiredBoot;if($runtimeRaw!==$desiredBoot)$changes[$runtime]=$desiredBoot;if($cronRaw!==$desiredCron)$changes[$cronPath]=$desiredCron;
    $changed=false;$cronChanged=false;
    function atomicFile($path,$content,$mode=0600){$tmp=tempnam(dirname($path),'.schedule.');if($tmp===false)throw new RuntimeException('Schedule staging failed');$h=fopen($tmp,'wb');if(!$h||fwrite($h,$content)!==strlen($content)){@unlink($tmp);throw new RuntimeException('Schedule write failed');}fflush($h);if(function_exists('fsync'))fsync($h);fclose($h);chmod($tmp,$mode);if(!rename($tmp,$path)){@unlink($tmp);throw new RuntimeException('Schedule publish failed');}}
    if(count($state['events']??[])>=200){$changes=[];$retired=[];$state['knownScripts']=(object)$priorKnown;} // Preserve pending actions; caller drains the outbox first.
    if($changes&&$observations>=2){
      if(!is_dir(dirname($runtime))||!is_dir(dirname($rollback)))throw new RuntimeException('Native runtime/rollback directory unavailable');
      if(hash_file('sha256',$file)!==$c['sourceSha256']||(is_file($runtime)?file_get_contents($runtime):null)!==$runtimeRaw||(is_file($cronPath)?file_get_contents($cronPath):null)!==$cronRaw)throw new RuntimeException('Concurrent schedule edit detected; retry without overwrite');
      foreach($removed as $name)if(file_exists($root.'/'.$name.'/script'))throw new RuntimeException('Script reappeared; retirement cancelled');
      atomicFile($rollback,json_encode(['schema'=>1,'at'=>$now,'source'=>$file,'persistent'=>base64_encode($boot),'runtime'=>$runtimeRaw===null?null:base64_encode($runtimeRaw),'customCron'=>$cronRaw===null?null:base64_encode($cronRaw),'removed'=>$removed],JSON_THROW_ON_ERROR));
      foreach($changes as $path=>$bytes){if($bytes===null){if(is_file($path)&&!unlink($path))throw new RuntimeException('Empty native cron could not be removed');}else{ $mode=is_file($path)?(fileperms($path)&0777):0644;atomicFile($path,$bytes,$mode); }if($path===$cronPath)$cronChanged=true;}
      $changed=true;$state['observations']=0;$state['cronReloadPending']=$cronChanged||($state['cronReloadPending']??false);
    }
    if($changed||$retired){
      $id=hash('sha256',$now.':'.$fingerprint.':'.$desiredBoot.':'.implode(',',$retired));
      $state['events'][]=['id'=>$id,'at'=>$now,'actor'=>$actor,'removed'=>array_values(array_unique(array_merge($removed,$retired))),'pruned'=>$removed,'runtimeSynced'=>array_key_exists($runtime,$changes),'cronUpdated'=>$cronChanged];
    }
    atomicFile($statePath,json_encode($state,JSON_THROW_ON_ERROR));
    echo json_encode(['valid'=>true,'changed'=>$changed,'events'=>$state['events']??[],'cronReloadPending'=>$state['cronReloadPending']??false]);
} catch(Throwable $e){echo json_encode(['valid'=>false,'detail'=>$e->getMessage(),'events'=>[]]);exit(1);}
US_RECONCILE_PHP
    rc=$?
    rm -f -- "$catalog"
    exec {fd}>&-;exec {export_fd}>&-
    return "$rc"
}

usr_scripts_registry_ack() {
    local ids="$1" reload="${2:-false}" fd state="${USER_SCRIPTS_REGISTRY_FILE:-/run/user-scripts-schedule-registry.json}" tmp rc=0
    exec {fd}>"${USER_SCRIPTS_REGISTRY_LOCK:-/run/user-scripts-schedule-registry.lock}" || return 1
    flock -w 5 "$fd" || { exec {fd}>&-;return 1; }
    tmp=$(mktemp "$(dirname "$state")/.schedule-registry.XXXXXX") || { exec {fd}>&-;return 1; }
    jq --argjson ids "$ids" --argjson reload "$reload" '.events|=map(select(.id as $id|($ids|index($id))==null)) | if $reload then .cronReloadPending=false else . end' "$state" >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$state" || rc=$?
    rm -f -- "$tmp";exec {fd}>&-;return "$rc"
}
# END EMBEDDED USER SCRIPTS CATALOG
set -uo pipefail
umask 077

###############################################################################
# CONFIGURATION
###############################################################################
# name|HTTP endpoint (optional)|always/on-demand|restart permission (0/1)
# Profiles apply only while installed; confirmed removal retires old monitoring.
# on-demand containers may stop normally without an availability failure.
SERVICE_SPECS=(
    "plex-media-server||always|1"
    "plex-media||always|1"
    "sonarr|http://192.168.50.4:8989/ping|always|1"
    "radarr|http://192.168.50.4:7878/ping|always|1"
    "sabnzbd|http://192.168.50.4:8080/|always|1"
    "qbittorrent|https://qbittorrent.taila4be9.ts.net/api/v2/app/version|always|0"
    "kometa||always|1"
    "recyclarr||always|0"
    "imagemaid||always|0"
    "metafusion||always|1"
    "bazarr||always|1"
    "tautulli||always|0"
    "seerr||always|1"
    "prowlarr||always|1"
    "lumunarr||always|0"
)
# Exact names win; aliases are used only if the primary is absent. If both
# exist the additional container is reported as unclassified, never ignored.
CONTAINER_ALIASES=("kometa|lometa" "tautulli|tautilli")
EXTERNAL_SERVICES=(pihole) # Owned by dns_redundancy_watchdog.sh.
DISABLED_SERVICES=()       # Explicitly ignored, intentionally disabled services.
DISCOVER_UNCLASSIFIED=true
# profile|max completion age hours|max runtime hours|evidence source
# Actual schedule + grace: weekly ImageMaid -> 192h; four-hour jobs -> 6h.
# Recyclarr: Wed/Sun 06:00; longest gap 96h + 24h grace, two successes per 8 days.
# Sources: runlog:/container/path (Kometa/ImageMaid full native run logs);
# native:/container/path (Metafusion); log:/container/path; a host JSON
# receipt; or docker (one-shot containers only). Change log paths to your mounts.
JOB_RULES=(
    "imagemaid|192|24|runlog:/config/logs/imagemaid.log"
    "kometa|6|24|runlog:/config/logs/meta.log"
    "metafusion|6|24|native:/tmp/metafusion-status.json"
    "recyclarr|120|24|dockerlogs"
)
JOB_FREQUENCY_RULES=("recyclarr|2|192") # profile|min successful runs|rolling hours
JOB_READ_MAX_BYTES=262144
# Stream new native-log bytes only; allow a 70 MB Kometa run plus rotation
# catch-up without copying the log to vault or RAM. Backlogs resume next scan.
JOB_LOG_SCAN_MAX_BYTES=$((128 * 1024 * 1024))
REQUIRE_VERIFIED_JOB_SUCCESS=true
# Weekly audit owns routine processing warnings/errors when its per-producer
# evidence/deadline handoff is healthy. Availability/fatal/deadline alerts stay here.
KOMETA_WEEKLY_REPORTING=true
STACK_WEEKLY_REPORTING=true
MEDIA_STACK_REPORT_STATE="/mnt/vault/cloud/logs/script/media_stack_report/state/weekly-report-state.json"
RECYCLARR_JOB_COMMAND="/cron.sh"
RECYCLARR_JOB_POSITION=0
# profile|container TCP port|readiness path|validation type|expected body
# Override an explicit URL in SERVICE_SPECS for custom paths/ports. Otherwise
# published-port mappings or a custom Docker IP are inspected, not guessed.
PROBE_RULES=(
    "plex-media-server|32400|/identity|plex|"
    "plex-media|32400|/identity|plex|"
    "sonarr|8989|/ping|ping|"
    "radarr|7878|/ping|ping|"
    "prowlarr|9696|/ping|ping|"
    "qbittorrent|8080|/api/v2/app/version|version|"
    "seerr|5055|/api/v1/status|version-json|"
    # Web UI recognition verifies identity/reachability only, not backend health.
    "sabnzbd|8080|/|recognize|SABnzbd"
    "bazarr|6767|/|recognize|[Bb]azarr"
    "tautulli|8181|/|recognize|[Tt]autulli"
)
DOCKER_HOST_IP="192.168.50.4"
# profile|exact hostname|TCP port|verified IPv4 address
# Per-request DNS overrides; HTTPS still validates the URL hostname/certificate.
# Hubble cannot resolve this MagicDNS name, but this Tailscale route returned
#.0/HTTP 200. Update/remove the entry if the Tailscale node is recreated.
# These overrides never change system DNS, Docker ports, or VPN configuration.
PROBE_ADDRESS_OVERRIDES=(
    "qbittorrent|qbittorrent.taila4be9.ts.net|443|100.64.251.79"
)
# Read-only VPN evidence for Hubble's Tailscale/Mullvad qBittorrent setup.
# Verify the node ID again if you deliberately change Mullvad location/node.
# Canary requests are tiny HTTPS requests from inside the container; they do
# not read media, edit application settings, or infer privacy from Web UI health.
VPN_EGRESS_CHECK_ENABLED=true
VPN_CONTAINER="qbittorrent"
VPN_EXPECTED_INTERFACE="tailscale0"
VPN_EXPECTED_EXIT_NODE_ID="n4voE47CNTRL"
# Optional per-container files: NAME.headers (curl header-file syntax) and
# NAME.cookies (Netscape cookie jar). Credentials are never printed or placed
# on curl's command line. Supply qBittorrent auth for its protected API.
PROBE_AUTH_DIR="/mnt/vault/cloud/logs/script/docker_service_watchdog/probe-auth"
PROBE_MAX_BYTES=65536
PROBE_UI_MAX_BYTES=1048576 # Bounded web UI recognition needs more than API JSON.
PROBE_MAX_REDIRECTS=3     # Same-origin redirects for UI recognition only.
PROBE_MAX_ROUTES=3        # qBittorrent only: metadata-proven host/loopback/IP.
SHARED_FAILURE_THRESHOLD=3
FLAP_WINDOW_SECONDS=3600
FLAP_TRANSITION_THRESHOLD=4
FLAP_STABLE_SECONDS=1800
HEARTBEAT_FILE="/run/docker-service-watchdog/heartbeat.json"
UPTIME_FILE="/proc/uptime"
VAULT_MOUNT="/mnt/vault"
STATE_DIR="/mnt/vault/cloud/logs/script/docker_service_watchdog"
STATE_FILE="$STATE_DIR/state/state.json"
STATUS_DIR="/mnt/vault/cloud/logs/script/user_scripts_status"
LOG_FILE="$STATE_DIR/logs/docker-service-watchdog.log"
LOG_MAX_BYTES=$((1024 * 1024))
LOCK_FILE="/run/docker_service_watchdog.lock"
NOTIFY_BIN="/usr/local/emhttp/webGui/scripts/notify"
COMMAND_TIMEOUT_SECONDS=20
HTTP_CONNECT_TIMEOUT=4
HTTP_MAX_TIME=10
BOOT_GRACE_SECONDS=300
CONTAINER_GRACE_SECONDS=120
FAILURE_CONFIRM_SCANS=2
RECOVERY_CONFIRM_SCANS=2
CHECK_LOG_SIZE=true
LOG_SIZE_WARNING_BYTES=$((1024 * 1024 * 1024))
# A maintenance lease suppresses availability observations AND restart actions.
# backup_cache_appdata.sh and media_plex_dbrepair.sh write independent leases here. A shared
# per-container lock serializes lease creation against watchdog recovery.
DOCKER_MAINTENANCE_DIR="${DOCKER_MAINTENANCE_DIR:-/run/docker-service-maintenance}"
MAX_MAINTENANCE_SECONDS=86400
AUTO_RESTART=true
RECOVER_UNEXPECTED_EXITS=true    # Only known running always-on containers with die events.
STOP_EVENT_MAX_AGE_SECONDS=3600
CONSECUTIVE_FAILURES_BEFORE_RESTART=3
RESTART_COOLDOWN_SECONDS=21600
RESTART_BUDGET_WINDOW_SECONDS=86400
MAX_RESTART_ATTEMPTS=2
RECOVERY_TIMEOUT_SECONDS=90
RECOVERY_POLL_SECONDS=5

###############################################################################
# RUNTIME AND DURABLE STATE
###############################################################################
NOW="$(date +%s)"
BOOT_ID="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || printf unknown)"
TMP_DIR=""
STATE_WORK=""
RECOVERY_SAFE=true
declare -A SEEN=() FROZEN=() FROZEN_KEYS=() RECOVERY_BLOCKED=() PROFILE_BY_NAME=() PROBE_FAILURES=()
EFFECTIVE_SPECS=()
RECOVERY_CANDIDATES=()
SHARED_FAILURE=false
PROBE_RESULT=""
PROBE_MESSAGE=""
EXECUTION_COMPLETE=false
HEARTBEAT_STARTED=false

heartbeat_event() {
    local event="$1" rc="${2:-0}" fd temp existing='{}' now
    now="$(date +%s)"
    mkdir -p -- "${HEARTBEAT_FILE%/*}" || return 1
    exec {fd}>"$HEARTBEAT_FILE.lock" || return 1
    flock -w 2 "$fd" || { exec {fd}>&-; return 1; }
    if [[ -f "$HEARTBEAT_FILE" ]] && jq -e 'type == "object"' "$HEARTBEAT_FILE" >/dev/null 2>&1; then existing="$(cat "$HEARTBEAT_FILE")"; fi
    temp="$(mktemp "${HEARTBEAT_FILE%/*}/.heartbeat.XXXXXX")" || { exec {fd}>&-; return 1; }
    jq -n --argjson old "$existing" --arg boot "$BOOT_ID" --arg event "$event" --argjson now "$now" \
        --argjson pid "$$" --argjson rc "$rc" --argjson complete "$EXECUTION_COMPLETE" '
        (if $old.boot == $boot then $old else {boot:$boot,firstSeen:$now,lastSuccessful:0,failures:0,lockSkips:0} end) |
        .version=1 |
        if $event == "start" then .started=$now | .pid=$pid | .phase="running"
        elif $event == "skip" then .lastSkipped=$now | .lockSkips += 1
        else .finished=$now | .exitCode=$rc | .phase="completed" | .executionComplete=$complete |
            if $complete then .lastSuccessful=$now | .failures=0 else .failures += 1 end end' >"$temp" &&
        mv -f -- "$temp" "$HEARTBEAT_FILE"
    local result=$?
    [[ "$result" == 0 ]] || rm -f -- "$temp"
    exec {fd}>&-
    return "$result"
}

finish_watchdog() {
    local rc="$1"
    trap - EXIT
    if [[ "$HEARTBEAT_STARTED" == true ]]; then heartbeat_event finish "$rc" || rc=1; fi
    cleanup
    exit "$rc"
}

log() {
    local level="$1" line size
    local LC_ALL=C
    shift
    line=$(usr_ops_log_line "$level" MAIN "$*")
    (( ${#line} <= 4096 )) || line="${line:0:4070} ... [line truncated]"
    printf '%s\n' "$line"
    size="$(stat -c %s "$LOG_FILE" 2>/dev/null || printf 0)"
    if (( size + ${#line} + 1 > LOG_MAX_BYTES )); then
        mv -f -- "$LOG_FILE" "$LOG_FILE.1" || return 1
    fi
    printf '%s\n' "$line" >>"$LOG_FILE"
}

docker_cmd() { timeout --signal=TERM --kill-after=5 "$COMMAND_TIMEOUT_SECONDS" docker "$@"; }
cleanup() { [[ -z "$TMP_DIR" ]] || rm -rf -- "$TMP_DIR"; }

bound_existing_logs() {
    local file size tmp
    for file in "$LOG_FILE" "$LOG_FILE.1"; do
        [[ -f "$file" ]] || continue
        size="$(stat -c %s "$file")" || return 1
        if (( size > LOG_MAX_BYTES )); then
            tmp="$(mktemp "$STATE_DIR/.log-tail.XXXXXX")" || return 1
            command tail "-c$LOG_MAX_BYTES" -- "$file" >"$tmp" && mv -f -- "$tmp" "$file" || { rm -f -- "$tmp"; return 1; }
        fi
    done
}

state_valid() {
    jq -e '.version == 2 and (.services | type == "object" and all(.[];
            (.id | type == "string") and (.oom | type == "boolean") and
            (.restartCount | type == "number" and . >= 0 and . == floor) and
            (.failures | type == "number" and . >= 0 and . == floor))) and
        (.recovery | type == "object" and all(.[];
            (.attempts | type == "number" and . >= 0 and . == floor) and
            (.last | type == "number" and . >= 0 and . == floor) and
            (.window | type == "number" and . >= 0 and . == floor))) and
        (.observations | type == "object" and all(.[];
            (.bad | type == "number" and . >= 0 and . == floor) and
            (.good | type == "number" and . >= 0 and . == floor) and
            (.first | type == "number" and . >= 0 and . == floor) and
            (.active | type == "boolean") and (.message | type == "string") and
            (.severity == "CRITICAL" or .severity == "WARNING"))) and
        (.notification | type == "object") and
        ((.jobs // {}) | type == "object" and all(.[];
            (.firstSeen | type == "number" and . >= 0 and . == floor) and
            (.started | type == "number" and . >= 0 and . == floor) and
            (.finished | type == "number" and . >= 0 and . == floor) and
            (.success | type == "number" and . >= 0 and . == floor) and
            (.scanned | type == "number" and . >= 0 and . == floor) and (.result | type == "string") and
            ((.history // []) | type == "array" and all(.[]; type == "number" and . >= 0 and . == floor)) and
            ((.logState // {}) | type == "object" and (if has("containerId") then
                (.containerId | type == "string") and (.start | type == "number" and . >= 0 and . == floor) and
                (.iteration | type == "string" and test("^[0-9]*$")) and
                (.failed | type == "boolean") and (.seen | type == "boolean") and (.open | type == "boolean")
                else . == {} end)) and ((.runLog // {}) | type == "object"))) and
        ((.flapping // {}) | type == "object" and all(.[];
            (.down | type == "boolean") and (.unstable | type == "boolean") and
            (.last | type == "number" and . >= 0 and . == floor) and
            (.history | type == "array" and all(.[]; type == "number" and . >= 0 and . == floor)))) and
        (.notification.issues | type == "object" and all(.[]; . == "CRITICAL" or . == "WARNING"))' "$1" >/dev/null 2>&1
}

save_state() {
    local next
    next="$(mktemp "$STATE_DIR/.state.XXXXXX")" || return 1
    cp -- "$STATE_WORK" "$next" && state_valid "$next" && mv -f -- "$next" "$STATE_FILE" || { rm -f -- "$next"; return 1; }
}

mutate() {
    local next="$TMP_DIR/next.json"
    jq "$@" "$STATE_WORK" >"$next" && mv -f -- "$next" "$STATE_WORK"
}

load_state() {
    if state_valid "$STATE_FILE"; then
        cp -- "$STATE_FILE" "$STATE_WORK" || return 1
        cp -- "$STATE_FILE" "$STATE_FILE.bak" || return 1
    elif [[ -e "$STATE_FILE" ]]; then
        RECOVERY_SAFE=false
        cp -- "$STATE_FILE" "$STATE_FILE.invalid" || return 1
        if state_valid "$STATE_FILE.bak"; then
            cp -- "$STATE_FILE.bak" "$STATE_WORK" || return 1
        else
            printf '{"version":2,"services":{},"recovery":{},"observations":{},"notification":{"issues":{}}}\n' >"$STATE_WORK"
        fi
        observe monitor:state WARNING "State invalid or legacy schema; recovery disabled for this run; prior file retained as state.json.invalid" 1
    else
        RECOVERY_SAFE=false
        printf '{"version":2,"services":{},"recovery":{},"observations":{},"notification":{"issues":{}}}\n' >"$STATE_WORK"
    fi
    # Never carry scan counters or monotonic Docker restart counts across boots.
    if [[ "$(jq -r '.bootId // ""' "$STATE_WORK")" != "$BOOT_ID" ]]; then
        RECOVERY_SAFE=false
        mutate --arg boot "$BOOT_ID" '.bootId=$boot | .services={} | .observations |= with_entries(.value.bad=0 | .value.good=0)' || return 1
    fi
}

# Stable keys exclude counters, age, changing log size, and message text.
observe() {
    local key="$1" severity="$2" message="$3" threshold="${4:-$FAILURE_CONFIRM_SCANS}" evidence_identity="${5:-}"
    SEEN["$key"]=1
    log "$severity" "$key: $message" || return 1
    mutate --arg key "$key" --arg severity "$severity" --arg message "$message" --argjson now "$NOW" --argjson threshold "$threshold" --arg evidenceIdentity "$evidence_identity" '
        if $evidenceIdentity!="" and (.observations[$key].evidenceIdentity // "")!=$evidenceIdentity then
          (.observations[$key] // null) as $old |
          if $old!=null then .jobIncidentHistory=((.jobIncidentHistory // [])+[{key:$key,observation:$old,archivedAt:$now,reason:"New failed-run identity or initial run-scoped tracking"}]) else . end |
          .observations[$key]={bad:0,good:0,active:($old.active // false),first:$now,evidenceIdentity:$evidenceIdentity,runFinishedAt:($evidenceIdentity|split(":")|last|tonumber)}
        else . end |
        .observations[$key] = ((.observations[$key] // {bad:0,good:0,active:false,first:$now}) |
            .bad += 1 | .good=0 | .severity=$severity | .message=$message |
            .active = (.active or .bad >= $threshold))'
}

freeze_service_observations() {
    local name
    while IFS= read -r name; do FROZEN["$name"]=1; done < <(
        jq -r '.observations | keys[] | split(":")[0] | select(. != "monitor")' "$STATE_WORK"
    )
}

finish_observations() {
    local key service
    while IFS= read -r key; do
        [[ -z "${SEEN[$key]+yes}" ]] || continue
        service="${key%%:*}"
        [[ -z "${FROZEN[$service]+yes}" ]] || continue
        [[ -z "${FROZEN_KEYS[$key]+yes}" ]] || continue
        mutate --arg key "$key" --argjson threshold "$RECOVERY_CONFIRM_SCANS" '
            .observations[$key].bad=0 | .observations[$key].good += 1 |
            if .observations[$key].good >= $threshold then del(.observations[$key]) else . end' || return 1
    done < <(jq -r '.observations | keys[]' "$STATE_WORK")
}

###############################################################################
# EXPIRING MAINTENANCE LEASES
###############################################################################
# Blanket suppression is runtime driven, never inferred from the backup schedule.
# A dead owner, old boot or expired lease resumes monitoring and raises attention.
# BEGIN WATCHDOG APPDATA RECOVERY
# The backup owns stop/restart policy. The frequent watchdog only invokes its
# bounded recovery mode and reports the result; it never guesses journal IDs.
APPDATA_RECOVERY_HOLDS='{}'
BACKUP_EXCEPTION_NOTIFY=false
watchdog_appdata_recovery() {
    BACKUP_EXCEPTION_NOTIFY=false;APPDATA_RECOVERY_HOLDS='{}'
    local script="${APPDATA_BACKUP_SCRIPT:-/boot/config/plugins/user.scripts/scripts/backup_cache_appdata/script}" result rc=0 run
    [[ -f "$script" && ! -L "$script" ]] || return 0
    grep -q '^ad_status() {' "$script" && grep -Fq -- '--recovery-status)' "$script" || return 0
    result=$(timeout --kill-after=2 12 /bin/bash "$script" --recovery-status 2>/dev/null) || return 0
    jq -e '.schema==1 and (.present|type)=="boolean"' <<<"$result" >/dev/null || return 0
    jq -e '.present==true' <<<"$result" >/dev/null || return 0
    if jq -e '.status=="invalid"' <<<"$result" >/dev/null;then
      BACKUP_EXCEPTION_NOTIFY=true
      observe monitor:backup-recovery CRITICAL 'Appdata recovery journal invalid; automatic recovery withheld. Existing containers unchanged; inspect the saved recovery record.' 1
      return
    fi
    APPDATA_RECOVERY_HOLDS=$(jq -c '.holds // {}' <<<"$result") || APPDATA_RECOVERY_HOLDS='{}'
    if jq -e '.ownerAlive==true' <<<"$result" >/dev/null;then
      if jq -e '.overdue==true' <<<"$result" >/dev/null;then
        BACKUP_EXCEPTION_NOTIFY=true
        observe monitor:backup-overrun WARNING 'Appdata maintenance exceeded its configured recovery target. Backup continues under its live lease; no forced abort or restart. The next media cycle may be deferred.' 1 || return 1
      fi
      return 0
    fi
    if jq -e '.recoverable==true' <<<"$result" >/dev/null;then
      timeout --signal=TERM --kill-after=5 90 /bin/bash "$script" --recover-containers >"$TMP_DIR/appdata-recovery.json" 2>"$TMP_DIR/appdata-recovery.err" || rc=$?
      result=$(timeout --kill-after=2 12 /bin/bash "$script" --recovery-status 2>/dev/null) || result='{}'
      if jq -e '.ownerAlive==true' <<<"$result" >/dev/null && ((rc==75));then return 0;fi
      if ! jq -e '.schema==1 and .status=="complete"' <<<"$result" >/dev/null;then
        observe monitor:backup-recovery WARNING 'Interrupted appdata maintenance recovery is pending. Only exact backup-owned stops are eligible; Plex readiness, changed/removed identity or the three-start limit can hold recovery. Check the backup recovery status; no archive or ISS transfer was started.' 1 || return 1
      fi
    fi
    if jq -e '.status=="complete" and .interruptedRecovery==true and (.restored|length)>0' <<<"$result" >/dev/null;then
      run=$(jq -r .runId <<<"$result")
      if ! jq -e --arg run "$run" '(.backupRecoveryReported // {})|has($run)' "$STATE_WORK" >/dev/null;then
        mutate --arg run "$run" --argjson now "$NOW" --argjson result "$result" '
          .backupRecoveryReported //= {} | .backupRecoveryReported[$run]=$now |
          .backupRecoveryReported=(.backupRecoveryReported|to_entries|sort_by(.value)|.[-16:]|from_entries) |
          .inventoryOutbox //= {} | .inventoryOutbox[("backup-recovery:"+$run)]={at:$now,kind:"recovery",message:("Appdata maintenance recovered: "+($result.restored|join(", "))+". Exact backup-owned containers verified running; no stopped-by-user container started. This is container recovery, not a successful backup claim.")}' || return 1
      fi
    fi
    APPDATA_RECOVERY_HOLDS=$(jq -c '.holds // {}' <<<"$result") || APPDATA_RECOVERY_HOLDS='{}'
}
# END WATCHDOG APPDATA RECOVERY

watchdog_backup_suppressed() {
    local file="$DOCKER_MAINTENANCE_DIR/backup-active.json" now pid start actual phase expires boot
    [[ -e "$file" ]] || return 1
    now=$(date +%s)
    if [[ -L "$file" || $(stat -c %u "$file" 2>/dev/null) != "$(id -u)" ]] ||
       ! jq -e '.schema==1 and .producer=="backup_cache_appdata" and (.phase|IN("active","grace")) and
          (.pid|type=="number" and .>0 and .==floor) and (.processStart|type=="string") and
          (.boot|type=="string") and (.startedAt|type=="number" and .>0 and .==floor) and
          (.expires|type=="number" and .>0 and .==floor) and
          (if .phase=="grace" then (.finishedAt|type=="number" and .>0 and .==floor) else true end)' "$file" >/dev/null 2>&1;then
        observe monitor:backup-maintenance WARNING 'Appdata backup coordination invalid; blanket suppression disabled' 1 || return 2
        return 1
    fi
    read -r pid start phase expires boot < <(jq -r '[.pid,.processStart,.phase,.expires,.boot]|@tsv' "$file")
    if [[ "$boot" != "$BOOT_ID" ]];then return 1;fi
    if [[ "$phase" == grace ]];then
        if jq -e --argjson now "$now" '.finishedAt<= $now and .expires==(.finishedAt+120) and .expires>$now' "$file" >/dev/null;then
            BACKUP_SUPPRESSION_REASON='Appdata backup recovery grace; health checks, alerts and restarts deferred'
            return 0
        fi
        return 1
    fi
    actual=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}')
    if [[ -n "$actual" && "$actual" == "$start" ]] && kill -0 "$pid" 2>/dev/null &&
       jq -e --argjson now "$now" '.startedAt<=$now and .expires==(.startedAt+86400) and .expires>$now' "$file" >/dev/null;then
        BACKUP_SUPPRESSION_REASON='Appdata backup active; health checks, alerts and restarts deferred'
        return 0
    fi
    observe monitor:backup-maintenance WARNING 'Appdata backup coordination interrupted or exceeded 24 hours; normal health checks resumed' 1 || return 2
    return 1
}

watchdog_capture_backup_plex_windows() {
    local name info lease
    for name in plex-media-server plex-media;do
        info=$(docker_cmd inspect "$name" 2>/dev/null) && inspect_valid "$info" || continue
        wd_close_downtime "$name" "$info" || return 1
        lease="$DOCKER_MAINTENANCE_DIR/$name.appdata.json"
        if [[ -f "$lease" ]];then
            maintenance_active "$name" || continue
            [[ "$ACTIVE_MAINTENANCE_LEASE" == "$lease" ]] || continue
            wd_capture_downtime "$name" "$info" "$lease" || return 1
        fi
    done
}

watchdog_update_snapshot() {
    local journal="$1" attempt
    UPDATE_JOURNAL_SNAPSHOT="$TMP_DIR/update-journal.snapshot.json"
    [[ "${UPDATE_JOURNAL_READ_FAILED:-false}" != true ]] || return 1
    for attempt in 1 2 3;do
        if [[ ! -L "$journal" ]] && timeout --kill-after=2 5 cat -- "$journal" >"$UPDATE_JOURNAL_SNAPSHOT" 2>/dev/null &&
           [[ ! -L "$journal" ]] && jq -se 'length==1 and (.[0]|.schema==1 and (.jobs|type)=="object")' "$UPDATE_JOURNAL_SNAPSHOT" >/dev/null 2>&1;then
            return 0
        fi
        ((attempt==3)) || sleep 0.1
    done
    UPDATE_JOURNAL_READ_FAILED=true
    return 1
}

maintenance_active() {
    ACTIVE_MAINTENANCE_LEASE=""
    local plex_journal="${PLEX_OPERATION_JOURNAL:-/mnt/vault/cloud/logs/script/media_plex_dbrepair/state/active-operation.json}"
    if [[ "$1" == plex-media || "$1" == plex-media-server ]] && [[ -e "$plex_journal" ]];then
        if [[ -L "$plex_journal" ]] || ! jq -e --arg name "$1" '.schema==1 and (.container|type)=="string" and .container!=$name' "$plex_journal" >/dev/null 2>&1;then return 0;fi
    fi
    local name="$1" lease expires pid boot active=1 wall_now process_start actual_start owner_alive=false
    local update_journal="${UPDATE_COORDINATOR_STATE_FILE:-/mnt/vault/cloud/logs/script/system_update_coordinator/state/state.json}"
    if [[ -e "$update_journal" ]];then
      if ! watchdog_update_snapshot "$update_journal";then
        RECOVERY_BLOCKED["$name"]=1
        if [[ -z "${SEEN[monitor:update-journal]+yes}" ]];then
            observe monitor:update-journal WARNING 'Update coordinator journal could not be read as one valid document after three bounded checks; automatic restarts held for this run; journal preserved' 1 || return 2
        fi
      elif jq -e --arg name "$name" 'any(.jobs[];(.kind=="docker" and .name==$name and (.status|IN("INTENT","VERIFYING","ATTENTION"))) or (.kind=="plugin" and (.status|IN("INTENT","ATTENTION"))))' "$UPDATE_JOURNAL_SNAPSHOT" >/dev/null;then
        return 0
      fi
    fi
    wall_now="$(date +%s)"
    for lease in "$DOCKER_MAINTENANCE_DIR/$name."*.json; do
        [[ -f "$lease" && ! -L "$lease" ]] || continue
        if ! jq -e '(.expires | type == "number" and . == floor) and
            (.pid | type == "number" and . >= 0 and . == floor) and (.boot | type == "string")' "$lease" >/dev/null 2>&1; then
            observe "$name:maintenance-invalid" WARNING "Invalid lease: $lease; suppression disabled" 1 || return 2
            RECOVERY_BLOCKED["$name"]=1
            continue
        fi
        read -r expires pid boot < <(jq -r '[.expires,.pid,.boot] | @tsv' "$lease")
        owner_alive=false
        if (( pid > 0 )) && [[ "$boot" == "$BOOT_ID" ]] && kill -0 "$pid" 2>/dev/null; then
            process_start="$(jq -r '.processStart // ""' "$lease")"
            actual_start="$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}')"
            if [[ -n "$actual_start" && "$process_start" == "$actual_start" ]]; then owner_alive=true; fi
        fi
        if [[ "$boot" == "$BOOT_ID" ]] && (( expires > wall_now && expires <= wall_now + MAX_MAINTENANCE_SECONDS )) &&
            { (( pid == 0 )) || [[ "$owner_alive" == true ]]; }; then
            active=0
            ACTIVE_MAINTENANCE_LEASE="$lease"
        elif [[ "$owner_alive" == true ]]; then
            # An overlong backup must become visible, but never restart a
            # database while its verified maintenance process still owns it.
            RECOVERY_BLOCKED["$name"]=1
            observe "$name:maintenance-overrun" WARNING "Maintenance lease exceeded its limit; owner still active; recovery prohibited" 1 || return 2
        elif [[ "$lease" == *.manual.json ]]; then
            observe "$name:maintenance-expired" WARNING "Manual maintenance lease expired or invalid for this boot: $lease; suppression disabled" 1 || return 2
        fi
    done
    return "$active"
}

set_manual_maintenance() {
    local name="$1" minutes="$2" reason="$3" fd tmp
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && "$minutes" =~ ^[1-9][0-9]*$ ]] &&
        (( minutes <= MAX_MAINTENANCE_SECONDS / 60 )) || return 2
    mkdir -p -- "$DOCKER_MAINTENANCE_DIR" || return 1
    exec {fd}>"$DOCKER_MAINTENANCE_DIR/$name.lock" || return 1
    flock -w 30 "$fd" || { exec {fd}>&-; return 1; }
    tmp="$(mktemp "$DOCKER_MAINTENANCE_DIR/.lease.XXXXXX")" || { exec {fd}>&-; return 1; }
    jq -n --arg boot "$BOOT_ID" --arg reason "$reason" --argjson expires "$((NOW + minutes * 60))" \
        '{boot:$boot,pid:0,expires:$expires,reason:$reason}' >"$tmp" &&
        mv -f -- "$tmp" "$DOCKER_MAINTENANCE_DIR/$name.manual.json"
    local rc=$?
    exec {fd}>&-
    return "$rc"
}

###############################################################################
# SERVICE OBSERVATION AND RECOVERY
###############################################################################
epoch_value() {
    [[ -n "$1" && "$1" != null ]] || { printf '0\n'; return; }
    if [[ "$1" =~ ^[0-9]+$ ]]; then printf '%s\n' "$1"
    else date -d "$1" +%s 2>/dev/null || printf '0\n'; fi
}

record_job() {
    local name="$1" code="$2" started="${3:-0}" temp fd old='{}' rule primary alias found=false
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && "$code" =~ ^(0|[1-9][0-9]*)$ && "$started" =~ ^(0|[1-9][0-9]*)$ ]] || return 2
    for rule in "${CONTAINER_ALIASES[@]}"; do IFS='|' read -r primary alias <<<"$rule"; [[ "$name" != "$alias" ]] || name="$primary"; done
    for rule in "${JOB_RULES[@]}"; do [[ "${rule%%|*}" != "$name" ]] || found=true; done
    [[ "$found" == true ]] || return 2
    (( code <= 255 && started <= NOW )) || return 2
    mountpoint -q "$VAULT_MOUNT" || return 1
    mkdir -p -- "$STATE_DIR/receipts/jobs" || return 1
    exec {fd}>"$STATE_DIR/receipts/jobs/$name.lock" || return 1
    flock -w 10 "$fd" || { exec {fd}>&-; return 1; }
    if [[ -e "$STATE_DIR/receipts/jobs/$name.json" ]]; then
        old="$(jq -ce 'select(type == "object")' "$STATE_DIR/receipts/jobs/$name.json")" || { exec {fd}>&-; return 1; }
    fi
    temp="$(mktemp "$STATE_DIR/receipts/jobs/.receipt.XXXXXX")" || { exec {fd}>&-; return 1; }
    jq -n --argjson old "$old" --argjson now "$NOW" --argjson code "$code" --argjson started "$started" \
        '{startedAt:$started,finishedAt:$now,successfulAt:(if $code == 0 then $now else 0 end),exitCode:$code,
          successfulRuns:((($old.successfulRuns // []) + (if $code == 0 then [$now] else [] end)) | unique | map(select(. >= ($now-28*86400))))}' >"$temp" &&
        mv -f -- "$temp" "$STATE_DIR/receipts/jobs/$name.json"
    local rc=$?
    exec {fd}>&-
    return "$rc"
}

# Redact before retaining native reasons or summaries. JSON is returned so the
# bounded value can be passed directly to jq without shell evaluation.
redact_job_review_line() {
    printf '%s' "${1:0:4096}" | jq -Rsc '
      gsub("(?is)[\"\\x27]?(api[_-]?key|token|password|secret|authorization)[\"\\x27]?\\s*[:=]\\s*([\"\\x27]).*?\\2";"[CREDENTIAL-REDACTED]") |
      gsub("(?i)authorization[=: ]+(bearer[ ]+|basic[ ]+)?[^ ,;|]+";"authorization=[REDACTED]") |
      gsub("(?i)(api[_-]?key|token|password|secret)[=: ]+[^ ,;|]+";"[REDACTED]") |
      gsub("(?i)https?://[^ ?#|]+[?#][^ |]*";"[URL-QUERY-REDACTED]") |
      gsub("(?i)https?://[^ /@]+@";"[URL-CREDENTIALS-REDACTED]@") | .[0:900]'
}

# Recyclarr's resident scheduler emits authoritative cron-process outcomes.
# Match the configured command/position/iteration, never a per-library
# "Completed at" line. Keep open-run/error context across polling windows.
parse_recyclarr_log() {
    local file="$1" info="$2" old="$3" id context iteration="" start=0 failed=false seen=false open=false
    local line stamp epoch event_iteration command_match=false position_match=false reasons='[]' review_runs='[]' summaries='[]' message severity complete record record_start record_reasons record_summaries review_file limited=false dropped=0
    id="$(jq -r '.[0].Id' <<<"$info")"
    context="$(jq -c --arg id "$id" '.logState // {} | select(.containerId == $id and (.start | type == "number") and
        (.iteration | type == "string" and test("^[0-9]+$")) and (.failed | type == "boolean") and (.seen | type == "boolean") and (.open | type == "boolean"))' <<<"$old")"
    if [[ -n "$context" ]]; then
        IFS=$'\t' read -r iteration start failed seen open < <(jq -r '[.iteration,.start,.failed,.seen,.open] | @tsv' <<<"$context")
    fi
    [[ -n "$context" ]] || context='{}'
    limited=$(jq -r '.captureLimited // false' <<< "$context") || return 1
    dropped=$(jq -r '.reviewDroppedAt // 0' <<< "$context") || return 1
    reasons=$(jq -c '.findings // []' <<< "$context") || return 1
    summaries=$(jq -c '.summaries // []' <<< "$context") || return 1
    review_runs=$(jq -c '.reviewRuns // []' <<< "$context") || return 1
    JOB_LOG_STARTED=0; JOB_LOG_FINISHED=0; JOB_LOG_SUCCESS=0; JOB_LOG_RESULT=unknown; JOB_LOG_HISTORY='[]'
    while IFS= read -r line; do
        stamp="${line%% *}"
        [[ "$stamp" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]] || continue
        epoch="$(epoch_value "$stamp")"
        (( epoch > 0 && epoch <= NOW + 300 )) || continue
        command_match=false; position_match=false
        [[ " $line " != *" job.command=$RECYCLARR_JOB_COMMAND "* && " $line " != *" job.command=\"$RECYCLARR_JOB_COMMAND\" "* ]] || command_match=true
        [[ " $line " != *" job.position=$RECYCLARR_JOB_POSITION "* ]] || position_match=true
        if [[ "$command_match" == true && "$position_match" == true && "$line" =~ iteration=([0-9]+) ]]; then
            event_iteration="${BASH_REMATCH[1]}"
            if [[ "$line" =~ msg=(\"starting\"|starting)[[:space:]] ]]; then
                if (( epoch > start )) || { (( epoch == start )) && [[ "$iteration" != "$event_iteration" ]]; }; then
                    start="$epoch"; iteration="$event_iteration"; failed=false; seen=true; open=true; reasons='[]';summaries='[]';limited=false
                fi
                JOB_LOG_STARTED="$start"
            elif [[ "$line" == *'msg="job succeeded"'* || "$line" == *'msg="job failed"'* ]]; then
                (( epoch >= start )) || continue
                (( epoch >= JOB_LOG_FINISHED )) || continue
                JOB_LOG_FINISHED="$epoch"
                if [[ "$line" == *'msg="job failed"'* ]]; then
                    JOB_LOG_RESULT=failed
                elif [[ "$seen" == true && "$event_iteration" == "$iteration" ]] && (( epoch >= start )); then
                    if [[ "$failed" == true ]]; then JOB_LOG_RESULT=failed
                    else
                        JOB_LOG_RESULT=success; JOB_LOG_SUCCESS="$epoch"
                        JOB_LOG_HISTORY="$(jq -c --argjson epoch "$epoch" '. + [$epoch] | unique' <<<"$JOB_LOG_HISTORY")"
                    fi
                else JOB_LOG_RESULT=completed-unverified; fi
                complete=false
                [[ "$seen" == true && "$event_iteration" == "$iteration" && "$limited" == false ]] && ((epoch>=start)) && complete=true
                record_start=$start;record_reasons=$reasons;record_summaries=$summaries
                if [[ "$seen" != true || "$event_iteration" != "$iteration" ]];then record_start=0;record_reasons='[]';record_summaries='[]';fi
                record=$(jq -nc --arg id "$id:$event_iteration:$record_start:$epoch" --arg result "$JOB_LOG_RESULT" --argjson started "$record_start" --argjson finished "$epoch" --argjson complete "$complete" --argjson reasons "$record_reasons" --argjson summaries "$record_summaries" --argjson limited "$limited" '{captureLimited:$limited,id:$id,started:$started,finished:$finished,result:$result,complete:$complete,source:"Recyclarr scheduler /cron.sh",findings:$reasons,counts:{nativeSummary:$summaries}}') || return 1
                if jq -e --arg id "$id:$event_iteration:$record_start:$epoch" --argjson cutoff "$((NOW-14*86400))" 'map(select(.finished>=$cutoff))| (length>=128 and all(.[];.id!=$id))' <<< "$review_runs" >/dev/null;then dropped=$NOW;fi
                review_runs=$(jq -c --argjson record "$record" --argjson cutoff "$((NOW-14*86400))" 'map(select(.id!=$record.id and .finished>=$cutoff))+[$record]|.[-128:]' <<< "$review_runs") || return 1
                open=false
            fi
        elif [[ "$open" == true ]] && (( epoch >= start )); then
            if [[ "$line" =~ \[(ERR|FTL|WRN)\]|level=(error|fatal|warning) ]];then
                severity=WARNING
                if [[ "$line" =~ \[(ERR|FTL)\]|level=(error|fatal) ]];then failed=true;severity=ERROR;fi
                message=$(redact_job_review_line "${line#* }") || return 1
                if jq -e --argjson message "$message" 'length>=32 and all(.[];.message!=$message)' <<< "$reasons" >/dev/null;then limited=true;fi
                reasons=$(jq -c --argjson message "$message" --arg severity "$severity" '.+[{severity:$severity,message:$message}]|unique_by(.message)|.[0:32]' <<< "$reasons") || return 1
            elif [[ "$line" =~ \[INF\].*(Updated|Skipped|synced|up.to.date) ]];then
                # These native summaries distinguish no-op syncs from failures.
                message=$(redact_job_review_line "${line#* }") || return 1
                summaries=$(jq -c --argjson message "$message" '.+[$message]|unique|.[0:16]' <<< "$summaries") || return 1
            fi
        fi
    done <"$file"
    if [[ "$open" == true ]]; then JOB_LOG_STARTED="$start"; fi
    review_file="$file.review-runs.json"
    printf '%s' "$review_runs" > "$review_file" || return 1
    JOB_LOG_STATE="$(jq -nc --arg id "$id" --arg iteration "$iteration" --argjson start "$start" \
        --argjson failed "$failed" --argjson seen "$seen" --argjson open "$open" --argjson reasons "$reasons" --slurpfile records "$review_file" --argjson summaries "$summaries" --argjson limited "$limited" --argjson dropped "$dropped" \
        '{captureLimited:$limited,reviewDroppedAt:$dropped,containerId:$id,iteration:$iteration,start:$start,failed:$failed,seen:$seen,open:$open,findings:$reasons,reviewRuns:$records[0],summaries:$summaries}')"
}

# The two Python applications already provide Python 3 in their images. Run
# this read-only streaming reader there: no host Python dependency/helper file,
# no whole-log copy, no application/configuration/receipt writes. Its compact
# cursor and redacted findings live only in the existing watchdog state.
read_native_run_log() {
    local name="$1" profile="$2" path="$3" info="$4" old="$5" program context id
    context="$(jq -c '.runLog // {}' <<<"$old")" || return 1
    id="$(jq -r '.[0].Id' <<<"$info")" || return 1
    program="$(cat <<'PY'
import copy
import datetime
import functools
import hashlib
import json
import os
import re
import stat
import sys
import time

profile, source, limit, now, container = sys.argv[1:]
limit, now = int(limit), int(now)
if profile not in ("kometa", "imagemaid") or not os.path.isabs(source):
    raise ValueError("Unsupported native run-log profile/path")
if not 1024 <= limit <= 512 * 1024 * 1024:
    raise ValueError("Invalid native log scan limit")
saved = json.load(sys.stdin)
state = saved if isinstance(saved, dict) and saved.get("version") == 1 and saved.get("source") == source else {}
parser_version = 4
if state.get("containerId") != container or state.get("parserVersion") != parser_version:
    state.pop("cursor", None)
    state.pop("active", None)
    state["gap"] = False
state.update(version=1, parserVersion=parser_version, source=source, containerId=container)
state.setdefault("completed", {})
state.setdefault("successfulAt", 0)
state.setdefault("gap", False)
budget, deadline = limit, time.monotonic() + 10
# Both upstream fmt_filter functions wrap filename:line and severity in square
# brackets. Also accept the earlier bare-level layout without guessing levels
# from arbitrary message contents.
levels = r"TRACE|DEBUG|INFO|WARNING|WARN|ERROR|CRITICAL|FATAL"
record = re.compile(r"^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)(?:[,.]\d+)?\]\s+\S+\s+(?:\[(" + levels + r")\]|(" + levels + r"))\s+(.*)$")
ansi = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")

def redact(message, maximum=240):
    message = re.sub(r"""(?is)(["']?(?:api[_-]?key|token|password|secret|authorization)["']?\s*[:=]\s*)(["'])(.*?)\2""", r'\1"[REDACTED]"', message)
    message = re.sub(r"(?i)authorization[=: ]+(?:bearer\s+|basic\s+)?[^\s,;|]+", "authorization=[REDACTED]", message)
    message = re.sub(r"(?i)(https?://)[^/@\s]+@", r"\1[REDACTED]@", message)
    message = re.sub(r"(?i)(api[_-]?key|token|password|secret)[=: ]+[^\s,;|]+", r"\1=[REDACTED]", message)
    # Arbitrary URL query strings can also contain credentials or signed URLs.
    message = re.sub(r"(https?://[^\s?#|]+)[?#][^\s|]*", r"\1?[REDACTED]", message)
    message = re.sub(r"(?i)([\"']?(?:api[_-]?key|token|password|secret|authorization)[\"']?\s*[:=]\s*)[\"']?[^\s,;|]+", r"\1[REDACTED]", message)
    return message[:maximum]

# Native zero-match notices describe an optional badge, not failed processing.
# Do not generalize this to missing files, invalid filters or ERROR/FATAL records.
def empty_overlay_notice(level, message):
    return profile == "kometa" and level in ("INFO", "WARNING", "WARN") and bool(
        re.fullmatch(r"No Items found for Overlay File \(\d+\) \S[^\r\n]*", message.strip()))


def scheduled_file_skip_notice(level, message):
    return profile == "kometa" and level in ("INFO", "WARNING", "WARN") and message.strip() == "This file not scheduled to run"

def expected_kometa_notice(level, message):
    return empty_overlay_notice(level, message) or scheduled_file_skip_notice(level, message)


def new_run(epoch=0, full=False, mode="normal", prelude=None):
    return {"startedAt": epoch, "full": full, "mode": mode, "terminal": False,
            "closed": False, "summary": False, "previousSuccess": state["successfulAt"],
            "findings": copy.deepcopy(prelude or {}),
            "maintenanceContext": {}, "maintenanceFindings": {}, "maintenanceDone": [],
            "maintenanceLoaded": [], "maintenanceSummary": False}

@functools.lru_cache(maxsize=512)
def timestamp(stamp):
    return int(datetime.datetime.strptime(stamp, "%Y-%m-%d %H:%M:%S").timestamp())

def finding(run, level, message):
    if not message.strip(" |-=*\t"):
        return
    if expected_kometa_notice(level, message):
        info = run.setdefault("informational", {})
        key = "scheduledFileSkips" if scheduled_file_skip_notice(level, message) else "emptyOverlayNotices"
        info[key] = info.get(key, 0) + 1
        return
    group = "fatal" if level in ("CRITICAL", "FATAL") else "errors" if level == "ERROR" else "warnings"
    bucket = run["findings"].setdefault(group, {"keys": [], "examples": []})
    key = hashlib.sha256(message.encode()).hexdigest()[:24]
    if key not in bucket["keys"] and len(bucket["keys"]) < 32:
        bucket["keys"].append(key)
        if len(bucket["examples"]) < 3:
            bucket["examples"].append(redact(message))
        if profile == "imagemaid":
            bucket.setdefault("messages", {})[key] = redact(message, 900)
    elif key not in bucket["keys"]:
        bucket["truncated"] = True

def outcome(run):
    flags = run["findings"]
    if flags.get("fatal", {}).get("keys"):
        return "failed"
    if flags.get("errors", {}).get("keys"):
        return "completed-errors"
    if not run["full"] or run["mode"] != "normal":
        return "completed-unverified"
    return "completed-warnings" if flags.get("warnings", {}).get("keys") else "success"

# Compact maintenance catalogue: one reader, no second scan/copy of full logs.
# It records observed log context only; missing file/library context stays unknown.
if profile == "kometa":
    maintenance = state.setdefault("maintenance", {"schema": 1, "trackingSince": now, "issues": {}, "runs": [], "dropped": 0})
    if maintenance.get("schema") != 1:
        raise ValueError("Unsupported maintenance catalogue")
    maintenance["lastScanAt"] = now

def maintenance_scope(context):
    return hashlib.sha256(json.dumps(context, sort_keys=True).encode()).hexdigest()[:24]

def maintenance_context(run, banner):
    if profile != "kometa":
        return
    ctx = run.setdefault("maintenanceContext", {})
    loaded = re.match(r"Loading (Collection|Overlay|Metadata|Playlist) File(?:\s+\d+)?(?: File)?:\s*(.+)$", banner)
    external = re.match(r"Loading (Collection|Overlay|Metadata|Playlist) File(?:\s+\d+)? (Default|URL|Git|Repo|Folder):\s*(.+)$", banner)
    library = re.match(r"(?:Loading (?:All .+ from )?Library:|Library:)\s*(.+)$", banner)
    library_banner = re.fullmatch(r"(.+?) Library", banner)
    started = re.fullmatch(r"Running (.+) (Collection|Overlay|Playlist)", banner)
    finished = re.fullmatch(r"Finished (.+) (Collection|Overlay|Playlist)", banner)
    finished_library = re.fullmatch(r"Finished (.+) Library", banner)
    if banner in ("Error Summary", "Warning Summary", "Critical Summary"):
        run["maintenanceSummary"] = True
    if loaded:
        kind, path = loaded.groups()
        ctx = {"library": "", "file": redact(path, 300), "kind": "file", "item": ""}
        run["maintenanceLoaded"] = list(dict.fromkeys(run.get("maintenanceLoaded", []) + [maintenance_scope(ctx)]))[-512:]
    elif external:
        kind, origin, value = external.groups()
        ctx = {"library": "", "file": origin.lower()+":"+redact(value, 260), "kind": "file", "item": ""}
        run["maintenanceLoaded"] = list(dict.fromkeys(run.get("maintenanceLoaded", []) + [maintenance_scope(ctx)]))[-512:]
    elif library:
        ctx = {"library": redact(library.group(1), 180), "file": "", "kind": "library", "item": ""}
    elif library_banner and not re.match(r"(?:Mapping|Loading|Finished|No |Metadata Backup|Scanning|Connecting|Processing|Running)\b", banner):
        ctx = {"library": redact(library_banner.group(1), 180), "file": "", "kind": "library", "item": ""}
    elif started:
        item, kind = started.groups()
        # Previously loaded metadata/overlay files are not necessarily this
        # collection's source file. Do not carry that path across phases.
        ctx = {"library": ctx.get("library", ""), "file": "", "kind": kind.lower(), "item": redact(item, 220)}
    elif finished:
        item, kind = finished.groups()
        if ctx.get("kind") == kind.lower() and ctx.get("item") == redact(item, 220):
            run["maintenanceDone"] = list(dict.fromkeys(run.get("maintenanceDone", []) + [maintenance_scope(ctx)]))[-512:]
        ctx = {"library": ctx.get("library", ""), "file": "", "kind": "library", "item": ""}
    if finished_library and ctx.get("library")==finished_library.group(1):
        library_context = {"library": ctx["library"], "file": "", "kind": "library", "item": ""}
        run["maintenanceDone"] = list(dict.fromkeys(run.get("maintenanceDone", []) + [maintenance_scope(library_context)]))[-512:]
    run["maintenanceContext"] = ctx

def maintenance_finding(run, level, message, epoch):
    if profile != "kometa" or run.get("maintenanceSummary") or run.get("mode") != "normal":
        return
    if expected_kometa_notice(level, message):
        level = "INFO"
    message = redact(message, 900)
    if not message.strip(" |-=*\t"):
        return
    ctx = copy.deepcopy(run.get("maintenanceContext", {}))
    normalized = re.sub(r"\b\d+(?:\.\d+)?\s*(?:milliseconds|seconds|minutes|ms)\b", "<duration>", message, flags=re.I)
    key = hashlib.sha256((maintenance_scope(ctx) + normalized).encode()).hexdigest()[:24]
    findings = run.setdefault("maintenanceFindings", {})
    if key not in findings and len(findings) >= 128:
        run["maintenanceDropped"] = run.get("maintenanceDropped", 0) + 1
        return
    issue = findings.setdefault(key, {"id": key, "message": message, "context": ctx, "scope": maintenance_scope(ctx),
                                     "severity": level, "firstSeen": epoch, "lastSeen": epoch, "occurrences": 0})
    issue["lastSeen"] = epoch
    issue["occurrences"] += 1
    if level in ("FATAL", "CRITICAL", "ERROR"):
        issue["severity"] = level

def maintenance_finish(run, epoch):
    if profile != "kometa" or not run.get("full") or run.get("mode") != "normal":
        return
    catalogue = state["maintenance"]
    issues = catalogue["issues"]
    run_id = str(run["startedAt"]) + ":" + str(epoch)
    catalogue["runs"] = [r for r in catalogue.get("runs", []) if r["id"] != run_id]
    catalogue["runs"].append({"id": run_id, "started": run["startedAt"], "finished": epoch,
                              "complete": not state.get("gap", False), "result": outcome(run)})
    catalogue["runs"] = sorted([r for r in catalogue["runs"] if r["finished"] >= now - 21*86400], key=lambda r: r["finished"])[-150:]
    findings = run.get("maintenanceFindings", {})
    scopes_with_findings = {issue["scope"] for issue in findings.values()}
    for key, value in findings.items():
        entry = issues.setdefault(key, {**copy.deepcopy(value), "affectedRuns": [], "resolvedAt": 0, "cleanRuns": []})
        entry["lastSeen"] = max(entry.get("lastSeen", 0), value["lastSeen"])
        entry["firstSeen"] = min(entry.get("firstSeen", value["firstSeen"]), value["firstSeen"])
        entry["severity"] = value["severity"]
        entry["affectedRuns"] = sorted(set(entry.get("affectedRuns", []) + [run["startedAt"]]))[-150:]
        entry["resolvedAt"] = 0
        entry["cleanRuns"] = []
        entry["occurrencesInLatestRun"] = value["occurrences"]
    done = set(run.get("maintenanceDone", []))
    if not run.get("findings", {}).get("errors") and not run.get("findings", {}).get("fatal"):
        done.update(run.get("maintenanceLoaded", []))
    if not state.get("gap") and not run.get("maintenanceDropped"):
        for key, entry in issues.items():
            if key not in findings and entry.get("scope") in done and entry["scope"] not in scopes_with_findings and epoch > entry["lastSeen"]:
                entry["cleanRuns"] = sorted(set(entry.get("cleanRuns", []) + [run["startedAt"]]))[-2:]
                if len(entry["cleanRuns"]) >= 2 and not entry.get("resolvedAt"):
                    entry["resolvedAt"] = epoch
    catalogue["dropped"] = catalogue.get("dropped", 0) + run.get("maintenanceDropped", 0)
    catalogue["issues"] = {key: entry for key, entry in issues.items() if not entry.get("resolvedAt") or entry.get("resolvedAt", 0) >= now - 21*86400}
    if len(catalogue["issues"]) > 256:
        ordered = sorted(catalogue["issues"], key=lambda key: catalogue["issues"][key]["lastSeen"], reverse=True)
        catalogue["dropped"] += len(ordered) - 256
        catalogue["issues"] = {key: catalogue["issues"][key] for key in ordered[:256]}

def finish(run, epoch):
    if run["mode"] != "normal":
        return
    result = outcome(run)
    maintenance_finish(run, epoch)
    state["completed"] = {"startedAt": run["startedAt"], "finishedAt": epoch,
                          "result": result, "findings": copy.deepcopy(run["findings"]),
                          "informational": copy.deepcopy(run.get("informational", {}))}
    if profile == "imagemaid":
        reasons=[]
        for bucket, severity in (("fatal","FATAL"),("errors","ERROR"),("warnings","WARNING")):
            values=run["findings"].get(bucket,{})
            for message in (values.get("messages",{}).values() or values.get("examples",[])):
                reasons.append({"severity":severity,"message":message})
        identity = container+":"+str(run["startedAt"])+":"+str(epoch)
        receipt = {"id":identity,"started":run["startedAt"],"finished":epoch,"result":result,
                   "complete":bool(run["full"] and run["mode"]=="normal" and not any(v.get("truncated") for v in run["findings"].values())),
                   "source":source,"findings":reasons,"counts":run.get("counts",{}),
                   "captureLimited":any(v.get("truncated") for v in run["findings"].values())}
        records=[r for r in state.get("reviewRuns",[]) if r.get("id")!=identity and r.get("finished",0)>=now-14*86400]
        records.append(receipt)
        if len(records)>128:state["reviewDroppedAt"]=now
        state["reviewRuns"]=records[-128:]
    if result == "success":
        state["successfulAt"] = epoch
    elif state["successfulAt"] == epoch:
        state["successfulAt"] = run["previousSuccess"]
    if run["full"]:
        state["gap"] = False
    run["closed"] = True

# Reclassify retained exact notices without rescanning logs or calling an absent
# warning a recovery. Truncated buckets retain uncertainty and their old result.
if profile == "kometa":
    known = set()
    for issue in state.get("maintenance", {}).get("issues", {}).values():
        if expected_kometa_notice(issue.get("severity"), issue.get("message", "")):
            known.add(issue["message"])
            issue["severity"] = "INFO"
            issue["classification"] = "expected-schedule-skip" if scheduled_file_skip_notice("INFO",issue["message"]) else "expected-empty-overlay"
    for run in (state.get("active", {}), state.get("completed", {})):
        bucket = run.get("findings", {}).get("warnings", {})
        known.update(m for m in bucket.get("examples", []) if expected_kometa_notice("WARNING", m))
        keys = {hashlib.sha256(m.encode()).hexdigest()[:24] for m in known}
        removed = [k for k in bucket.get("keys", []) if k in keys]
        if removed:
            bucket["keys"] = [k for k in bucket.get("keys", []) if k not in keys]
            bucket["examples"] = [m for m in bucket.get("examples", []) if not expected_kometa_notice("WARNING", m)]
            run.setdefault("informational", {})["reclassifiedRoutineReasons"] = len(removed)
            if not bucket["keys"] and not bucket.get("truncated"):
                run["findings"].pop("warnings", None)
                if run.get("result") == "completed-warnings":
                    run["result"] = "success"
                    state["successfulAt"] = max(state.get("successfulAt", 0), run.get("finishedAt", 0))
    state["expectedNoticePolicy"] = 2


def consume(raw):
    text = ansi.sub("", raw.decode("utf-8", errors="replace")).rstrip("\r\n")
    match = record.match(text)
    if not match:
        if re.match(r"^\[\d{4}-\d\d-\d\d ", text):
            state["gap"] = True
            if state.get("active"):
                state["active"]["full"] = False
        return
    stamp, bracket_level, bare_level, message = match.groups()
    level = bracket_level or bare_level
    epoch = timestamp(stamp)
    if not 0 < epoch <= now + 300:
        state["gap"] = True
        state.setdefault("active", new_run())["full"] = False
        return
    message = message.strip().strip("|").strip()
    banner = message.strip(" =-*\t")
    run = state.get("active")
    if run is None:
        state["active"] = run = new_run()
    if profile == "kometa" and re.fullmatch(r"Starting (?:\d{1,2}:\d{2} )?Run", banner):
        prelude = run["findings"] if not run["startedAt"] else None
        previous = run
        state["active"] = run = new_run(epoch, True, prelude=prelude)
        if not previous["startedAt"]:
            for key in ("maintenanceContext", "maintenanceFindings", "maintenanceLoaded", "maintenanceDropped"):
                if key in previous:
                    run[key] = previous[key]
    elif profile == "kometa" and re.fullmatch(r"Starting .+ Run", banner):
        state["active"] = run = new_run(epoch, False, "excluded")
    elif profile == "imagemaid" and banner == "Validating Options":
        state["active"] = run = new_run(epoch, True, prelude=run["findings"] if not run["startedAt"] else None)
    elif profile == "imagemaid" and banner == "Script Started" and not run["startedAt"]:
        run.update(startedAt=epoch, full=True)
    if profile == "imagemaid" and banner in ("Error Report", "Critical Report", "Warning Report"):
        run["summary"] = True
    elif profile == "imagemaid" and banner == "ImageMaid Summary":
        run["summary"] = False
    if level == "INFO":
        maintenance_context(run, banner)
        if profile == "imagemaid" and run.get("full"):
            count = re.fullmatch(r"(.{1,90}?)\s*\|\s*([0-9][0-9,]*)\s*", banner)
            if count and re.search(r"\b(?:deleted|removed|moved|skipped|processed)\b", count[1], re.I):
                if len(run.setdefault("counts",{}))<24:
                    run["counts"][redact(count[1],90)] = int(count[2].replace(",",""))
    if level in ("WARNING", "WARN", "ERROR", "CRITICAL", "FATAL") and not run["summary"]:
        maintenance_finding(run, level, message, epoch)
        finding(run, level, message)
        if run["closed"]:
            finish(run, state["completed"].get("finishedAt", epoch))
    terminal = (profile == "kometa" and re.fullmatch(r"Finished (?:\d{1,2}:\d{2} )?Run", banner)) or (profile == "imagemaid" and banner == "ImageMaid Finished")
    if terminal:
        run["terminal"] = True
    footer = (profile == "kometa" and banner.startswith("Start Time:") and "Finished:" in banner and "Run Time:" in banner) or (profile == "imagemaid" and re.match(r"Total Runtime\s*\|", banner))
    if footer and run["terminal"] and not run["closed"]:
        finish(run, epoch)

def identity(path):
    value = os.stat(path, follow_symlinks=False)
    if not stat.S_ISREG(value.st_mode):
        raise ValueError("Native log must be a regular file")
    return f"{value.st_dev}:{value.st_ino}", value.st_size

def anchors(handle, offset):
    handle.seek(0)
    head = handle.read(min(offset, 128))
    handle.seek(max(0, offset - 256))
    tail = handle.read(min(offset, 256))
    return hashlib.sha256(head).hexdigest(), hashlib.sha256(tail).hexdigest()

stem, extension = os.path.splitext(source)
paths = [f"{stem}-{number}{extension}" for number in range(9, 0, -1)] + [source]
files = [(path, *identity(path)) for path in paths if os.path.lexists(path)]
if not files or files[-1][0] != source:
    raise ValueError("Current native log is unavailable")
cursor = state.get("cursor", {})
index = next((i for i, item in enumerate(files) if item[1] == cursor.get("identity")), None)
if index is None:
    if cursor:
        state["gap"] = True
    # Bootstrap the previous run as well, so a currently running job does not
    # hide the most recent completed result. Never scan all nine old runs.
    files = files[-2:]
    state.pop("active", None)
    cursor = {}
else:
    files = files[index:]

backlog = False
for path, expected, snapshot_size in files:
    if budget <= 0 or time.monotonic() >= deadline:
        backlog = True
        break
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as handle:
        current = os.fstat(handle.fileno())
        if f"{current.st_dev}:{current.st_ino}" != expected:
            raise ValueError("Native log rotated during discovery; retry")
        offset = int(cursor.get("offset", 0)) if cursor.get("identity") == expected else 0
        if offset and (offset > snapshot_size or anchors(handle, offset) != (cursor.get("head"), cursor.get("tail"))):
            offset = 0
            state["gap"] = True
            state.pop("active", None)
        if not offset:
            state.pop("active", None)
        handle.seek(offset)
        while offset < snapshot_size and budget > 0 and time.monotonic() < deadline:
            raw = handle.readline(min(65537, budget + 1, snapshot_size - offset))
            if not raw or not raw.endswith(b"\n"):
                # Do not consume a partially written line or a split chunk.
                if len(raw) > 65536:
                    raise ValueError("Native log line exceeds safe parse limit")
                break
            consume(raw)
            offset += len(raw)
            budget -= len(raw)
        head, tail = anchors(handle, offset)
        cursor = {"identity": expected, "offset": offset, "head": head, "tail": tail}
        state["cursor"] = cursor
        if offset < snapshot_size:
            backlog = True
            break
    # A later rotated/current file is a distinct run; its prelude must not
    # inherit warnings/errors from this file.
    if path != source:
        state.pop("active", None)
state["backlog"] = backlog
completed = state["completed"]
active = state.get("active", {})
started = active.get("startedAt", 0) if active.get("mode") == "normal" else 0
print(json.dumps({"reader": state, "started": max(started, completed.get("startedAt", 0)),
                  "finished": completed.get("finishedAt", 0), "success": state["successfulAt"],
                  "result": completed.get("result", "unknown"), "backlog": backlog,
                  "incomplete": state["gap"] or not (started or completed),
                  "findings": completed.get("findings", {}),
                  "activeFatal": active.get("findings", {}).get("fatal", {}) if not active.get("closed") and active.get("mode") == "normal" else {}}))
PY
)" || return 1
    printf '%s' "$context" | docker_cmd exec -i "$name" python3 -c "$program" "$profile" "$path" "$JOB_LOG_SCAN_MAX_BYTES" "$NOW" "$id"
}

# A native failed run can contain proven successful and failed item outcomes.
# Missing/ambiguous accounting and preflight/service failures remain critical.
wd_native_partial_counts() {
    jq -ce 'select(.state=="idle" and .last_run_status=="failed" and (.library_results|type)=="object" and (.library_results|length)>0)|
      [.library_results[]] as $rows|
      select(all($rows[];(.status|IN("success","failed")) and all(.items_processed,.items_succeeded,.items_failed;type=="number" and .>=0 and .==floor) and
       .items_processed==(.items_succeeded+.items_failed) and (if .status=="failed" then .items_failed>0 else .items_failed==0 end)))|
      {succeeded:([$rows[].items_succeeded]|add),failed:([$rows[].items_failed]|add),processed:([$rows[].items_processed]|add)}|
      select(.succeeded>0 and .failed>0)' "$1"
}

job_deadlines() {
    local name="$1" first="$2" started="$3" finished="$4" max_age="$5" runtime="$6" stamp="$4"
    local manifest="${TMP_DIR:-/tmp}/job-schedule-${name}.json" native gap learned
    if container_update_schedule "$name" >"$manifest" 2>/dev/null && native=$(sd_native_gap "$manifest");then
        if jq -e '.disabled==true' <<<"$native" >/dev/null;then return 0;fi
        gap=$(jq -r .maxGapSeconds <<<"$native")
        learned=$(sd_allowance "job/$name" 900 60 86400)
        [[ "$gap" =~ ^[1-9][0-9]*$ ]] && max_age=$(( (gap+learned+3599)/3600 ))
    fi

    if (( started > finished && runtime > 0 && NOW - started > runtime * 3600 )); then
        observe "$name:job-overrun" CRITICAL "Scheduled job exceeded configured ${runtime}h runtime limit" || return 1
    fi
    (( stamp > 0 )) || stamp="$first"
    if (( max_age > 0 && NOW - stamp > max_age * 3600 )); then
        observe "$name:job-overdue" CRITICAL "No completed scheduled run within ${max_age}h (schedule plus grace); last known completion/start used even when new log evidence is incomplete" || return 1
    fi
}

# BEGIN JOB MAINTENANCE CORRELATION
# shellcheck shell=bash
# Exact native Docker stop/start windows, retained in existing watchdog state.
# Only narrow Plex-connection failures qualify; no job is marked successful.
wd_plex_dependency_url() {
    local name="$1" info="$2" bound
    # A stopped Docker container clears runtime ports/IPs; retained static
    # bindings are inspection evidence, not a port scan or a config change.
    bound=$(jq '.[0] |= (if ((.NetworkSettings.Ports // {})|length)==0 then .NetworkSettings.Ports=(.HostConfig.PortBindings // {}) else . end |
      .NetworkSettings.Networks |= with_entries(if (.value.IPAddress // "")=="" then .value.IPAddress=(.value.IPAMConfig.IPv4Address // "") else . end))' <<<"$info") || return 1
    probe_url "$name" "$bound" 32400 /identity
}
wd_capture_downtime() {
    local name="$1" info="$2" lease="$3" profile="${PROFILE_BY_NAME[$1]:-$1}" stopped id created target key
    case "$profile" in plex-media|plex-media-server) ;; *) return 0;; esac
    [[ -n "$lease" && -f "$lease" && ! -L "$lease" ]] || return 0
    [[ $(stat -c %u "$lease") == "$EUID" ]] || return 0
    jq -e '.[0].State.Running==false' <<<"$info" >/dev/null || return 0
    stopped=$(date -d "$(jq -r '.[0].State.FinishedAt' <<<"$info")" +%s 2>/dev/null) || return 0
    created=$(stat -c %Y "$lease") || return 0
    ((stopped>0 && stopped<=NOW && stopped>=NOW-86400 && created<=stopped && created>=stopped-300)) || return 0
    id=$(jq -r '.[0].Id' <<<"$info")
    target=$(wd_plex_dependency_url "$name" "$info" 2>/dev/null) || target=''
    key=$(printf '%s' "$BOOT_ID|$name|$id|$stopped"|sha256sum|cut -d' ' -f1)
    mutate --arg key "$key" --arg name "$name" --arg id "$id" --arg boot "$BOOT_ID" --arg target "${target%/identity}" \
      --argjson stopped "$stopped" --argjson now "$NOW" --slurpfile lease "$lease" '
      .plannedDowntime //= {} | .plannedDowntime[$key] //= {id:$key,container:$name,containerId:$id,boot:$boot,startedAt:$stopped,endedAt:0,
        observedAt:$now,target:$target,source:"verified-maintenance-lease-and-native-docker",reason:$lease[0].reason,owner:$lease[0]}'
}
wd_close_downtime() {
    local name="$1" info="$2" started id profile="${PROFILE_BY_NAME[$1]:-$1}"
    case "$profile" in plex-media|plex-media-server) ;; *) return 0;; esac
    jq -e --arg name "$name" 'any((.plannedDowntime // {})[];.container==$name and .endedAt==0)' "$STATE_WORK" >/dev/null || return 0
    jq -e '.[0].State.Running==true' <<<"$info" >/dev/null || return 0
    started=$(date -d "$(jq -r '.[0].State.StartedAt' <<<"$info")" +%s 2>/dev/null) || return 0
    id=$(jq -r '.[0].Id' <<<"$info")
    mutate --arg name "$name" --arg id "$id" --arg boot "$BOOT_ID" --argjson started "$started" --argjson now "$NOW" '
      .plannedDowntime |= with_entries(if .value.container==$name and .value.containerId==$id and .value.boot==$boot and .value.endedAt==0
       and .value.startedAt<$started and $started<=$now then .value.endedAt=$started | .value.closedObservedAt=$now else . end)'
}
wd_prune_downtime() {
    mutate --argjson now "$NOW" '
      .plannedDowntime=((.plannedDowntime // {})|to_entries|map(select(.value.startedAt >= $now-14*86400))|sort_by(.value.startedAt)|.[-128:]|from_entries) |
      .jobIncidentHistory=((.jobIncidentHistory // [])|map(select(.archivedAt >= $now-14*86400))|.[-128:]) |
      .maintenanceOutcomes=((.maintenanceOutcomes // {})|to_entries|map(select(.value.finishedAt >= $now-14*86400))|sort_by(.value.finishedAt)|.[-128:]|from_entries)'
}
wd_plex_job_signature() {
    local profile="$1" file="$2"
    if [[ "$profile" == metafusion ]];then
        jq -e '.last_error=="Plex connector preflight failed"' "$file" >/dev/null
    elif [[ "$profile" == kometa ]];then
        jq -e '.backlog!=true and .incomplete!=true and (.reader.gap // false)!=true and ([.findings.fatal // {}, .findings.errors // {}] as $b |
          ([$b[].keys[]?]|length)>0 and all($b[]; ((.keys // [])|length)==((.examples // [])|length)) and
          all($b[].examples[]?; .=="Config Error: No libraries were found in config" or .=="Plex Error: Plex URL is probably invalid"))' "$file" >/dev/null
    else return 1;fi
}
wd_plex_job_evidence() {
    local name="$1" profile="$2" mode="$3" hint=''
    if [[ "$profile" == kometa ]];then
        hint=$(docker_cmd inspect "$name" | jq -r '.[0] | ((.Args // [])+(.Config.Cmd // [])) as $a |
          [range(0;($a|length)-1)|select($a[.]=="--config" or $a[.]=="-c")|$a[.+1]]|unique|
          if length==0 then "" elif length==1 then .[0] else "AMBIGUOUS" end') || return 1
        [[ "$hint" != AMBIGUOUS ]] || return 1
    fi
    docker_cmd exec -i "$name" python3 - "$profile" "$mode" "$hint" <<'WD_PLEX_PY'
"""Executed inside a producer: config + authenticated Plex metadata only; no media I/O."""
import json
import os
from pathlib import Path
import sys
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import yaml


def main():
    profile, mode, hint = sys.argv[1:4]
    if profile == 'kometa':
        path = Path(hint or os.environ.get('KOMETA_CONFIG', '/config/config.yml'))
    else:
        base = Path('/config')
        path = base / 'config.yml'
        if not path.exists():
            choices = [base / (name + '.yml') for name in ('kometa', 'plex') if (base / (name + '.yml')).exists()]
            selected = base / (os.environ.get('RUN_MODE', '') + '.yml')
            if selected in choices:
                path = selected
            elif len(choices) == 1:
                path = choices[0]
            elif len(choices) > 1:
                raise ValueError('Ambiguous producer configuration')
    config = {}
    if path.exists():
        if path.stat().st_size > 2 * 1024 * 1024:
            raise ValueError('Producer configuration exceeds bounded reader')
        config = yaml.safe_load(path.read_text()) or {}
    plex = config.get('plex', {})
    url, token = plex.get('url'), plex.get('token')
    if profile == 'metafusion':
        url, token = os.environ.get('PLEX_URL', url), os.environ.get('PLEX_TOKEN', token)
    if not isinstance(url, str) or not isinstance(token, str) or not token:
        raise ValueError('Plex endpoint/credential unavailable')
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme not in ('http', 'https') or not parsed.hostname or parsed.username or parsed.password or parsed.query or parsed.fragment:
        raise ValueError('Plex endpoint is not a safe HTTP origin/path')
    target = urllib.parse.urlunsplit((parsed.scheme.lower(), parsed.netloc.lower(), parsed.path.rstrip('/'), '', ''))
    libraries = config.get('libraries', {}) if profile == 'kometa' else {}
    if not isinstance(libraries, dict) or (profile == 'kometa' and not libraries):
        raise ValueError('No configured libraries')
    for library in libraries.values():
        if not isinstance(library, dict):
            raise ValueError('Invalid library configuration')
        override = library.get('plex') or {}
        if override.get('url', url).rstrip('/') != url.rstrip('/') or override.get('token', token) != token:
            raise ValueError('Multiple Plex targets/credentials require explicit review')
    output = {'schema': 1, 'target': target, 'configuration': str(path), 'verified': False}
    if mode == 'config':
        return output

    class SameOrigin(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            other = urllib.parse.urlsplit(newurl)
            if (other.scheme.lower(), other.netloc.lower()) != (parsed.scheme.lower(), parsed.netloc.lower()):
                raise ValueError('Cross-origin redirect prohibited')
            return super().redirect_request(req, fp, code, msg, headers, newurl)

    # Disable environment proxies; retain default TLS verification and never
    # return a token, raw response, exception text or media filesystem path.
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), SameOrigin())

    def read(endpoint):
        request = urllib.request.Request(target + endpoint, headers={'X-Plex-Token': token, 'Accept': 'application/xml'})
        with opener.open(request, timeout=5) as response:
            data = response.read(1024 * 1024 + 1)
            if response.status != 200 or len(data) > 1024 * 1024:
                raise ValueError('Invalid bounded Plex response')
        return ET.fromstring(data)

    identity, sections = read('/identity'), read('/library/sections')
    machine = identity.get('machineIdentifier')
    titles = {item.get('title') for item in sections.findall('Directory')}
    if not machine or not titles or (libraries and not set(libraries).issubset(titles)):
        raise ValueError('Plex identity/library selection unverified')
    return dict(output, verified=True, machineIdentifier=machine, libraryCount=len(titles))


try:
    print(json.dumps(main(), separators=(',', ':')))
except Exception:
    print(json.dumps({'schema': 1, 'verified': False, 'reason': 'Producer Plex configuration or authenticated identity/library check is unverified'}))
    sys.exit(1)
WD_PLEX_PY
}
wd_match_job_maintenance() {
    local name="$1" profile="$2" started="$3" finished="$4" file="$5" candidates config checked target dep info endpoint identity body row active
    JOB_MAINTENANCE_DETAIL=''
    [[ "$profile" == kometa || "$profile" == metafusion ]] || return 1
    ((finished>0)) || return 1
    if ((started>finished));then
        started=$(jq -r --arg name "$name" '.jobs[$name].maintenanceOutcome.startedAt // .jobs[$name].runLog.completed.startedAt // 0' "$STATE_WORK") || return 1
    fi
    ((started>0 && started<=finished)) || return 1
    wd_plex_job_signature "$profile" "$file" || return 1
    candidates="$TMP_DIR/$name.maintenance-candidates.json"
    jq -c --arg boot "$BOOT_ID" --argjson started "$started" --argjson finished "$finished" '
      [(.plannedDowntime // {})[]|select((.endedAt>0 or .boot==$boot) and .startedAt<=$started and (.endedAt==0 or $finished<=.endedAt))]|sort_by(.startedAt)|reverse' "$STATE_WORK" >"$candidates" || return 1
    jq -e 'length>0' "$candidates" >/dev/null || return 1
    config="$TMP_DIR/$name.plex-config.json";checked="$TMP_DIR/$name.plex-auth.json"
    wd_plex_job_evidence "$name" "$profile" config >"$config" 2>/dev/null || return 1
    target=$(jq -er '.target|select(type=="string" and length>0)' "$config") || return 1
    while IFS= read -r row;do
        dep=$(jq -r .container <<<"$row")
        info=$(docker_cmd inspect "$dep" 2>/dev/null) && inspect_valid "$info" || continue
        if [[ $(jq -r '.[0].Id' <<<"$info") != "$(jq -r .containerId <<<"$row")" ]];then
            [[ $(jq -r .endedAt <<<"$row") != 0 && -n "$(jq -r '.machineIdentifier // ""' <<<"$row")" ]] || continue
        fi
        endpoint=$(wd_plex_dependency_url "$dep" "$info" 2>/dev/null) || continue
        identity=''
        if [[ $(jq -r .endedAt <<<"$row") == 0 ]];then
            # Open-window classification requires a currently stopped container
            # and the exact still-live verified maintenance lease owner.
            [[ "$target" == "${endpoint%/identity}" || "$target" == "$(jq -r .target <<<"$row")" ]] || continue
            jq -e '.[0].State.Running==false' <<<"$info" >/dev/null || continue
            maintenance_active "$dep";active=$?
            [[ "$active" == 0 && -n "${ACTIVE_MAINTENANCE_LEASE:-}" ]] || continue
        else
            wd_plex_job_evidence "$name" "$profile" check >"$checked" 2>/dev/null || continue
            jq -e '.schema==1 and .verified==true and (.machineIdentifier|type)=="string"' "$checked" >/dev/null || continue
            body="$TMP_DIR/$name.dependency-identity.xml"
            curl --silent --show-error --connect-timeout 4 --max-time 8 --max-filesize 65536 "$endpoint" >"$body" 2>/dev/null || continue
            identity=$(sed -n 's/.*machineIdentifier="\([A-Za-z0-9_-]*\)".*/\1/p' "$body")
            [[ -n "$identity" && "$identity" == "$(jq -r .machineIdentifier "$checked")" ]] || continue
            [[ -z "$(jq -r '.machineIdentifier // ""' <<<"$row")" || "$identity" == "$(jq -r .machineIdentifier <<<"$row")" ]] || continue
        fi
        mutate --arg name "$name" --arg key "$name:$finished" --argjson row "$row" --argjson started "$started" --argjson finished "$finished" --argjson now "$NOW" --arg identity "$identity" '
          (if $identity!="" then .plannedDowntime[$row.id].machineIdentifier=$identity else . end) |
          {status:"maintenance-blocked",dependency:$row.container,windowId:$row.id,startedAt:$started,finishedAt:$finished,
            stoppedAt:$row.startedAt,restartedAt:$row.endedAt,verifiedAt:$now,dependencyAccessVerified:($identity!=""),nativeResult:"failed",successNotClaimed:true} as $outcome |
          .jobs[$name].maintenanceOutcome=$outcome | .maintenanceOutcomes[$key]=$outcome |
          if $identity!="" and (.jobs[$name].runLog.maintenance.issues|type)=="object" then
            .jobs[$name].runLog.maintenance.issues |= with_entries(
              if (.value.message|IN("Config Error: No libraries were found in config","Plex Error: Plex URL is probably invalid"))
                and ((.value.affectedRuns // [])|index($started))!=null
              then .value.maintenanceProofs=(((.value.maintenanceProofs // [])+[$outcome])|unique_by(.startedAt)|sort_by(.startedAt)|.[-150:]) else . end)
          else . end |
          (.observations[$name+":job-failed"] // null) as $prior |
          if $prior!=null then .jobIncidentHistory=((.jobIncidentHistory // [])+[{key:($name+":job-failed"),observation:$prior,archivedAt:$now,reason:"Reclassified from exact Plex maintenance evidence; no successful run claimed"}])|del(.observations[$name+":job-failed"]) else . end' || return 1
        if [[ -n "$identity" ]];then
            JOB_MAINTENANCE_DETAIL="$dep was stopped $(TZ=Asia/Singapore date -d "@$(jq -r .startedAt <<<"$row")" '+%Y-%m-%d %H:%M:%S %Z') to $(TZ=Asia/Singapore date -d "@$(jq -r .endedAt <<<"$row")" '+%H:%M:%S %Z'); current authenticated Plex and configured-library checks passed"
        else JOB_MAINTENANCE_DETAIL="$dep is still stopped under its verified maintenance lease; backend recovery is not yet established";fi
        log INFO "$name: failed run $finished matched verified stopped interval for $dep; retained as maintenance-blocked, never successful; normal completion deadlines remain active"
        return 0
    done < <(jq -c '.[]' "$candidates")
    return 1
}
# END JOB MAINTENANCE CORRELATION

check_job() {
    local name="$1" info="$2" profile rule max_age runtime source file started=0 finished=0 success=0 result=unknown
    local old first old_finished old_success scan since line stamp read_error=false rc key frequency min_runs hours count receipt_history='[]' log_state='{}' run_log='{}' findings='{}' detail="" retract_success=false replace_unverified=false
    profile="${PROFILE_BY_NAME[$name]:-$name}"
    rule=""
    for line in "${JOB_RULES[@]}"; do [[ "${line%%|*}" != "$profile" ]] || rule="$line"; done
    [[ -n "$rule" ]] || return 0
    IFS='|' read -r profile max_age runtime source <<<"$rule"
    [[ -n "$source" ]] || { log INFO "$name: job completion source/deadline not configured"; return 0; }
    old="$(jq -c --arg name "$name" '.jobs[$name] // {}' "$STATE_WORK")"
    first="$(jq -r --argjson now "$NOW" '.firstSeen // $now' <<<"$old")"
    old_finished="$(jq -r '.finished // 0' <<<"$old")"; old_success="$(jq -r '.success // 0' <<<"$old")"
    scan="$(jq -r '.scanned // 0' <<<"$old")"
    file="$TMP_DIR/$name.job"
    # An explicit producer receipt takes precedence over inference from logs.
    if [[ -f "$STATE_DIR/receipts/jobs/$profile.json" ]]; then source="$STATE_DIR/receipts/jobs/$profile.json"; fi
    case "$source" in
        runlog:*)
            if read_native_run_log "$name" "$profile" "${source#runlog:}" "$info" "$old" >"$file" 2>/dev/null &&
                jq -e 'type == "object" and (.reader | type == "object" and .version == 1) and
                    (.started | type == "number" and . >= 0 and . == floor) and
                    (.finished | type == "number" and . >= 0 and . == floor) and
                    (.success | type == "number" and . >= 0 and . == floor) and
                    (.backlog | type == "boolean") and (.incomplete | type == "boolean") and
                    (.findings | type == "object") and (.activeFatal | type == "object") and
                    (.result | IN("unknown", "success", "failed", "completed-errors", "completed-warnings", "completed-unverified"))' "$file" >/dev/null; then
                run_log="$(jq -c .reader "$file")"
                mutate --arg name "$name" --slurpfile evidence "$file" --argjson now "$NOW" \
                    '.jobs //= {} | .jobs[$name] = ((.jobs[$name] // {firstSeen:$now,started:0,finished:0,success:0,result:"unknown",scanned:$now,logState:{},history:[]}) | .runLog=$evidence[0].reader)' || return 1
                if [[ "$(jq -r .backlog "$file")" == true ]]; then
                    log INFO "$name: native-log scan in progress; saved cursor, retaining previous job findings" || return 1
                    job_deadlines "$name" "$first" "$(jq -r '.started // 0' <<<"$old")" "$old_finished" "$max_age" "$runtime" || return 1
                    while IFS= read -r key; do FROZEN_KEYS["$key"]=1; done < <(jq -r --arg prefix "$name:job-" '.observations | keys[] | select(startswith($prefix))' "$STATE_WORK")
                    return 0
                fi
                started="$(jq -r .started "$file")"; finished="$(jq -r .finished "$file")"
                success="$(jq -r .success "$file")"; result="$(jq -r .result "$file")"
                findings="$(jq -c .findings "$file")"
                detail="$(jq -r '"Distinct recorded reasons (capped at 32 per severity): fatal=\((.fatal.keys // []) | length), errors=\((.errors.keys // []) | length), warnings=\((.warnings.keys // []) | length). " +
                    ([.fatal.examples[]?, .errors.examples[]?, .warnings.examples[]?] | .[0:5] | join("; "))' <<<"$findings")"
                if [[ "$(jq -r '(.activeFatal.keys // []) | length > 0' "$file")" == true ]]; then
                    observe "$name:job-fatal" CRITICAL "Active native run logged a fatal failure: $(jq -r '.activeFatal.examples | join("; ")' "$file"); processing failure does not trigger a container restart" || return 1
                fi
                [[ "$(jq -r .incomplete "$file")" != true ]] || read_error=true
            else read_error=true; fi ;;
        receipt)
            observe "$name:job-evidence" WARNING "Internal scheduler needs producer receipts: --record-job $profile EXIT_CODE START_EPOCH; no completion/success is inferred from container uptime" || return 1
            return 0 ;;
        native:*)
            docker_cmd exec "$name" head -c "$JOB_READ_MAX_BYTES" -- "${source#native:}" >"$file" 2>/dev/null || read_error=true
            if [[ "$read_error" == false ]] && jq -e 'type == "object" and (.state | type == "string") and
                (.heartbeat_at | type == "string") and (.pid | type == "number" and . > 0) and
                ((.last_run_status // "unknown") | . == "unknown" or . == "success" or . == "failed")' "$file" >/dev/null 2>&1; then
                started="$(epoch_value "$(jq -r '.last_run_started // ""' "$file")")"
                finished="$(epoch_value "$(jq -r '.last_run_finished // ""' "$file")")"
                success="$(epoch_value "$(jq -r '.last_success // ""' "$file")")"
                result="$(jq -r '.last_run_status // "unknown"' "$file")"
            else read_error=true; fi ;;
        dockerlogs|log:*)
            since=$((scan > 0 ? scan - 300 : NOW - (max_age > 0 ? max_age * 3600 : 86400)))
            if [[ "$source" == dockerlogs ]]; then
                docker_cmd logs --timestamps --since "$since" --tail 2000 "$name" 2>&1 | command tail "-c$JOB_READ_MAX_BYTES" >"$file"; rc=$?
            else
                docker_cmd exec "$name" tail "-c$JOB_READ_MAX_BYTES" -- "${source#log:}" >"$file" 2>/dev/null; rc=$?
            fi
            if (( rc != 0 )); then read_error=true
            else
                sed -E $'s/\033\\[[0-9;]*[[:alpha:]]//g' "$file" >"$file.clean" && mv -f -- "$file.clean" "$file" || return 1
                if [[ "$profile" == recyclarr ]]; then
                    parse_recyclarr_log "$file" "$info" "$old" || return 1
                    started="$JOB_LOG_STARTED"; finished="$JOB_LOG_FINISHED"; success="$JOB_LOG_SUCCESS"; result="$JOB_LOG_RESULT"
                    receipt_history="$JOB_LOG_HISTORY"; log_state="$JOB_LOG_STATE"
                else
                # Only a whole-run banner counts. Collection/playlist/test-run
                # banners do not. A banner proves completion, not success.
                if [[ "$profile" == kometa ]]; then
                    stamp="$(grep -E 'Starting ([0-9]{1,2}:[0-9]{2} )?Run[[:space:]|=]*$' "$file" | command tail -n1 || true)"
                    stamp="${stamp%% *}"
                    [[ ! "$stamp" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]] || started="$(epoch_value "$stamp")"
                    line="$(grep -E 'Finished ([0-9]{1,2}:[0-9]{2} )?Run[[:space:]|=]*$' "$file" | command tail -n1 || true)"
                elif [[ "$profile" == imagemaid ]]; then
                    stamp="$(grep -E 'Script Started' "$file" | command tail -n1 || true)"; stamp="${stamp%% *}"
                    [[ ! "$stamp" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]] || started="$(epoch_value "$stamp")"
                    line="$(grep -E 'ImageMaid Finished' "$file" | command tail -n1 || true)"
                else line=""; fi
                stamp="${line%% *}"
                if [[ "$stamp" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]]; then finished="$(epoch_value "$stamp")"; fi
                if (( finished > 0 )); then result=completed-unverified; fi
                fi
            fi ;;
        docker)
            started="$(epoch_value "$(jq -r '.[0].State.StartedAt // ""' <<<"$info")")"
            if [[ "$(jq -r '.[0].State.Status' <<<"$info")" == exited ]]; then
                finished="$(epoch_value "$(jq -r '.[0].State.FinishedAt // ""' <<<"$info")")"
                if [[ "$(jq -r '.[0].State.ExitCode' <<<"$info")" == 0 ]]; then success="$finished"; result=success; else result=failed; fi
            fi ;;
        /*)
            if head -c "$JOB_READ_MAX_BYTES" -- "$source" >"$file" && jq -e 'type == "object" and
                (.startedAt | type == "number" and . >= 0 and . == floor) and
                (.finishedAt | type == "number" and . > 0 and . == floor) and
                (.successfulAt | type == "number" and . >= 0 and . == floor) and
                (.exitCode | type == "number" and . >= 0 and . <= 255 and . == floor) and
                ((.successfulRuns // []) | type == "array" and all(.[]; type == "number" and . >= 0 and . == floor))' "$file" >/dev/null 2>&1; then
                started="$(jq -r .startedAt "$file")"; finished="$(jq -r .finishedAt "$file")"; success="$(jq -r .successfulAt "$file")"
                if [[ "$(jq -r .exitCode "$file")" == 0 ]]; then result=success; else result=failed; fi
                receipt_history="$(jq -c '.successfulRuns // []' "$file")"
                jq -e --argjson now "$NOW" 'all(.[]; . <= ($now+300))' <<<"$receipt_history" >/dev/null || read_error=true
            else read_error=true; fi ;;
        *) read_error=true ;;
    esac
    if [[ "$result" == success ]] && (( finished <= 0 || success != finished )); then read_error=true; fi
    if [[ "$read_error" == true ]] || (( started > NOW + 300 || finished > NOW + 300 || success > NOW + 300 || started < 0 || finished < 0 || success < 0 || success > finished )); then
        observe "$name:job-evidence" WARNING "Job completion evidence unavailable/invalid; source=$source requires review" || return 1
        if [[ "$source" == runlog:* ]]; then
            job_deadlines "$name" "$first" "$(jq -r '.started // 0' <<<"$old")" "$old_finished" "$max_age" "$runtime" || return 1
        fi
        # Keep the last valid evidence; never clear a failure from a bad read.
        while IFS= read -r key; do FROZEN_KEYS["$key"]=1; done < <(jq -r --arg prefix "$name:job-" '.observations | keys[] | select(startswith($prefix))' "$STATE_WORK")
        # Missing run logs cannot mask a Docker availability/health failure.
        # Job evidence never authorizes restarts; Docker recovery has its own
        # permissions, thresholds, maintenance leases and post-restart checks.
        [[ "$source" == runlog:* ]] || RECOVERY_BLOCKED["$name"]=1
        return 0
    fi
    # Docker's receive timestamp can be a few seconds after the native footer.
    # Permit the first complete native result to replace a nearby legacy banner
    # result, including errors; never apply this exception to a prior failure.
    if [[ "$source" == runlog:* && "$result" != unknown && "$result" != completed-unverified &&
        "$(jq -r '.result // "unknown"' <<<"$old")" == completed-unverified &&
        "$(jq -r '.evidenceSource // ""' <<<"$old")" != "$source" ]] &&
        (( finished > 0 && old_finished >= finished && old_finished - finished <= 300 )); then
        replace_unverified=true
    fi
    if [[ "$result" == unknown ]] || { [[ "$replace_unverified" == false ]] && (( finished > 0 && finished < old_finished )); }; then
        result="$(jq -r '.result // "unknown"' <<<"$old")"
    fi
    if [[ "$(jq -r '.result // "unknown"' <<<"$old")" == failed ]] && (( finished <= old_finished )); then
        result=failed
    fi
    (( started > 0 )) || started="$(jq -r '.started // 0' <<<"$old")"
    [[ "$replace_unverified" == true ]] || { (( finished >= old_finished )) || finished="$old_finished"; }
    if [[ "$source" == runlog:* && "$result" != success ]] && (( finished > 0 && finished == old_success && success < old_success )); then
        # A notification/report error appended after the footer can revise the
        # same run. Do not keep its earlier clean timestamp as verified success.
        retract_success=true
    else
        (( success >= old_success )) || success="$old_success"
    fi
    printf '%s' "$run_log" >"$TMP_DIR/$name.reader.json" || return 1
    printf '%s' "$log_state" >"$TMP_DIR/$name.log-state.json" || return 1
    printf '%s' "$receipt_history" >"$TMP_DIR/$name.receipt-history.json" || return 1
    mutate --arg name "$name" --arg result "$result" --argjson first "$first" --argjson started "$started" \
        --argjson finished "$finished" --argjson success "$success" --argjson scanned "$NOW" --slurpfile receipt_history_file "$TMP_DIR/$name.receipt-history.json" --slurpfile log_state_file "$TMP_DIR/$name.log-state.json" \
        --slurpfile run_log_file "$TMP_DIR/$name.reader.json" --argjson retract "$retract_success" --arg evidence_source "$source" \
        '$run_log_file[0] as $run_log | .jobs //= {} | (.jobs[$name].history // []) as $history | (.jobs[$name].weeklyReview // null) as $review | (.jobs[$name].maintenanceOutcome // null) as $priorMaintenance |
            .jobs[$name]={firstSeen:$first,started:$started,finished:$finished,success:$success,result:$result,scanned:$scanned,logState:$log_state_file[0],runLog:$run_log,evidenceSource:$evidence_source,
                weeklyReview:$review,maintenanceOutcome:(if $result=="failed" and $priorMaintenance.finishedAt==$finished then $priorMaintenance else null end),history:(($history + $receipt_history_file[0] + (if $result == "success" and $success > 0 then [$success] else [] end)) | unique | map(select(. >= ($scanned - 28*86400) and (($retract | not) or . != $finished))))}' || return 1
    if [[ "$result" == failed ]]; then
        local error_detail="" partial_counts=""
        if [[ "$source" == native:* ]]; then
            error_detail="$(jq -r '(.last_error // "No failure detail recorded") | tostring |
                gsub("(?i)authorization[=: ]+(bearer[ ]+|basic[ ]+)?[^ ,;\\r\\n]+"; "authorization=[REDACTED]") |
                gsub("(?i)https?://[^/@[:space:]]+@"; "[URL-CREDENTIALS-REDACTED]@") |
                gsub("(?i)(api[_-]?key|token|password|authorization)[=: ]+[^ ,;\\n]+"; "[REDACTED]") |
                gsub("[\\r\\n]"; " ") | .[0:500]' "$file")"
        elif [[ "$source" == runlog:* ]]; then
            error_detail="Native run logged a fatal failure. $detail; log=${source#runlog:}"
        elif [[ "$profile" == recyclarr ]];then
            error_detail=$(jq -r '[.findings[]?.message]|.[0:4]|join("; ")|.[0:500]' <<< "$log_state") || return 1
        fi
        if wd_match_job_maintenance "$name" "$profile" "$started" "$finished" "$file";then
            observe "$name:job-maintenance" WARNING "Most recent job was blocked during verified Plex maintenance. $JOB_MAINTENANCE_DETAIL. Native result remains failed; no successful processing is claimed. Awaiting the next scheduled run; normal completion deadlines and Docker availability checks remain active." 1 "$profile:$finished" || return 1
        elif [[ "$source" == native:* ]] && ((started>finished)) && jq -e --arg key "$name:job-partial" --arg evidence "$profile:$finished" '.observations[$key].evidenceIdentity==$evidence' "$STATE_WORK" >/dev/null;then
            FROZEN_KEYS["$name:job-partial"]=1
            log INFO "$name: retaining the prior completed partial outcome while the next native run is active; no new completion claimed" || return 1
        elif [[ "$source" == native:* ]] && partial_counts=$(wd_native_partial_counts "$file");then
            mutate --arg name "$name" --argjson finished "$finished" --argjson now "$NOW" '
              (.observations[$name+":job-failed"] // null) as $prior|
              if $prior!=null and (.jobs[$name].finished==$finished) then
               .jobIncidentHistory=((.jobIncidentHistory // [])+[{key:($name+":job-failed"),observation:$prior,archivedAt:$now,reason:"Native per-item accounting proves partial processing; no successful whole-run claim"}])|del(.observations[$name+":job-failed"]) else . end' || return 1
            observe "$name:job-partial" WARNING "Native run completed with item failures: $(jq -r '"succeeded=\(.succeeded), failed=\(.failed), processed=\(.processed)"' <<< "$partial_counts"). Native overall result remains failed; last successful run is unchanged. ${error_detail:-Review native findings.} Docker availability and recovery are independent." "$FAILURE_CONFIRM_SCANS" "$profile:$finished" || return 1
        else
            observe "$name:job-failed" CRITICAL "Most recent scheduled job failed; finished_epoch=$finished; last_success_epoch=$success. ${error_detail:-Review the scheduled job log or completion record.} Container availability is checked separately" "$FAILURE_CONFIRM_SCANS" "$profile:$finished" || return 1
        fi
    fi
    if [[ "$source" == runlog:* ]]; then
        if (( started > finished )); then
            log INFO "$name: native scheduled run active; started_epoch=$started; previous_completion_epoch=$finished; previous_result=$result" || return 1
        fi
        if [[ "$result" == completed-errors ]]; then
            observe "$name:job-errors" WARNING "Run completed with processing errors; finished_epoch=$finished. $detail; log=${source#runlog:}. Docker availability is checked separately" "$FAILURE_CONFIRM_SCANS" "$profile:$finished" || return 1
        elif [[ "$result" == completed-warnings ]]; then
            observe "$name:job-warnings" WARNING "Run completed with warnings; finished_epoch=$finished. $detail; log=${source#runlog:}" "$FAILURE_CONFIRM_SCANS" "$profile:$finished" || return 1
        elif [[ "$result" == success ]] && (( started <= finished )); then
            log_healthy "$name:job" "$name: native run completed without reported errors or warnings; finished_epoch=$finished; log=${source#runlog:}" || return 1
        fi
    fi
    if [[ "$result" == completed-unverified && "$REQUIRE_VERIFIED_JOB_SUCCESS" == true ]]; then
        observe "$name:job-unverified" WARNING "Whole-run completion banner observed; success not established. Configure a producer receipt to verify outcome" || return 1
    fi
    if [[ "$profile" == recyclarr && "$result" == success && "$source" == dockerlogs ]];then
        local native_warnings
        native_warnings=$(jq -rc --argjson finished "$finished" '[.reviewRuns[]?|select(.finished==$finished)|.findings[]?|select(.severity=="WARNING")|.message]|unique' <<< "$log_state") || return 1
        if jq -e 'length>0' <<< "$native_warnings" >/dev/null;then
            observe "$name:job-warnings" WARNING "Recyclarr native scheduler completed with warnings: $(jq -r '.[0:4]|join("; ")' <<< "$native_warnings"); sync is not rerun by this monitor" || return 1
        fi
    fi
    [[ "$result" != success || "$finished" -le "$started" ]] || sd_record_timing "job/$name" "$((finished-started))" 0 || true
    job_deadlines "$name" "$first" "$started" "$finished" "$max_age" "$runtime" || return 1
    for frequency in "${JOB_FREQUENCY_RULES[@]}"; do
        IFS='|' read -r key min_runs hours <<<"$frequency"
        [[ "$key" == "$profile" ]] || continue
        local frequency_manifest="${TMP_DIR:-/tmp}/job-frequency-$name.json" frequency_native
        if container_update_schedule "$name" >"$frequency_manifest" 2>/dev/null && frequency_native=$(sd_native_gap "$frequency_manifest");then
            local native_gap;native_gap=$(jq -r .maxGapSeconds <<<"$frequency_native")
            if [[ "$native_gap" =~ ^[1-9][0-9]*$ ]];then
                min_runs=$((hours*3600/native_gap));((min_runs>=1)) || min_runs=1
            fi
        fi
        if (( NOW - first >= hours * 3600 )); then
            count="$(jq -r --arg name "$name" --argjson cutoff "$((NOW - hours * 3600))" '[.jobs[$name].history[] | select(. >= $cutoff)] | length' "$STATE_WORK")"
            if (( count < min_runs )); then observe "$name:job-frequency" CRITICAL "Only $count successful runs observed in ${hours}h; expected at least $min_runs" || return 1; fi
        fi
    done
}

# SERVICE_SPECS are reusable installed-app profiles, not a required container list.
# A complete Docker inventory is required before retiring an absent app. Daemon
# errors freeze existing observations and never imply uninstall/recovery.
retire_inventory_service() {
    local name="$1" scans
    mutate --arg name "$name" --argjson now "$NOW" '.inventory //= {} | .inventory[$name]=((.inventory[$name] // {})+{missing:((.inventory[$name].missing // 0)+1),checkedAt:$now})' || return 1
    scans=$(jq -r --arg name "$name" '.inventory[$name].missing' "$STATE_WORK")
    FROZEN["$name"]=1
    ((scans>=2)) || return 0
    mutate --arg name "$name" --argjson now "$NOW" '
      if (.inventory[$name].retiredAt // 0)==0 then
        .inventory[$name].retiredAt=$now |
        .inventoryOutbox //= {} | .inventoryOutbox[$name]={at:$now,message:("Removed from complete Docker inventory on two observations; monitoring retired. No container recreated; prior alerts closed as retired, not recovered.")} |
        .observations |= with_entries(if (.key|startswith($name+":")) then .value.active=false|.value.retired=true else . end) |
        del(.services[$name],.recovery[$name],.jobs[$name],.flapping[$name])
      else . end' || return 1
}

# Read-only scheduler evidence. A scheduler can be healthy while its last job
# reported findings; job outcome remains monitored separately. Update readiness
# additionally requires an idle job so a native recreation does not interrupt it.
scheduler_readiness() {
    local name="$1" purpose="$2" processes file profile rule configured_profile log_age configured_age configured_runtime configured_source
    profile=$(sd_profile "$name") || profile=$name
    log_age=6;[[ "$profile" != imagemaid ]] || log_age=192
    for rule in "${JOB_RULES[@]}";do
        IFS='|' read -r configured_profile configured_age configured_runtime configured_source <<<"$rule"
        [[ "$configured_profile" != "$profile" ]] || { log_age="$configured_age";break; }
    done
    [[ "$log_age" =~ ^[1-9][0-9]*$ ]] && ((log_age<=8760)) || return 1
    processes=$(docker_cmd top "$name" -eo pid,comm,args) || return 1
    if [[ "$profile" == recyclarr ]];then
      grep -q 'supercronic' <<<"$processes" || return 1
      docker_cmd exec "$name" sh -c 'test -r /tmp/crontab && recyclarr --version >/dev/null' >/dev/null 2>&1 || return 1
      if [[ "$purpose" == update ]] && grep -Eq '(^|[ /])(cron\.sh|recyclarr[[:space:]]+sync)([[:space:]]|$)' <<<"$processes";then
        jq -n '{ready:false,classification:"busy",source:"native-scheduler",detail:"Recyclarr scheduled sync is active; update deferred"}'
      else jq -n '{ready:true,classification:"ready",source:"native-scheduler",detail:"Recyclarr cron scheduler, crontab and application binary verified; job outcome is monitored separately"}';fi
      return
    fi
    case "$profile" in kometa) file=/config/logs/meta.log;;imagemaid) file=/config/logs/imagemaid.log;;*) return 1;;esac
    grep -Eq "(^|[ /])$profile\\.py([[:space:]]|$)" <<<"$processes" || return 1
    docker_cmd exec -i "$name" python3 - "$profile" "$file" "$purpose" "$log_age" <<'PY'
import datetime, json, os, re, stat, sys, time
from zoneinfo import ZoneInfo
profile, path, purpose = sys.argv[1:4]
max_age=int(sys.argv[4]) if len(sys.argv)>4 else (6 if profile=='kometa' else 192)
fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
with os.fdopen(fd,'rb') as f:
    info=os.fstat(f.fileno());assert stat.S_ISREG(info.st_mode)
    assert 0 <= time.time()-info.st_mtime <= max_age*3600
    head=f.read(65536).decode('utf-8','replace')
    f.seek(max(0,info.st_size-262144));tail=f.read(262144).decode('utf-8','replace')
zone=ZoneInfo('Asia/Singapore')
def stamp(line):
    m=re.match(r'\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})',line)
    return datetime.datetime.strptime(m[1],'%Y-%m-%d %H:%M:%S').replace(tzinfo=zone).timestamp() if m else 0
started=finished=0;runtime=False
for line in (head+'\n'+tail).splitlines():
    t=stamp(line)
    if profile=='kometa':
        if re.search(r'\|\s*Starting (?:\d{2}:\d{2} )?Run\s*\|',line):started=max(started,t)
        if re.search(r'Start Time:.*Finished:.*Run Time:',line):finished=max(finished,t);runtime=True
    else:
        if 'Validating Options' in line:started=max(started,t)
        if 'ImageMaid Finished' in line:finished=max(finished,t)
        if 'Total Runtime' in line:runtime=True
# Health verifies the resident scheduler and native startup/progress evidence.
# A recreated scheduler may wait hours before its first scheduled job; that is
# not a failed installation. Dispatching a new update still requires an idle run.
native_startup=any(stamp(line)>0 and re.search(r'\['+re.escape(profile)+r'\.py:\d+\]',line) for line in (head+'\n'+tail).splitlines())
assert started>0 or (purpose=='health' and native_startup),'Native scheduler startup/run evidence is not recognized'
idle=started>0 and runtime and finished>=started
ready=idle if purpose=='update' else True
if idle:
    detail='Scheduler process and native whole-run completion verified; job findings remain independently monitored'
elif purpose=='health':
    detail='Scheduler process and recent native startup/progress verified; current job may be active or awaiting its schedule. Completion and processing findings are monitored separately'
else:
    detail='Native scheduled job is active or completion is unproven; update deferred'
print(json.dumps({'ready':bool(ready),'classification':'ready' if ready else 'busy','source':'native-scheduler',
 'detail':detail}))
PY
}

plex_sessions_summary() {
    # Parse only decisions/counts; never print session titles, users or tokens.
    php -r '
      $x=@simplexml_load_string(stream_get_contents(STDIN),"SimpleXMLElement",LIBXML_NONET);
      if(!$x||$x->getName()!=="MediaContainer"||!isset($x["size"])||!preg_match("/^[0-9]+$/",(string)$x["size"]))exit(1);
      $total=0;$transcodes=0;$remux=0;$unknown=0;
      foreach($x->children() as $session){
        if(!in_array($session->getName(),["Video","Track","Photo"],true)){ $unknown++;continue; }
        $total++;$transcode=false;$copy=false;$uncertain=false;
        foreach($session->xpath(".//TranscodeSession|.//Media|.//Stream") as $node){
          $isTranscode=$node->getName()==="TranscodeSession";$decisions=[];
          foreach(["videoDecision","audioDecision"] as $key)if(isset($node[$key]))$decisions[]=(string)$node[$key];
          if($node->getName()==="Stream" && in_array((string)$node["streamType"],["1","2"],true) && isset($node["decision"]))$decisions[]=(string)$node["decision"];
          if($isTranscode && !$decisions)$uncertain=true;
          foreach($decisions as $decision){
            $d=strtolower(str_replace([" ","_","-"],"",$decision));
            if($d==="transcode")$transcode=true;
            elseif(!in_array($d,["copy","directplay","directstream","none"],true))$uncertain=true;
          }
          if($isTranscode && $decisions && !$transcode && !$uncertain)$copy=true;
        }
        if($transcode)$transcodes++;elseif($uncertain)$unknown++;elseif($copy)$remux++;
      }
      if($total!==(int)$x["size"])exit(1);
      $processes=(int)$argv[1];$background=max(0,$processes-$transcodes-$remux);
      $ready=$transcodes===0 && $background===0 && $unknown===0;
      echo json_encode(["ready"=>$ready,"classification"=>$ready?"ready":($unknown?"unverified":"busy"),"source"=>"plex-transcode-activity","sessions"=>$total,"transcodingSessions"=>$transcodes,"directStreamSessions"=>$remux,"backgroundTranscoders"=>$background,"unverifiedSessions"=>$unknown,
        "detail"=>$unknown?"Plex playback/transcode decisions are incomplete; update deferred":($ready?"No audio/video transcoding; ".($total-$remux)." direct-play and ".$remux." direct-stream session(s) allowed; playback may briefly reconnect during update":$transcodes." transcoding session(s), ".$background." background transcoder(s); update deferred")]);
    ' "$1"
}
plex_update_readiness() {
    local name="$1" processes output
    output=$(docker_cmd top "$name" -eo pid,comm) || return 1
    processes=$(awk 'NR>1 && /Plex Transcoder/ {n++} END {print n+0}' <<<"$output")
    docker_cmd exec "$name" sh -c '
      token=$(sed -n "s/.*PlexOnlineToken=\"\([^\"]*\)\".*/\1/p" "/config/Library/Application Support/Plex Media Server/Preferences.xml")
      case "$token" in ""|*[!A-Za-z0-9_-]*) exit 1;;esac
      printf "header = \"X-Plex-Token: %s\"\n" "$token" | curl --config - --silent --fail --noproxy "*" --max-time 5 --max-filesize 262144 http://127.0.0.1:32400/status/sessions' 2>/dev/null | plex_sessions_summary "$processes"
}

arr_activity_summary() {
    jq -e '
      if (.commands|type)!="array" or (.queue.records|type)!="array" or (.queue.totalRecords|type)!="number" or .queue.totalRecords>(.queue.records|length) then error("Incomplete Arr activity evidence") else . end |
      # Queued native commands survive restart. Only active file-changing or
      # unknown operations block; routine checks/searches may be interrupted.
      def routine: (.name // .body.name // ""|ascii_downcase) as $n |
        ["checkhealth","rsssync","refreshmonitoreddownloads","applicationupdatecheck","messagingcleanup","trimlog","housekeeping","episodesearch","moviessearch","moviesearch","seasonsearch","seriessearch","missingepisodesearch","cutoffunmetepisodesearch","missingmoviessearch","cutoffunmetmoviessearch"] | index($n)!=null;
      [.commands[]|select((.status|ascii_downcase)=="started" or (.status|ascii_downcase)=="running")|select((.body.requiresDiskAccess // false)==true or (routine|not))] as $commands |
      [.queue.records[]|select((.trackedDownloadState // ""|ascii_downcase)=="importing")] as $imports |
      {ready:($commands|length)==0 and ($imports|length)==0,classification:(if ($commands|length)+($imports|length)>0 then "busy" else "ready" end),source:"native-arr-activity",apiCapability:.apiCapability,activeCommands:($commands|length),activeImports:($imports|length),detail:(if ($commands|length)+($imports|length)>0 then "Active Arr file-changing/unknown command or import; update deferred until completion" else "No protected Arr file operation; queued commands, downloading, pending four-hour post-processing and import warnings allow updates" end)}'
}
arr_update_readiness() (
    local name="$1" profile metadata key port base app work root record commands queue
    profile=$(sd_profile "$name") || profile=$name
    case "$profile" in sonarr) app=Sonarr;;radarr) app=Radarr;;*) return 1;;esac
    metadata=$(docker_cmd exec "$name" sh -c '
      config=/config/config.xml
      sed -n "s:.*<ApiKey>\\([^<]*\\)</ApiKey>.*:key=\\1:p; s:.*<Port>\\([^<]*\\)</Port>.*:port=\\1:p; s:.*<UrlBase>\\([^<]*\\)</UrlBase>.*:base=\\1:p" "$config"' </dev/null) || return 1
    key=$(sed -n 's/^key=//p' <<<"$metadata");port=$(sed -n 's/^port=//p' <<<"$metadata");base=$(sed -n 's/^base=//p' <<<"$metadata")
    [[ "$key" =~ ^[a-zA-Z0-9]+$ && "$port" =~ ^[0-9]+$ && "$base" != *[[:space:]]* ]] || return 1
    work=$(mktemp -d "${TMP_DIR:-/tmp}/arr-readiness.XXXXXX") || return 1
    trap 'rm -rf -- "$work"' EXIT
    # API keys stay on stdin, never command arguments or returned evidence.
    arr_contract_get() {
        local url="$1" secret="$2" output="$3"
        printf 'header = "X-Api-Key: %s"\n' "$secret" | docker_cmd exec -i "$name" curl --config - --noproxy '*' \
          --silent --fail --connect-timeout 3 --max-time 6 --max-filesize 4194304 "$url" >"$output" 2>/dev/null && jq -e . "$output" >/dev/null
    }
    record="$work/$app-contract.json";commands="$work/commands.json";queue="$work/queue.json"
    arr_contract_discover "$app" "http://127.0.0.1:$port${base%/}" "$key" "$work" "$record" || return 1
    root=$(jq -er .root "$record") || return 1
    arr_contract_get "$root/command" "$key" "$commands" && arr_contract_validate "$app" /command "$commands" || return 1
    arr_contract_get "$root/queue?page=1&pageSize=1000&includeUnknownMovieItems=true&includeUnknownSeriesItems=true" "$key" "$queue" && arr_contract_validate "$app" /queue "$queue" || return 1
    jq -n --slurpfile commands "$commands" --slurpfile queue "$queue" --slurpfile capability "$record" \
      '{commands:$commands[0],queue:$queue[0],apiCapability:$capability[0]}' | arr_activity_summary
)



sab_readiness() {
    local purpose="$1" name="${2:-sabnzbd}" tools processes
    processes=$(docker_cmd top "$name" -eo pid,comm) || return 1
    tools=$(awk 'NR>1 && $2 ~ /^(unrar|rar|7z|7za|7zz|7zzs|unzip|par2|par2repair|par2cmdline.*)$/ {n++} END {print n+0}' <<<"$processes")
    docker_cmd exec -i "$name" /lsiopy/bin/python3 - "$purpose" "$tools" <<'PY'
import configobj,json,sys,urllib.parse,urllib.request
c=configobj.ConfigObj('/config/sabnzbd.ini',interpolation=False)['misc']
q=urllib.parse.urlencode({'mode':'queue','output':'json','apikey':c['api_key'],'limit':1000})
url='http://127.0.0.1:'+str(c.get('port',8080))+'/api?'+q
with urllib.request.urlopen(url,timeout=5) as r:d=json.load(r)['queue']
assert isinstance(d,dict) and isinstance(d.get('status'),str) and isinstance(d.get('slots'),list)
# Waiting for the four-hour batch and resumable downloading are not active
# post-processing. Failed history entries are terminal, handled by the monitor.
active={'checking','quickcheck','verifying','repairing','extracting','unpacking','moving','running','postprocessing'}
waiting={'idle','queued','paused','completed','failed','deleted','downloading','fetching','grabbing','propagating','stopped'}
def classify(slots):
    states=[str(s.get('status','')).replace(' ','').lower() for s in slots]
    return sum(v in active for v in states),sum(v not in active|waiting for v in states)
busy,unknown=classify(d['slots'])
b,u=classify([{'status':d['status']}]);busy+=b;unknown+=u
q=urllib.parse.urlencode({'mode':'history','output':'json','apikey':c['api_key'],'limit':1000})
with urllib.request.urlopen('http://127.0.0.1:'+str(c.get('port',8080))+'/api?'+q,timeout=5) as r:h=json.load(r)['history']
assert isinstance(h.get('slots'),list)
assert int(h.get('ppslots',0))<=len(h['slots']),'Post-processing history slice incomplete'
b,u=classify(h['slots']);busy+=b;unknown+=u
# Direct unpack may be active while the queue still says Downloading.
tools=int(sys.argv[2]) if len(sys.argv)>2 else 0
busy+=tools
ready=not busy and not unknown if sys.argv[1]=='update' else True
print(json.dumps({'ready':ready,'classification':'ready' if ready else ('unverified' if unknown else 'busy'),'source':'native-sab-api',
 'detail':('SAB queue/history verified; downloading, queued and pending four-hour post-processing jobs allow updates; downloads resume after restart' if ready else 'SAB active post-processing/tool processes='+str(busy)+', unknown job statuses='+str(unknown)+'; existing work retained and update retries after completion')}))
PY
}

# Independent supervision of the hourly audit avoids relying on that audit to
# report its own absence. Removed/disabled audit jobs leave no active check.
watchdog_check_execution_audit() {
    local catalog="$TMP_DIR/execution-audit-catalog.json" schedule="${USER_SCRIPTS_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}" record first cutoff window
    usr_scripts_catalog "$schedule" "${USER_SCRIPTS_PHYSICAL_ROOT:-$(dirname "$schedule")/scripts}" >"$catalog" || return 0
    jq -e 'any(.jobs[];.role=="backup_health_audit" and .present and .enabled)' "$catalog" >/dev/null || return 0
    mutate --argjson now "$NOW" '.executionAuditFirstSeen //= $now' || return 1
    first=$(jq -r .executionAuditFirstSeen "$STATE_WORK")
    window=$(usr_scripts_due_window "$catalog" backup_health_audit "$NOW" 900 288000) || return 0
    cutoff=$(jq -r .cutoff <<<"$window")
    record="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}/backup_health_audit.json"
    [[ -f "$record" ]] || record="$STATUS_DIR/execution/backup_health_audit.json"
    if [[ ! -f "$record" ]];then
        ((first>=cutoff)) || observe monitor:execution-audit WARNING 'Backup/runtime audit has not published completion evidence; independent monitoring requires review'
    elif ((first>=cutoff)) && jq -e '.executionStatus=="RUNNING" and (.lastCompletedAt // 0)==0' "$record" >/dev/null;then return 0
    elif ! jq -e --argjson cutoff "$cutoff" '.executionStatus!="FAILED" and (.lastCompletedAt // 0)>=$cutoff' "$record" >/dev/null;then
        observe monitor:execution-audit WARNING 'Backup/runtime audit failed or missed its scheduled completion allowance; producer evidence retained'
    fi
}

watchdog_schedule_inventory() {
    local file="${USER_SCRIPTS_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}" result="$TMP_DIR/script-schedules.json" row id ids='[]' reload=false
    if ! usr_scripts_reconcile "$file" "${USER_SCRIPTS_PHYSICAL_ROOT:-$(dirname "$file")/scripts}" docker_service_watchdog >"$result";then
      observe monitor:script-schedules WARNING "User Scripts schedule inventory unavailable; source files preserved; native cleanup deferred" || return 1;return 0
    fi
    if [[ $(jq -r '.cronReloadPending // false' "$result") == true ]];then timeout --kill-after=3 12 update_cron || return 1;reload=true;fi
    while IFS= read -r row;do
      id=$(jq -r .id <<<"$row")
      mutate --arg id "schedule:$id" --argjson now "$NOW" --argjson event "$row" '.inventoryOutbox //= {} | .inventoryOutbox[$id]={at:$now,message:("User Scripts schedule cleanup: removed references "+($event.removed|join(", "))+"; runtime mirror synchronized="+($event.runtimeSynced|tostring)+"; custom cron updated="+($event.cronUpdated|tostring)+". Active jobs/locks and historical logs retained.")}' || return 1
      ids=$(jq -nc --argjson ids "$ids" --arg id "$id" '$ids+[$id]')
    done < <(jq -c '.events[]?' "$result")
    if [[ "$ids" != '[]' ]];then save_state || return 1;fi
    if [[ "$ids" != '[]' || "$reload" == true ]];then usr_scripts_registry_ack "$ids" "$reload" || return 1;fi
}

container_update_schedule() {
    # Read scheduling inputs only; no Docker/app setting is changed. Unknown
    # syntax defers that app rather than guessing a time or changing its clock.
    local name="$1" info zone profile
    profile=$(sd_profile "$name") || profile=unknown
    valid_service_name "$name" || return 2
    [[ "$profile" != unknown ]] || { printf '{"schema":1,"verified":false,"events":[],"detail":"Installed scheduling role unavailable"}\n';return 0; }
    case "$profile" in
      kometa|imagemaid|metafusion)
        docker_cmd exec -i "$name" python3 - "$profile" <<'PYSCHEDULE'
import datetime,json,os,re,sys,time
from pathlib import Path
name=sys.argv[1];events=[]
zone=os.environ.get('TZ') or ('UTC' if time.timezone==0 else str(datetime.datetime.now().astimezone().tzinfo))
def add(label,cron,duration=0):events.append(dict(label=label,cron=cron,timezone=zone,durationSeconds=duration))
def clock(v):
    m=re.fullmatch(r'(\d{2}):(\d{2})',v.strip());assert m and int(m[1])<24 and int(m[2])<60,'Invalid native schedule time'
    return str(int(m[2]))+' '+str(int(m[1]))
try:
    if name=='kometa':
        assert os.environ.get('KOMETA_RUN','false').lower() not in ('true','1'),'One-shot startup mode needs review'
        values=os.environ.get('KOMETA_TIME','').split(',');assert values and all(v.strip() for v in values),'Native schedule unavailable'
        for v in values:add('Kometa scheduled run',clock(v)+' * * *')
    elif name=='imagemaid':
        values=os.environ.get('SCHEDULE','').split(',');assert values and all(v.strip() for v in values)
        days={'sunday':0,'monday':1,'tuesday':2,'wednesday':3,'thursday':4,'friday':5,'saturday':6}
        for v in values:
            parts=v.strip().split('|');assert 1<=len(parts)<=3
            dow='*'
            for part in parts[1:]:
                m=re.fullmatch(r'weekly\((\w+)\)',part)
                if m:assert m[1].lower() in days;dow=str(days[m[1].lower()])
                else:assert part=='daily' or re.fullmatch(r'mode=[a-z]+',part),'Unknown ImageMaid schedule clause'
            add('ImageMaid scheduled job',clock(parts[0])+' * * '+dow)
    else:
        import yaml
        config=yaml.safe_load(Path('/config/kometa.yml').read_text());settings=config.get('settings',{})
        assert isinstance(settings.get('schedule'),bool),'MetaFusion schedule flag unavailable'
        if settings['schedule']:
            values=settings.get('run_times');assert isinstance(values,list) and values
            for v in values:add('MetaFusion scheduled run',clock(v)+' * * *')
    print(json.dumps(dict(schema=1,name=name,verified=True,events=events)))
except Exception as e:
    print(json.dumps(dict(schema=1,name=name,verified=False,events=[],detail='Native schedule syntax/interface unavailable; update deferred')))
PYSCHEDULE
        ;;
      recyclarr)
        info=$(docker_cmd inspect "$name") || return 1
        zone=$(jq -r '.[0].Config.Env|map(select(startswith("TZ="))|sub("^TZ=";""))|.[0] // "UTC"|if .=="" then "UTC" else . end' <<<"$info")
        docker_cmd exec "$name" cat /tmp/crontab | awk '!/^#/ && /\/cron\.sh/ {print $1,$2,$3,$4,$5}' |
        jq -Rsc --arg zone "$zone" '{schema:1,name:"recyclarr",verified:(length>0),events:(split("\n")|map(select(length>0)|{label:"Recyclarr scheduled sync",cron:.,timezone:$zone,durationSeconds:0}))}';;
      sabnzbd)
        docker_cmd exec -i "$name" /lsiopy/bin/python3 - <<'PYSAB'
import configobj,json,re,os
try:
    c=configobj.ConfigObj('/config/sabnzbd.ini',interpolation=False)['misc'];events=[]
    lines=c.get('schedlines');assert isinstance(lines,list),'SAB schedule unavailable'
    for line in lines:
        p=line.split();assert len(p)>=5 and p[0] in ('0','1')
        if p[0]=='0' or p[4] not in ('resume_post','pause_post','create_backup'):continue
        assert p[1].isdigit() and int(p[1])<60 and p[2].isdigit() and int(p[2])<24 and re.fullmatch(r'[1-7]+',p[3])
        cron=p[1]+' '+p[2]+' * * '+','.join(str(int(d)%7) for d in p[3])
        events.append(dict(label='SAB '+p[4],cron=cron,timezone=os.environ.get('TZ') or 'UTC',durationSeconds=0))
    print(json.dumps(dict(schema=1,name='sabnzbd',verified=True,events=events)))
except Exception:
    print(json.dumps(dict(schema=1,name='sabnzbd',verified=False,events=[],detail='Native SAB schedule unavailable; update deferred')))
PYSAB
        ;;
      plex|plex-media|plex-media-server)
        info=$(docker_cmd inspect "$name") || return 1
        zone=$(jq -r '.[0].Config.Env|map(select(startswith("TZ="))|sub("^TZ=";""))|.[0] // "UTC"|if .=="" then "UTC" else . end' <<<"$info")
        docker_cmd exec "$name" cat '/config/Library/Application Support/Plex Media Server/Preferences.xml' |
        php -r '
          $x=@simplexml_load_string(stream_get_contents(STDIN),"SimpleXMLElement",LIBXML_NONET);if(!$x)exit(1);
          $a=isset($x["ButlerStartHour"])?(string)$x["ButlerStartHour"]:"1";$b=isset($x["ButlerEndHour"])?(string)$x["ButlerEndHour"]:"7";
          if(!ctype_digit($a)||!ctype_digit($b)||(int)$a>23||(int)$b>23)exit(1);
          $duration=(((int)$b-(int)$a+24)%24)*3600;
          echo json_encode(["schema"=>1,"verified"=>true,"events"=>[["label"=>"Plex native maintenance","cron"=>"0 ".$a." * * *","timezone"=>$argv[1],"durationSeconds"=>$duration?:86400]]]);
        ' "$zone"; ;;
      *) jq -n --arg name "$name" '{schema:1,name:$name,verified:true,events:[]}' ;;
    esac
}

vpn_readiness_json() (
    local reason=''
    log(){ :; }
    vpn_finding(){ reason+="$3 "; }
    check_vpn_egress "$1" || reason+='VPN verification could not complete. '
    jq -n --arg reason "$reason" '{ready:($reason==""),classification:(if $reason=="" then "ready" else "unverified" end),source:"native-vpn",detail:(if $reason=="" then "Approved VPN exit node, binding, route and interface-bound egress verified" else $reason end)}'
)

readiness_json() {
    local name="$1" profile purpose="${2:-health}" info url='' spec health ready=false source=unverified detail='Application readiness unverified' result=unconfigured evidence=''
    valid_service_name "$name" || return 2
    profile=$(sd_profile "$name") || profile=$name
    local plex_journal="${PLEX_OPERATION_JOURNAL:-/mnt/vault/cloud/logs/script/media_plex_dbrepair/state/active-operation.json}"
    if [[ "$purpose" == update && "$profile" == plex && -e "$plex_journal" ]];then
      if ! jq -e --arg name "$name" '.schema==1 and .container!=$name' "$plex_journal" >/dev/null 2>&1;then jq -n --arg name "$name" '{schema:1,name:$name,ready:false,source:"pending-dbrepair",detail:"Unresolved native DBRepair operation; no update/restart until its final state is reconciled"}';return 0;fi
    fi
    TMP_DIR=$(mktemp -d /tmp/watchdog-readiness.XXXXXX) || return 1
    trap cleanup EXIT
    info=$(docker_cmd inspect "$name" 2>/dev/null) && inspect_valid "$info" || { jq -n --arg name "$name" '{schema:1,name:$name,ready:false,source:"inspection",detail:"Container inspection unavailable"}';return 0; }
    health=$(jq -r '.[0].State.Health.Status // "none"' <<<"$info")
    if jq -e '.[0].State.Running==true and .[0].State.OOMKilled==false and .[0].State.Paused==false' <<<"$info" >/dev/null;then
      if [[ "$health" == healthy ]];then ready=true;source=docker-health;detail='Docker application health is healthy';result=ready
      elif [[ "$health" == none ]];then
        for spec in "${SERVICE_SPECS[@]}";do [[ "${spec%%|*}" != "$name" ]] || { IFS='|' read -r _ url _ <<<"$spec";break; };done
        endpoint_healthy "$url" "$name" || true
        result="$PROBE_RESULT";detail="$PROBE_MESSAGE";source=application-probe
        [[ "$result" != ready ]] || ready=true
        if [[ "$ready" == false ]];then
          case "$profile" in
            kometa|imagemaid|recyclarr) evidence=$(scheduler_readiness "$name" "$( [[ "$purpose" == startup ]] && printf health || printf '%s' "$purpose" )" 2>/dev/null) || evidence='{"ready":false,"classification":"unverified","source":"native-scheduler","detail":"Scheduler process/native completion evidence could not be verified; update deferred"}';;
            sabnzbd) evidence=$(sab_readiness "$purpose" "$name" 2>/dev/null) || evidence='{"ready":false,"classification":"unverified","source":"native-sab-api","detail":"Authenticated SAB queue/history could not be verified; update deferred"}';;

          esac
        fi
      else detail="Docker health: $health";result="$health";fi
      # Native fallback evidence must enter the update-specific activity gates,
      # just like Docker health and a direct HTTP readiness response.
      if [[ -n "$evidence" ]] && jq -e '(.ready|type)=="boolean"' <<<"$evidence" >/dev/null 2>&1;then ready=$(jq -r .ready <<<"$evidence");fi
      if [[ "$purpose" == update && "$ready" == true ]];then
        case "$profile" in
          kometa|imagemaid|recyclarr) [[ -n "$evidence" ]] || evidence=$(scheduler_readiness "$name" "$purpose" 2>/dev/null) || evidence='{"ready":false,"classification":"unverified","source":"native-scheduler","detail":"Scheduler readiness could not be verified"}';;
          sabnzbd) [[ -n "$evidence" ]] || evidence=$(sab_readiness "$purpose" "$name" 2>/dev/null) || evidence='{"ready":false,"classification":"unverified","source":"native-sab-api","detail":"SAB activity state could not be verified"}';;
          sonarr|radarr) evidence=$(arr_update_readiness "$name" 2>/dev/null) || evidence='{"ready":false,"classification":"unverified","source":"native-arr-activity","detail":"Native Arr command/import activity unavailable; update deferred"}';;
          plex|plex-media|plex-media-server) evidence=$(plex_update_readiness "$name" 2>/dev/null) || evidence='{"ready":false,"classification":"unverified","source":"plex-sessions","detail":"Plex sessions could not be verified; update deferred"}';;
          metafusion)
            if ! docker_cmd exec "$name" cat /tmp/metafusion-status.json | jq -e '.state=="idle"' >/dev/null 2>&1;then evidence='{"ready":false,"classification":"busy","source":"native-metafusion","detail":"MetaFusion is active or idle state unavailable; update deferred"}';fi;;
          pihole)
            local transport answer
            for transport in udp tcp;do
              local -a dns_args=();[[ "$transport" != tcp ]] || dns_args=(+tcp)
              answer=$(timeout --kill-after=2 5 dig @"${UPDATE_FALLBACK_DNS:-192.168.50.100}" example.com A "${dns_args[@]}" +time=2 +tries=1 +noall +answer) || answer=''
              if ! grep -Eq '[[:space:]]IN[[:space:]]+A[[:space:]]+[0-9]' <<<"$answer";then evidence='{"ready":false,"classification":"unverified","source":"fallback-dns","detail":"Raspberry Pi fallback DNS did not answer both UDP and TCP; primary update deferred"}';fi
            done
            [[ -n "$evidence" ]] || evidence='{"ready":true,"classification":"ready","source":"dns-fallback","detail":"Pi-hole health and independent Raspberry Pi fallback DNS verified over UDP and TCP"}';;
        esac
      fi
      if [[ "$profile" == qbittorrent && "$ready" == true && "$purpose" != startup ]];then evidence=$(vpn_readiness_json "$name") || evidence='';fi
      if [[ -n "$evidence" ]] && jq -e '(.ready|type)=="boolean" and (.detail|type)=="string"' <<<"$evidence" >/dev/null 2>&1;then
        ready=$(jq -r .ready <<<"$evidence");source=$(jq -r .source <<<"$evidence");detail=$(jq -r .detail <<<"$evidence");result=$(jq -r .classification <<<"$evidence")
      fi
    else detail='Container stopped, paused or OOM-killed';result=unavailable;fi
    jq -n --arg name "$name" --arg source "$source" --arg detail "$detail" --arg result "$result" --argjson ready "$ready" '{schema:1,name:$name,ready:$ready,source:$source,classification:$result,detail:$detail}'
}
# Startup consumers get read-only policy and health, never update-idle gates.
startup_policy_json() {
    local spec name url expected restart
    for spec in "${SERVICE_SPECS[@]}";do
        IFS='|' read -r name url expected restart <<<"$spec"
        jq -nc --arg name "$name" --arg expected "$expected" '{name:$name,expected:$expected}'
    done | jq -sc --arg disabled "${DISABLED_SERVICES[*]}" --arg external "${EXTERNAL_SERVICES[*]}" --arg aliases "${CONTAINER_ALIASES[*]}" \
      '{schema:1,profiles:.,disabled:($disabled|split(" ")|map(select(length>0))),external:($external|split(" ")|map(select(length>0))),aliases:($aliases|split(" ")|map(select(length>0)|split("|")))}'
}
startup_readiness_json() (
    local name="$1" lease pid boot expires process_start actual now info
    valid_service_name "$name" || return 2
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id)
    # Validate leases without touching watchdog incident/recovery state.
    for lease in "$DOCKER_MAINTENANCE_DIR/$name."*.json;do
      [[ -f "$lease" && ! -L "$lease" ]] || continue
      read -r expires pid process_start < <(jq -r --arg boot "$boot" --argjson now "$now" 'select(.boot==$boot and (.expires|type)=="number" and .expires>$now and (.pid|type)=="number")|[.expires,.pid,(.processStart//"-")]|@tsv' "$lease" 2>/dev/null) || continue
      [[ "$pid" =~ ^[0-9]+$ ]] || continue
      if ((pid>0));then
        kill -0 "$pid" 2>/dev/null || continue
        actual=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}')
        [[ "$actual" == "$process_start" ]] || continue
      fi
      jq -nc --arg name "$name" '{schema:1,name:$name,ready:false,classification:"maintenance",source:"verified-maintenance",detail:"Verified current-boot maintenance active; readiness deferred"}';return
    done
    local journal="${UPDATE_COORDINATOR_STATE_FILE:-/mnt/vault/cloud/logs/script/system_update_coordinator/state/state.json}"
    if [[ -f "$journal" && ! -L "$journal" ]] && jq -e --arg name "$name" 'any(.jobs[]?;.kind=="docker" and .name==$name and (.status|IN("INTENT","VERIFYING")))' "$journal" >/dev/null 2>&1;then
      jq -nc --arg name "$name" '{schema:1,name:$name,ready:false,classification:"maintenance",source:"update-verification",detail:"Update verification pending; startup readiness deferred, no successful update assumed"}';return
    fi
    if [[ "$name" == metafusion ]];then
      info=$(docker_cmd inspect "$name" 2>/dev/null) || return 1
      if jq -e '.[0].State.Running==true and .[0].State.OOMKilled==false and .[0].State.Paused==false and ((.[0].State.Health.Status//"none")|IN("none","healthy"))' <<<"$info" >/dev/null &&
         docker_cmd top "$name" -eo args | grep -q '[d]ocker_entrypoint.py' &&
         docker_cmd exec "$name" cat /tmp/metafusion-status.json | jq -e '.state|IN("idle","running")' >/dev/null 2>&1;then
        jq -nc --arg name "$name" '{schema:1,name:$name,ready:true,classification:"ready",source:"native-status",detail:"Resident MetaFusion container and native status available; historical job outcomes excluded"}';return
      fi
    fi
    # DNS/VPN egress is owned separately. Startup verifies qBittorrent itself.
    readiness_json "$name" startup
)

valid_service_name(){ [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; }

resolve_inventory() {
    local names name spec profile url expected allowed alias primary actual info owned
    local -A present=() classified=() absence_handled=()
    names="$(docker_cmd container ls -a --format '{{.Names}}')" || return 1
    while IFS= read -r name; do
        [[ -z "$name" ]] && continue
        [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 1
        present["$name"]=1
    done <<<"$names"
    EFFECTIVE_SPECS=()
    for spec in "${SERVICE_SPECS[@]}"; do
        IFS='|' read -r profile url expected allowed <<<"$spec"
        actual="$profile"
        if [[ -z "${present[$profile]+yes}" ]]; then
            for alias in "${CONTAINER_ALIASES[@]}"; do
                IFS='|' read -r primary name <<<"$alias"
                [[ "$primary" != "$profile" || -z "${present[$name]+yes}" ]] || { actual="$name"; break; }
            done
        fi
        if [[ -z "${present[$actual]+yes}" ]];then
            # Never-installed defaults are optional profiles. Previously observed
            # apps retire after confirmation; no permanent missing-app alarm.
            if jq -e --arg name "$actual" '.services[$name]!=null or .jobs[$name]!=null or .inventory[$name]!=null or any(.observations|keys[];startswith($name+":"))' "$STATE_WORK" >/dev/null;then retire_inventory_service "$actual" || return 1;fi
            absence_handled["$actual"]=1
            continue
        fi
        mutate --arg name "$actual" --argjson now "$NOW" '.inventory //= {} | .inventory[$name]={missing:0,checkedAt:$now}' || return 1
        classified["$actual"]=1
        PROFILE_BY_NAME["$actual"]="$profile"
        EFFECTIVE_SPECS+=("$actual|$url|$expected|$allowed")
    done
    for name in "${EXTERNAL_SERVICES[@]}" "${DISABLED_SERVICES[@]}"; do classified["$name"]=1; done
    while read -r name;do
      [[ -z "${present[$name]+yes}" && -z "${absence_handled[$name]+yes}" ]] || continue
      retire_inventory_service "$name" || return 1
    done < <(jq -r '(.inventory // {})|keys[]' "$STATE_WORK")
    [[ "$DISCOVER_UNCLASSIFIED" == true ]] || return 0
    for name in "${!present[@]}"; do
        [[ -z "${classified[$name]+yes}" ]] || continue
        # An explicit ownership label can delegate a new container without
        # granting this script any restart permission.
        info="$(docker_cmd inspect "$name")" || return 1
        owned="$(jq -r '.[0].Config.Labels["com.ray-cys.watchdog.owner"] // ""' <<<"$info")" || return 1
        [[ "$owned" != external && "$owned" != disabled ]] || continue
        mutate --arg name "$name" --argjson now "$NOW" '.inventory //= {} | .inventory[$name]={missing:0,checkedAt:$now}' || return 1
        observe "$name:unclassified" WARNING "Discovered container has no application-specific policy; availability remains visible; no restart permission granted" || return 1
    done
}

probe_rule() {
    local rule profile="${PROFILE_BY_NAME[$1]:-$1}"
    for rule in "${PROBE_RULES[@]}"; do [[ "${rule%%|*}" != "$profile" ]] || { printf '%s\n' "$rule"; return 0; }; done
    return 1
}

probe_routes() {
    local name="$1" info="$2" port="$3" path="$4" host mapped mode profile env_port peer bound_host ip
    profile="${PROFILE_BY_NAME[$name]:-$name}"
    # qBittorrent images commonly change the internal port via WEBUI_PORT.
    # A VPN companion may own the actual published mapping/network namespace.
    if [[ "$profile" == qbittorrent ]]; then
        env_port="$(jq -r '[.[0].Config.Env[]? | select(startswith("WEBUI_PORT=")) | split("=")[1]] | last // ""' <<<"$info")"
        if [[ -n "$env_port" ]]; then
            [[ "$env_port" =~ ^[1-9][0-9]{0,4}$ ]] && (( env_port <= 65535 )) || return 1
            port="$env_port"
        fi
    fi
    mode="$(jq -r '.[0].HostConfig.NetworkMode // ""' <<<"$info")"
    if [[ "$mode" == container:* ]]; then
        peer="${mode#container:}"
        info="$(docker_cmd inspect "$peer" 2>/dev/null)" && inspect_valid "$info" || return 1
    fi
    mapped="$(jq -r --arg port "$port/tcp" '. [0].NetworkSettings.Ports[$port][0] // {} | [(.HostIp // ""),(.HostPort // "")] | join("|")' <<<"$info")" || return 1
    host="${mapped%%|*}"; mapped="${mapped#*|}"
    if [[ -n "$mapped" ]]; then
        bound_host="$host"
        [[ "$host" != 0.0.0.0 && "$host" != :: && -n "$host" ]] || host="$DOCKER_HOST_IP"
        [[ "$host" != *:* ]] || host="[$host]"
        printf 'http://%s:%s%s\n' "$host" "$mapped" "$path"
        if [[ "$profile" == qbittorrent ]]; then
            # Alternate routes are derived from this container/namespace only.
            # No port scan, Docker restart, firewall edit or VPN reconfiguration.
            if [[ "$bound_host" == 0.0.0.0 ]]; then printf 'http://127.0.0.1:%s%s\n' "$mapped" "$path"
            elif [[ "$bound_host" == :: ]]; then printf 'http://[::1]:%s%s\n' "$mapped" "$path"; fi
            while IFS= read -r ip; do
                [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
                printf 'http://%s:%s%s\n' "$ip" "$port" "$path"
            done < <(jq -r '[.[0].NetworkSettings.Networks[]?.IPAddress | select(length > 0)] | unique[]' <<<"$info")
        fi
        return 0
    fi
    mode="$(jq -r '.[0].HostConfig.NetworkMode // ""' <<<"$info")"
    if [[ "$mode" == host ]]; then host="$DOCKER_HOST_IP"
    elif [[ "$mode" != bridge && "$mode" != default && "$mode" != container:* ]]; then
        host="$(jq -r '[.[0].NetworkSettings.Networks[]?.IPAddress | select(length > 0)] | if length == 1 then .[0] else "" end' <<<"$info")"
    else host=""; fi
    [[ -n "$host" ]] || return 1
    printf 'http://%s:%s%s\n' "$host" "$port" "$path"
}

probe_url() {
    probe_routes "$@" | sed -n '1p'
}

safe_probe_target() {
    printf '%s\n' "$1" | sed -E 's#(https?://)[^/@]*@#\1[REDACTED]@#; s/[?#].*$//'
}

probe_address_args() {
    local name="$1" url="$2" profile authority host port rule owner rule_host rule_port address extra octet matched=0
    local -a octets=()
    PROBE_ADDRESS_ARGS=(); PROBE_ADDRESS_NOTE=""
    profile="${PROFILE_BY_NAME[$name]:-$name}"
    [[ "$url" =~ ^https?://([^/?#]+) ]] || return 0
    authority="${BASH_REMATCH[1]##*@}"
    host="${authority%%:*}"; host="${host,,}"
    if [[ "$authority" == *:* ]]; then port="${authority##*:}"
    elif [[ "$url" == https://* ]]; then port=443
    else port=80; fi
    for rule in "${PROBE_ADDRESS_OVERRIDES[@]}"; do
        IFS='|' read -r owner rule_host rule_port address extra <<<"$rule"
        [[ "$owner" == "$profile" ]] || continue
        [[ -z "$extra" && "$rule_host" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ &&
            "$rule_port" =~ ^[1-9][0-9]{0,4}$ && "$address" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
        (( rule_port <= 65535 )) || return 1
        IFS='.' read -r -a octets <<<"$address"
        for octet in "${octets[@]}"; do
            # Reject ambiguous leading-zero forms as well as invalid octets.
            [[ "$octet" == 0 || "$octet" != 0* ]] && (( 10#$octet <= 255 )) || return 1
        done
        [[ "$host" == "${rule_host,,}" && "$port" == "$rule_port" ]] || continue
        matched=$((matched + 1)); (( matched == 1 )) || return 1
        PROBE_ADDRESS_ARGS=(--resolve "$host:$port:$address")
        PROBE_ADDRESS_NOTE="; address override=$address"
    done
}

readiness_probe() {
    local name="$1" url="$2" rule profile port path kind pattern info body code rc response redirect origin target_origin redirects=0 limit target route_index=0
    local -a args=() routes=()
    PROBE_RESULT=unconfigured; PROBE_MESSAGE='No readiness probe configured'
    rule="$(probe_rule "$name")" || rule=""
    if [[ -z "$rule" && -z "$url" ]]; then return 0; fi
    IFS='|' read -r profile port path kind pattern <<<"$rule"
    kind="${kind:-reachable}"
    if [[ -z "$url" ]]; then
        info="$(docker_cmd inspect "$name" 2>/dev/null)" && inspect_valid "$info" || { PROBE_RESULT=inspection; PROBE_MESSAGE='Probe inspection failed'; return 1; }
        mapfile -t routes < <(probe_routes "$name" "$info" "$port" "$path")
        (( ${#routes[@]} > 0 )) || { PROBE_MESSAGE='Unable to resolve published/custom-IP endpoint; configure an explicit URL'; return 0; }
        url="${routes[0]}"
    else
        routes=("$url")
    fi
    body="$TMP_DIR/$name.probe"
    limit="$PROBE_MAX_BYTES"
    [[ "$kind" != recognize ]] || limit="$PROBE_UI_MAX_BYTES"
    [[ ! -f "$PROBE_AUTH_DIR/$name.headers" ]] || args+=(--header "@$PROBE_AUTH_DIR/$name.headers")
    [[ ! -f "$PROBE_AUTH_DIR/$name.cookies" ]] || args+=(--cookie "$PROBE_AUTH_DIR/$name.cookies")
    [[ "$url" =~ ^(https?://[^/?#]+) ]] || { PROBE_MESSAGE='Probe URL has no supported origin'; return 0; }
    origin="${BASH_REMATCH[1]}"
    while :; do
        target="$(safe_probe_target "$url")"
        if ! probe_address_args "$name" "$url"; then
            PROBE_RESULT=unconfigured; PROBE_MESSAGE='Invalid or duplicate probe address override; review PROBE_ADDRESS_OVERRIDES'; return 0
        fi
        target+="$PROBE_ADDRESS_NOTE"
        response="$(curl --silent --noproxy '*' --proto '=http,https' --output "$body" \
            --connect-timeout "$HTTP_CONNECT_TIMEOUT" --max-time "$HTTP_MAX_TIME" \
            --max-filesize "$limit" --write-out '%{http_code}\n%{redirect_url}' "${args[@]}" "${PROBE_ADDRESS_ARGS[@]}" "$url")"; rc=$?
        code="${response%%$'\n'*}"; redirect=""
        [[ "$response" != *$'\n'* ]] || redirect="${response#*$'\n'}"
        if (( rc == 3 || rc == 60 || rc == 63 || rc == 77 )); then PROBE_RESULT=unconfigured; PROBE_MESSAGE="Probe URL/TLS/response-size configuration requires review (curl=$rc; limit=${limit}B; target=$target)"; return 0; fi
        if (( rc != 0 )); then
            if (( (rc == 7 || rc == 28 || rc == 52 || rc == 56) && route_index + 1 < ${#routes[@]} && route_index + 1 < PROBE_MAX_ROUTES )); then
                route_index=$((route_index + 1)); url="${routes[$route_index]}"
                [[ "$url" =~ ^(https?://[^/?#]+) ]] || return 1
                origin="${BASH_REMATCH[1]}"; redirects=0
                continue
            fi
            PROBE_RESULT=transport; PROBE_MESSAGE="HTTP transport failed (curl=$rc; last target=$target; attempted routes=$((route_index + 1)))"; return 1
        fi
        if [[ "$code" =~ ^3[0-9][0-9]$ && "$kind" == recognize && -n "$redirect" ]]; then
            [[ "$redirect" =~ ^(https?://[^/?#]+) ]] || { PROBE_RESULT=unconfigured; PROBE_MESSAGE='Redirect target invalid'; return 0; }
            target_origin="${BASH_REMATCH[1]}"
            if [[ "$target_origin" != "$origin" ]] || (( redirects >= PROBE_MAX_REDIRECTS )); then
                PROBE_RESULT=unconfigured; PROBE_MESSAGE='Cross-origin redirect or redirect limit reached; configure the final application URL'; return 0
            fi
            redirects=$((redirects + 1)); url="$redirect"
            continue
        fi
        break
    done
    if [[ "$code" == 401 || "$code" == 403 ]]; then PROBE_RESULT=authentication; PROBE_MESSAGE='Endpoint reachable; authentication required/rejected; readiness unverified'; return 0; fi
    if [[ "$code" =~ ^3[0-9][0-9]$ ]]; then PROBE_RESULT=authentication; PROBE_MESSAGE='HTTP redirect; readiness unverified (check login or base URL)'; return 0; fi
    if [[ "$code" == 400 || "$code" == 404 || "$code" == 429 ]]; then PROBE_RESULT=unconfigured; PROBE_MESSAGE="Probe endpoint/parameters/rate limit requires review (HTTP $code)"; return 0; fi
    if [[ "$code" == 503 ]]; then PROBE_RESULT=starting; PROBE_MESSAGE='Application reports unavailable/starting (HTTP 503)'; return 1; fi
    if [[ ! "$code" =~ ^2[0-9][0-9]$ ]]; then PROBE_RESULT=response; PROBE_MESSAGE="Unexpected HTTP status $code"; return 1; fi
    PROBE_RESULT=unexpected; PROBE_MESSAGE='Endpoint responded with unrecognized application content'
    case "$kind" in
        plex) grep -Eq '<MediaContainer[^>]*machineIdentifier=' "$body" || return 1 ;;
        ping) jq -e '.status == "OK"' "$body" >/dev/null 2>&1 || return 1 ;;
        version) grep -Eq '^v?[0-9]+\.[0-9]+' "$body" || return 1 ;;
        version-json) jq -e '.version | type == "string" and length > 0' "$body" >/dev/null 2>&1 || return 1 ;;
        recognize)
            grep -Eq -- "$pattern" "$body" || return 1
            PROBE_RESULT=reachable; PROBE_MESSAGE="Application UI recognized (${redirects} same-origin redirects); backend readiness requires Docker health or a stronger configured probe"; return 0 ;;
        reachable) PROBE_RESULT=reachable; PROBE_MESSAGE='HTTP reachable; application readiness not verified'; return 0 ;;
        *) PROBE_RESULT=unconfigured; PROBE_MESSAGE='Unknown probe validation mode'; return 0 ;;
    esac
    PROBE_RESULT=ready; PROBE_MESSAGE="Application readiness response validated (target=$target; route=$((route_index + 1)))"
}

# Bounded native API checks use only configuration already inside the container.
# Never print keys, response bodies or exception URLs; UI recognition is not proof.
application_backend_probe() {
    local name="$1" profile="${PROFILE_BY_NAME[$1]:-$1}"
    case "$profile" in
      bazarr|tautulli|sabnzbd)
        docker_cmd exec -i "$name" sh -c 'for py in /lsiopy/bin/python3 /usr/local/bin/python3 python3;do if command -v "$py" >/dev/null 2>&1;then exec "$py" - "$1";fi;done;exit 1' _ "$profile" <<'NATIVE_BACKEND'
import configparser,json,sys,urllib.error,urllib.parse,urllib.request
from pathlib import Path
profile=sys.argv[1]
def result(ready,classification,detail):
    print(json.dumps(dict(schema=1,ready=ready,classification=classification,source='native-'+profile+'-api',detail=detail)))
try:
    headers={};base='';port=0
    if profile=='bazarr':
        sys.path[:0]=['/app/bazarr/bin/libs','/app/bazarr/libs']
        import yaml
        c=yaml.safe_load(Path('/config/config/config.yaml').read_text());g=c.get('general',{})
        key=c.get('auth',{}).get('apikey','');assert isinstance(key,str) and key
        port=int(g.get('port',6767));base=(g.get('base_url') or '').rstrip('/')
        path='/api/system/status';headers={'X-API-KEY':key}
    elif profile=='tautulli':
        c=configparser.ConfigParser(interpolation=None,strict=False);assert c.read('/config/config.ini')
        g={k:v.strip().strip(chr(34)).strip(chr(39)) for k,v in c['General'].items()};key=g.get('api_key','');assert key and g.get('api_enabled','1').lower() not in ('0','false')
        port=int(g.get('http_port',8181));base=g.get('http_root','').rstrip('/')
        assert g.get('enable_https','0').lower() not in ('1','true'),'Internal TLS requires explicit validated route'
        path='/api/v2?'+urllib.parse.urlencode({'apikey':key,'cmd':'get_tautulli_info'})
    else:
        import configobj
        g=configobj.ConfigObj('/config/sabnzbd.ini',interpolation=False)['misc'];key=g['api_key'];assert key
        port=int(g.get('port',8080));base=str(g.get('url_base','')).rstrip('/')
        path='/api?'+urllib.parse.urlencode({'apikey':key,'mode':'queue','output':'json','limit':1})
    assert 0<port<65536 and (not base or base.startswith('/'))
    request=urllib.request.Request('http://127.0.0.1:'+str(port)+base+path,headers=headers)
except Exception:
    result(False,'unconfigured','Native backend configuration/runtime unavailable or API disabled; automatic recovery prohibited');sys.exit(0)
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs):
        return None
try:
    with urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect()).open(request,timeout=5) as response:
        raw=response.read(131073);assert len(raw)<=131072;data=json.loads(raw)
    if profile=='bazarr':
        data=data.get('data',data);assert isinstance(data,dict) and isinstance(data.get('bazarr_version'),str)
    elif profile=='tautulli':
        data=data['response'];assert data.get('result')=='success' and isinstance(data.get('data'),dict) and data['data'].get('tautulli_version')
    else:
        data=data['queue'];assert isinstance(data,dict) and isinstance(data.get('status'),str) and isinstance(data.get('slots'),list)
    result(True,'ready','Authenticated native '+profile+' backend response validated')
except urllib.error.HTTPError as error:
    category='authentication' if error.code in (401,403) else ('backend_failure' if 500<=error.code<=599 else 'unconfigured')
    result(False,category,'Native backend returned HTTP '+str(error.code)+'; no credentials or response body recorded')
except Exception:
    result(False,'unconfigured','Native backend response unavailable/unrecognized; configuration/transport evidence requires review; automatic recovery prohibited')
NATIVE_BACKEND
        ;;
      *) return 2;;
    esac
}

endpoint_healthy() {
    local name="${2:-service}" evidence rc=0
    readiness_probe "$name" "$1" || rc=$?
    ((rc==0)) || return "$rc"
    [[ "$PROBE_RESULT" == reachable ]] || return 0
    case "${PROFILE_BY_NAME[$name]:-$name}" in bazarr|tautulli|sabnzbd) ;; *) return 0;;esac
    if ! evidence=$(application_backend_probe "$name" 2>/dev/null) || ! jq -e '.schema==1 and (.ready|type)=="boolean" and (.classification|type)=="string"' <<<"$evidence" >/dev/null 2>&1;then
        PROBE_RESULT=unconfigured;PROBE_MESSAGE='UI reachable; native backend evidence unavailable; automatic recovery prohibited';return 0
    fi
    PROBE_MESSAGE=$(jq -r .detail <<<"$evidence")
    case "$(jq -r .classification <<<"$evidence")" in
      ready) PROBE_RESULT=ready;;
      backend_failure) PROBE_RESULT=unexpected;return 1;;
      authentication) PROBE_RESULT=authentication;;
      *) PROBE_RESULT=unconfigured;;
    esac
}

diagnose_service() {
    local name="$1" url="${2:-}" info rule profile port path kind pattern resolved spec configured_profile configured_url _configured_rest
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 2
    TMP_DIR="$(mktemp -d /tmp/docker-watchdog-diagnose.XXXXXX)" || return 1
    trap cleanup EXIT
    info="$(docker_cmd inspect "$name" 2>/dev/null)" && inspect_valid "$info" || { printf 'Inspection failed: %s\n' "$name" >&2; return 1; }
    printf 'Watchdog: %s\nContainer: %s\n' "$SCRIPT_VERSION" "$name"
    jq -r '.[0] | "State: \(.State.Status); health: \(.State.Health.Status // "none")\nNetwork mode: \(.HostConfig.NetworkMode // "unknown")\nPublished ports: \(.NetworkSettings.Ports // {})"' <<<"$info"
    rule="$(probe_rule "$name" || true)"
    IFS='|' read -r profile port path kind pattern <<<"$rule"
    if [[ -z "$url" ]]; then
        for spec in "${SERVICE_SPECS[@]}"; do
            IFS='|' read -r configured_profile configured_url _configured_rest <<<"$spec"
            [[ "$configured_profile" == "${PROFILE_BY_NAME[$name]:-$name}" ]] || continue
            url="$configured_url"; break
        done
    fi
    resolved="$url"
    if [[ -z "$resolved" && -n "$rule" ]]; then resolved="$(probe_url "$name" "$info" "$port" "$path" || true)"; fi
    printf 'Resolved probe: %s\n' "$(safe_probe_target "${resolved:-not configured}")"
    endpoint_healthy "$url" "$name" || true
    printf 'Probe classification: %s\nEvidence: %s\n' "$PROBE_RESULT" "$PROBE_MESSAGE"
    printf 'No monitoring state, notifications, or container actions were performed.\n'
}

inspect_valid() {
    jq -e 'type == "array" and length == 1 and (.[0].State.Status | type == "string") and
        (.[0].State.OOMKilled | type == "boolean") and
        ((.[0].State.Health.Status // "none") | type == "string") and
        (.[0].RestartCount | type == "number" and . >= 0 and . == floor) and
        (.[0].Id | type == "string")' <<<"$1" >/dev/null 2>&1
}

verify_service() {
    local info health
    VERIFY_MESSAGE=""
    info="$(docker_cmd inspect "$1" 2>/dev/null)" && inspect_valid "$info" || return 1
    jq -e '.[0].State | .Status == "running" and ((.Health.Status // "none") == "none" or .Health.Status == "healthy")' <<<"$info" >/dev/null || return 1
    endpoint_healthy "$2" "$1" || return 1
    health="$(jq -r '.[0].State.Health.Status // "none"' <<<"$info")"
    if [[ "$PROBE_RESULT" == ready ]]; then VERIFY_MESSAGE='Docker running and application readiness validated'
    elif [[ ( "$PROBE_RESULT" == reachable || "$PROBE_RESULT" == unconfigured ) && "$health" == healthy ]]; then
        VERIFY_MESSAGE='Docker running and Docker health=healthy'
    elif [[ "$PROBE_RESULT" == unconfigured && "$health" == none && -z "$2" && -z "$(probe_rule "$1" || true)" ]]; then
        VERIFY_MESSAGE='Docker running; no Docker healthcheck or application readiness probe is configured; scheduled-job outcome remains independently monitored'
    else return 1; fi
}

# Docker autostart is not crash recovery. Use native event evidence rather than
# assuming that any stopped container should be started. Explicit stop/kill
# events are retained as stop intent; missing/expired evidence prohibits action.
unexpected_exit_proven() {
    local name="$1" info="$2" finished epoch id known last events="$TMP_DIR/exit-events.jsonl"
    [[ "$RECOVER_UNEXPECTED_EXITS" == true ]] || return 1
    [[ $(jq -r '.[0].State.Status' <<<"$info") == exited ]] || return 1
    id=$(jq -r '.[0].Id' <<<"$info")
    known=$(jq -r --arg n "$name" '.services[$n].id // ""' "$STATE_WORK")
    last=$(jq -r --arg n "$name" '.services[$n].lastRunningAt // 0' "$STATE_WORK")
    [[ "$last" =~ ^[0-9]+$ && "$id" == "$known" ]] && (( last>0 )) || return 1
    finished=$(jq -r '.[0].State.FinishedAt // ""' <<<"$info")
    epoch=$(epoch_value "$finished")
    (( epoch>0 && epoch<=NOW && NOW-epoch<=STOP_EVENT_MAX_AGE_SECONDS && last<=epoch )) || return 1
    # Native Docker history is volatile. If it cannot prove the event, preserve
    # the stopped state. Read only the small time window around this exact exit.
    if ! docker_cmd events --since "$((epoch-5))" --until "$((epoch+5<NOW ? epoch+5 : NOW))" \
        --filter "container=$id" --filter type=container --format '{{json .}}' | head -c 65537 >"$events"; then return 1; fi
    (( $(stat -c %s "$events")<=65536 )) || return 1
    jq -es --arg id "$id" --argjson t "$epoch" '
      all(.[]; type=="object") and
      ([.[] | select((.Actor.ID // .id // "")==$id and (.time // 0)>=$t-5 and (.time // 0)<=$t+5)] as $events |
       any($events[]; (.Action // .status)=="die") and
       (any($events[]; (.Action // .status)=="stop" or (.Action // .status)=="kill")|not))' "$events" >/dev/null
}

attempt_recovery() {
    local name="$1" url="$2" status="$3" permitted="$4" count last window attempts fd elapsed=0 latest lease_rc
    [[ "$AUTO_RESTART" == true && "$RECOVERY_SAFE" == true && "$permitted" == 1 ]] || return 0
    local platform_version
    if [[ -r "${UNRAID_VERSION_FILE:-/etc/unraid-version}" ]]; then
        platform_version=$(sed -n 's/^version="\([^"]*\)"/\1/p' "${UNRAID_VERSION_FILE:-/etc/unraid-version}")
        [[ "$platform_version" == 7.* ]] || { log WARNING 'Unvalidated Unraid major; Docker recovery prohibited; availability monitoring continues'; return 0; }
    fi
    [[ -z "${RECOVERY_BLOCKED[$name]+yes}" ]] || return 0
    # Initial eligibility is rechecked from fresh inspection under the lease lock.
    [[ "$status" == running || "$RECOVER_UNEXPECTED_EXITS" == true ]] || return 0
    count="$(jq -r --arg name "$name" '.services[$name].failures // 0' "$STATE_WORK")"
    (( count >= CONSECUTIVE_FAILURES_BEFORE_RESTART )) || return 0
    read -r last window attempts < <(jq -r --arg name "$name" '(.recovery[$name] // {last:0,window:0,attempts:0}) | [.last,.window,.attempts] | @tsv' "$STATE_WORK")
    if (( NOW - window >= RESTART_BUDGET_WINDOW_SECONDS )); then window="$NOW"; attempts=0; fi
    if (( attempts >= MAX_RESTART_ATTEMPTS )); then
        observe "$name:recovery-budget" CRITICAL "Automatic recovery budget exhausted ($attempts attempts); operator action required" 1
        return
    fi
    (( NOW - last >= RESTART_COOLDOWN_SECONDS )) || return 0
    exec {fd}>"$DOCKER_MAINTENANCE_DIR/$name.lock" || return 1
    flock -n "$fd" || { exec {fd}>&-; return 0; }
    # Recheck under the same lock used by lease writers to close the
    # maintenance-vs-restart race. Never act on an old inspection alone.
    maintenance_active "$name"; lease_rc=$?
    if (( lease_rc == 0 )); then exec {fd}>&-; return 0; fi
    if (( lease_rc != 1 )); then exec {fd}>&-; return 1; fi
    [[ -z "${RECOVERY_BLOCKED[$name]+yes}" ]] || { exec {fd}>&-; return 0; }
    latest="$(docker_cmd inspect "$name" 2>/dev/null)" && inspect_valid "$latest" || { exec {fd}>&-; return 0; }
    if [[ "$(jq -r '.[0].Id' <<<"$latest")" != "$(jq -r --arg name "$name" '.services[$name].id // ""' "$STATE_WORK")" ]]; then exec {fd}>&-; return 0; fi
    # A service may have been stopped manually since the observation.
    local recovery_command=restart
    if [[ "$(jq -r '.[0].State.Status' <<<"$latest")" != running ]]; then
        if ! unexpected_exit_proven "$name" "$latest"; then
            log INFO "$name: stopped state preserved; no proof of an unexpected exit (manual stop/kill, missing event history or unknown container)"
            exec {fd}>&-; return 0
        fi
        recovery_command=start
    fi
    if [[ "$recovery_command" == restart && -n "$(probe_rule "$name" || true)" ]]; then
        readiness_probe "$name" "$url" || true
        if [[ "$PROBE_RESULT" == authentication || "$PROBE_RESULT" == unconfigured || "$PROBE_RESULT" == inspection ]]; then
            observe "$name:probe-configuration" WARNING "$PROBE_MESSAGE; recovery skipped" || { exec {fd}>&-; return 1; }
            exec {fd}>&-
            return 0
        fi
    fi
    if verify_service "$name" "$url"; then exec {fd}>&-; return 0; fi
    mutate --arg name "$name" --argjson now "$NOW" --argjson window "$window" --argjson attempts "$((attempts + 1))" \
        '.recovery[$name]={last:$now,window:$window,attempts:$attempts}' && save_state || { exec {fd}>&-; return 1; }
    # Reserve the attempt durably BEFORE executing Docker, even on timeout or
    # failure. An interrupted watchdog cannot create an unlimited restart loop.
    if docker_cmd "$recovery_command" "$name" >/dev/null 2>&1; then
        while (( elapsed <= RECOVERY_TIMEOUT_SECONDS )); do
            if verify_service "$name" "$url"; then
                observe "$name:recovery-action" WARNING "Container $recovery_command completed; $VERIFY_MESSAGE; awaiting stable recovery scans" 1
                exec {fd}>&-
                return 0
            fi
            sleep "$RECOVERY_POLL_SECONDS"
            elapsed=$((elapsed + RECOVERY_POLL_SECONDS))
        done
    fi
    observe "$name:recovery-failed" CRITICAL "Container $recovery_command failed or service did not pass post-restart verification; attempt budget consumed" 1
    exec {fd}>&-
}

# Read-only VPN audit. It never changes Docker, qBittorrent, Tailscale, or routes.
# The canary proves only a small request bound to the configured interface, not
# every torrent socket. Mullvad's endpoint supplies attribution, not a geo-IP guess.
collect_vpn_evidence() {
    local name="$1" family="$2" interface="$3"
    docker_cmd exec "$name" sh -c '
      case "$1" in
        status) tailscale status --json ;;
        prefs) tailscale debug prefs ;;
        binding) sed -n "s/^Session\\\\Interface=//p" /config/config/qBittorrent.conf /config/qBittorrent.conf /config/qBittorrent/qBittorrent.conf /config/qBittorrent/config/qBittorrent.conf 2>/dev/null | head -n 1 ;;
        dns) getent ahostsv4 am.i.mullvad.net | head -n 1 | cut -d " " -f 1 ;;
        route4) ip -j route get 1.1.1.1 ;;
        route6) ip -j -6 route get 2606:4700:4700::1111 ;;
        canary4|canary6)
          family=-4; [ "$1" != canary6 ] || family=-6
          curl "$family" --noproxy "*" --interface "$2" --proto "=https" \
            --connect-timeout 2 --max-time 4 --max-filesize 4096 --silent --fail \
            https://am.i.mullvad.net/json ;;
      esac' sh "$family" "$interface" 2>/dev/null
}

vpn_finding() {
    RECOVERY_BLOCKED["${1%%:*}"]=1
    observe "$@"
}

diagnose_vpn() (
    # Isolated output-only diagnostic: no state, notifications, or actions.
    log() { shift; printf '%s\n' "$*"; }
    vpn_finding() { printf '%s [%s] %s\n' "$1" "$2" "$3"; }
    printf 'Watchdog: %s; read-only VPN audit\n' "$SCRIPT_VERSION"
    check_vpn_egress "$VPN_CONTAINER"
)

check_vpn_egress() {
    local name="$1" ts prefs binding route device canary family ipv6 dns result=""
    [[ "$VPN_EGRESS_CHECK_ENABLED" == true && "$name" == "$VPN_CONTAINER" ]] || return 0
    if ! ts=$(collect_vpn_evidence "$name" status "") ||
       ! prefs=$(collect_vpn_evidence "$name" prefs "") ||
       ! jq -e 'type=="object" and .BackendState=="Running" and .ExitNodeStatus.Online==true' <<<"$ts" >/dev/null; then
        vpn_finding "$name:vpn-exit" WARNING 'VPN exit-node evidence unavailable or node offline; torrent egress unverified. No configuration or container action performed.'
        return
    fi
    if ! jq -e --arg id "$VPN_EXPECTED_EXIT_NODE_ID" '.ExitNodeStatus.ID==$id' <<<"$ts" >/dev/null ||
       ! jq -e --arg id "$VPN_EXPECTED_EXIT_NODE_ID" '.ExitNodeID==$id and .WantRunning==true' <<<"$prefs" >/dev/null; then
        vpn_finding "$name:vpn-exit" WARNING 'Selected exit node differs from the approved Mullvad node; verify Tailscale settings. No automatic reconfiguration performed.' || return 1
    fi
    binding=$(collect_vpn_evidence "$name" binding "") || binding=""
    if [[ ! "$binding" =~ ^[A-Za-z0-9_.:-]+$ ]]; then
        vpn_finding "$name:vpn-binding" WARNING 'qBittorrent interface binding missing or unreadable; explicit VPN binding required. Torrent egress unverified.'
        return
    fi
    route=$(collect_vpn_evidence "$name" route4 "") || route='[]'
    device=$(jq -r '.[0].dev // "unknown"' <<<"$route" 2>/dev/null) || device=unknown
    if [[ "$binding" != "$VPN_EXPECTED_INTERFACE" || "$device" != "$VPN_EXPECTED_INTERFACE" ]]; then
        vpn_finding "$name:vpn-binding" WARNING "qBittorrent binds $binding; default IPv4 route=$device; expected=$VPN_EXPECTED_INTERFACE. Set qBittorrent Advanced > Network interface to $VPN_EXPECTED_INTERFACE and leave Optional IP address on All addresses. A working Web UI does not verify torrent routing." || return 1
    fi
    dns=$(collect_vpn_evidence "$name" dns "") || dns=""
    case "$dns" in
      ""|0.0.0.0|127.*)
        vpn_finding "$name:vpn-canary-dns" WARNING "Mullvad check hostname resolves to ${dns:-no address} inside qBittorrent. DNS blocking/override prevents egress verification; allow am.i.mullvad.net in the responsible resolver if intended. Watchdog does not bypass DNS policy or infer a VPN leak."
        return ;;
    esac
    for family in 4 6; do
        if [[ "$family" == 6 ]]; then
            if ! ipv6=$(collect_vpn_evidence "$name" route6 "") || ! jq -e 'length>0' <<<"$ipv6" >/dev/null 2>&1; then
                log INFO "$name: IPv6 has no usable route; IPv6 egress not tested"
                continue
            fi
            if ! jq -e --arg dev "$VPN_EXPECTED_INTERFACE" '.[0].dev==$dev' <<<"$ipv6" >/dev/null; then
                vpn_finding "$name:vpn-ipv6" WARNING 'IPv6 route bypasses the expected VPN interface; review IPv6 before relying on VPN isolation.' || return 1
            fi
        fi
        if ! canary=$(collect_vpn_evidence "$name" "canary$family" "$binding") ||
           ! jq -e 'type=="object" and (.mullvad_exit_ip|type)=="boolean"' <<<"$canary" >/dev/null 2>&1; then
            vpn_finding "$name:vpn-egress$family" WARNING "IPv$family interface-bound Mullvad canary unavailable; DNS/TLS/routing or endpoint may be unavailable. Egress is unverified; this does not prove a leak." || return 1
        elif ! jq -e '.mullvad_exit_ip==true' <<<"$canary" >/dev/null; then
            vpn_finding "$name:vpn-egress$family" CRITICAL "IPv$family request bound to $binding was not identified as Mullvad egress. Review torrent binding and VPN routing; watchdog made no container or network changes." || return 1
        else
            result+=" IPv$family=Mullvad"
        fi
    done
    if [[ -n "$result" ]]; then
        log INFO "$name: VPN canary results:$result; binding=$binding default-route=$device (torrent sockets not inspected)"
    fi
}

# SECTION: Per-service evaluation
# Separate container availability, backend readiness and job outcome.
check_service() {
    local name url expected allowed info status health id previous_id previous_count count oom previous_oom
    local started epoch uptime log_path size failures bad=false missing rc
    IFS='|' read -r name url expected allowed <<<"$1"
    maintenance_active "$name"; rc=$?
    if (( rc == 0 )); then
        FROZEN["$name"]=1
        if [[ -n "${ACTIVE_MAINTENANCE_LEASE:-}" && "${PROFILE_BY_NAME[$name]:-$name}" == plex-media* ]];then
            info=$(docker_cmd inspect "$name" 2>/dev/null) && inspect_valid "$info" &&
              wd_capture_downtime "$name" "$info" "$ACTIVE_MAINTENANCE_LEASE" || log WARNING "$name: maintenance timing capture unavailable; no job suppression inferred"
        fi
        log INFO "$name: maintenance active; availability/recovery suspended"
        return
    fi
    (( rc == 1 )) || return 1
    info="$(docker_cmd inspect "$name" 2>/dev/null)"; rc=$?
    if ((rc==0)) && jq -e --arg name "$name" --argjson info "$info" '.[$name]!=null and .[$name]==$info[0].Id and $info[0].State.Running==false' <<<"$APPDATA_RECOVERY_HOLDS" >/dev/null 2>&1;then
        FROZEN["$name"]=1
        log INFO "$name: exact backup-owned stop is under dependency-aware recovery; generic restart held"
        return 0
    fi
    if (( rc != 0 )); then
        missing="$(docker_cmd container ls -a --filter "name=^/${name}$" --format '{{.Names}}' 2>/dev/null)"; rc=$?
        if (( rc == 0 )) && [[ -z "$missing" ]]; then
            observe "$name:missing" CRITICAL "Configured container not found (policy=$expected)"
        else
            observe "$name:inspection" CRITICAL "Container inspection failed or timed out; recovery prohibited"
        fi
        return
    fi
    if ! inspect_valid "$info"; then
        observe "$name:inspection" CRITICAL "Malformed Docker inspection; recovery prohibited"
        return
    fi
    wd_close_downtime "$name" "$info" || log WARNING "$name: maintenance completion timing unavailable; job checks remain conservative"
    read -r status health count oom id < <(jq -r '.[0] | [.State.Status,(.State.Health.Status // "none"),.RestartCount,.State.OOMKilled,.Id] | @tsv' <<<"$info")
    if [[ "$expected" == on-demand && ( "$status" == exited || "$status" == created ) ]]; then
        log INFO "$name: expected on-demand stop"
        if [[ "$status" == exited && "$(jq -r '.[0].State.ExitCode // 0' <<<"$info")" != 0 ]]; then
            observe "$name:job-exit" CRITICAL "On-demand container exited with nonzero status" || return 1
        fi
        check_job "$name" "$info" || return 1
        return
    fi
    started="$(jq -r '.[0].State.StartedAt // ""' <<<"$info")"
    epoch="$(date -d "$started" +%s 2>/dev/null || printf 0)"
    uptime=$((NOW - epoch))
    local measured_grace
    measured_grace=$(sd_allowance "startup/$name" "$CONTAINER_GRACE_SECONDS" 30 "$CONTAINER_GRACE_SECONDS")
    if [[ "$status" == running ]] && (( epoch > 0 && uptime >= 0 && uptime < measured_grace )); then
        FROZEN["$name"]=1
        log INFO "$name: startup grace (${uptime}s)"
        return
    fi
    if [[ "$status" == running && "$health" == healthy ]] && ((uptime>0&&uptime<=BOOT_GRACE_SECONDS));then
        if ! jq -e --arg name "$name" --arg id "$id:$epoch" '.services[$name].readinessInstance==$id' "$STATE_WORK" >/dev/null;then
            sd_record_timing "startup/$name" "$uptime" 0 || true
            mutate --arg name "$name" --arg id "$id:$epoch" '.services[$name].readinessInstance=$id' || return 1
        fi
    fi
    previous_id="$(jq -r --arg name "$name" '.services[$name].id // ""' "$STATE_WORK")"
    previous_count="$(jq -r --arg name "$name" '.services[$name].restartCount // 0' "$STATE_WORK")"
    previous_oom="$(jq -r --arg name "$name" '.services[$name].oom // false' "$STATE_WORK")"
    if [[ "$id" == "$previous_id" ]] && (( count > previous_count )); then
        observe "$name:restart-event" WARNING "Docker restart count increased ($previous_count -> $count)" 1 || return 1
    fi
    if [[ "$oom" == true && ( "$id" != "$previous_id" || "$previous_oom" != true ) ]]; then
        observe "$name:oom-event" WARNING "Docker recorded an out-of-memory termination; inspect memory limits and workload" 1 || return 1
    fi
    if [[ "$status" != running ]]; then
        observe "$name:availability" CRITICAL "Container status=$status" || return 1; bad=true
    elif [[ "$health" != healthy && "$health" != none ]]; then
        observe "$name:availability" CRITICAL "Docker health=$health after startup grace" || return 1; bad=true
    else
        PROBE_RESULT=unconfigured
        if ! endpoint_healthy "$url" "$name"; then
            observe "$name:availability" CRITICAL "Readiness probe failed: $PROBE_MESSAGE" || return 1; bad=true
            [[ "$PROBE_RESULT" != transport ]] || PROBE_FAILURES["$name"]=1
        elif [[ "$PROBE_RESULT" == authentication || ( "$PROBE_RESULT" == unconfigured && -n "$(probe_rule "$name" || true)" ) ]]; then
            RECOVERY_BLOCKED["$name"]=1
            observe "$name:probe-configuration" WARNING "$PROBE_MESSAGE; automatic recovery prohibited" || return 1
        else log_healthy "$name:readiness" "$name: $PROBE_MESSAGE" || return 1; fi
    fi
    log_path="$(jq -r '.[0].LogPath // ""' <<<"$info")"
    if [[ "$CHECK_LOG_SIZE" == true && -n "$log_path" && -f "$log_path" ]]; then
        size="$(stat -c %s "$log_path" 2>/dev/null || printf 0)"
        if (( size >= LOG_SIZE_WARNING_BYTES )); then
            observe "$name:log-size" WARNING "Docker log exceeds limit (${size} bytes); configure Docker log rotation" || return 1
        fi
    fi
    failures="$(jq -r --arg name "$name" '.services[$name].failures // 0' "$STATE_WORK")"
    if [[ "$id" != "$previous_id" ]]; then failures=0; fi
    if [[ "$bad" == true ]]; then failures=$((failures + 1)); else failures=0; fi
    mutate --arg name "$name" --arg id "$id" --argjson count "$count" --argjson oom "$oom" --argjson failures "$failures" \
        --arg status "$status" --argjson now "$NOW" \
        'if (.services[$name].id // "")!=$id then .services[$name]={lastRunningAt:0} else . end |
         .services[$name]=((.services[$name] // {})+{id:$id,restartCount:$count,oom:$oom,failures:$failures}) |
         if $status=="running" then .services[$name].lastRunningAt=$now else . end' || return 1
    if [[ "$status" == running ]]; then check_vpn_egress "$name" || return 1; fi
    check_job "$name" "$info" || return 1
    if [[ "$bad" == true ]]; then RECOVERY_CANDIDATES+=("$name|$url|$status|$allowed"); fi
}

###############################################################################
# GROUPED NOTIFICATIONS AND MAIN
###############################################################################
apply_flapping() {
    local spec name down unstable last
    for spec in "${EFFECTIVE_SPECS[@]}"; do
        name="${spec%%|*}"
        [[ -z "${FROZEN[$name]+yes}" ]] || continue
        down="$(jq -r --arg name "$name" '[.observations | to_entries[] | select(.key == ($name+":availability") or .key == ($name+":missing")) | .value.active] | any' "$STATE_WORK")"
        mutate --arg name "$name" --argjson down "$down" --argjson now "$NOW" --argjson window "$FLAP_WINDOW_SECONDS" --argjson threshold "$FLAP_TRANSITION_THRESHOLD" \
            --argjson stable "$FLAP_STABLE_SECONDS" '
            .flapping //= {} |
            .flapping[$name] = ((.flapping[$name] // {down:$down,history:[],last:$now,unstable:false}) |
                .history |= map(select(. >= ($now-$window))) |
                if .down != $down then .down=$down | .last=$now | .history += [$now] else . end |
                if (.history | length) >= $threshold then .unstable=true else . end |
                if .unstable and ($now - .last >= $stable) then .unstable=false | .history=[] else . end)' || return 1
        unstable="$(jq -r --arg name "$name" '.flapping[$name].unstable' "$STATE_WORK")"
        last="$(jq -r --arg name "$name" '.flapping[$name].last' "$STATE_WORK")"
        if [[ "$unstable" == true ]]; then
            RECOVERY_BLOCKED["$name"]=1
            observe "$name:unstable" WARNING "Repeated availability transitions; grouped unstable incident active. Last transition epoch=$last; require ${FLAP_STABLE_SECONDS}s stable before closing" 1 || return 1
        fi
    done
}

evaluate_shared_failure() {
    local name count="${#PROBE_FAILURES[@]}" persisted
    SHARED_FAILURE=false
    if (( count >= SHARED_FAILURE_THRESHOLD )); then
        SHARED_FAILURE=true
        observe monitor:shared-dependency CRITICAL "$count independent HTTP probes failed transport in one scan; shared network/host cause suspected, not proven; restarts suspended" || return 1
    fi
    persisted="$(jq -r '.observations["monitor:shared-dependency"].active // false' "$STATE_WORK")"
    [[ "$persisted" != true ]] || SHARED_FAILURE=true
    mutate --argjson shared "$SHARED_FAILURE" '.sharedFailure=$shared' || return 1
    if [[ "$SHARED_FAILURE" == true ]]; then
        for name in "${RECOVERY_CANDIDATES[@]}"; do RECOVERY_BLOCKED["${name%%|*}"]=1; done
    fi
}

log_healthy() {
    local name="$1" detail="$2" fp previous last
    if [[ ! -f "${STATE_WORK:-}" ]];then log INFO "$detail";return;fi
    fp=$(printf '%s' "$detail"|sha256sum|cut -d ' ' -f1)
    previous=$(jq -r --arg name "$name" '.healthyLogging[$name].fingerprint // ""' "$STATE_WORK")
    last=$(jq -r --arg name "$name" '.healthyLogging[$name].at // 0' "$STATE_WORK")
    if [[ "$previous" != "$fp" ]] || ((NOW-last>=21600));then
      log INFO "$detail" || return 1
      mutate --arg name "$name" --arg fp "$fp" --argjson now "$NOW" '.healthyLogging //= {} | .healthyLogging[$name]={fingerprint:$fp,at:$now}' || return 1
    fi
}

kometa_weekly_delegate_ready() {
    [[ "$KOMETA_WEEKLY_REPORTING" == true && -f "$MEDIA_STACK_REPORT_STATE" && ! -L "$MEDIA_STACK_REPORT_STATE" ]] || return 1
    jq -e --argjson now "$NOW" '.schema==1 and (.kometaEvidenceOk != false) and (.lastCheckedAt|type=="number") and (.nextDue|type=="number") and
      .lastCheckedAt<=($now+300) and .lastCheckedAt>=($now-8*3600) and .nextDue>=($now-8*3600)' "$MEDIA_STACK_REPORT_STATE" >/dev/null 2>&1
}

# BEGIN WEEKLY JOB REVIEW REDUCER
update_weekly_job_reviews() {
    local spec name profile paused observations input output
    for spec in "${EFFECTIVE_SPECS[@]}";do
        name=${spec%%|*};profile="${PROFILE_BY_NAME[$name]:-$name}"
        case "$profile" in recyclarr|imagemaid) ;; *) continue;;esac
        paused=false;[[ -z "${FROZEN[$name]:-}" ]] || paused=true
        observations=$(jq -c --arg prefix "$name:job-" '.observations|with_entries(select((.key|startswith($prefix)) and .value.active))' "$STATE_WORK") || return 1
        input="$TMP_DIR/$name.weekly-input.json";output="$TMP_DIR/$name.weekly-review.json"
        jq -n --slurpfile state "$STATE_WORK" --arg name "$name" --arg profile "$profile" --argjson now "$NOW" --argjson paused "$paused" --argjson observations "$observations" \
          '{job:($state[0].jobs[$name]//{}),profile:$profile,now:$now,paused:$paused,observations:$observations}' > "$input" || return 1
        if ! timeout --kill-after=2 12 php /dev/fd/3 3<<'JOB_REVIEW_PHP' < "$input" > "$output" 2>/dev/null
<?php
// Pure reducer for compact scheduler/run-log evidence. No files, APIs or actions.
// One catalogue per installed producer; 14 days/128 runs/256 causes maximum.
$input=json_decode(stream_get_contents(STDIN),true,512,JSON_THROW_ON_ERROR);
$now=(int)$input['now'];$cutoff=$now-14*86400;$job=$input['job'];$profile=$input['profile'];
$old=$job['weeklyReview']??['schema'=>1,'trackingSince'=>$now,'issues'=>[],'runs'=>[],'droppedAt'=>0];
if(($old['schema']??0)!==1||!is_array($old['issues'])||!is_array($old['runs']))throw new RuntimeException('Invalid retained weekly job catalogue');
function redactJob($text){
 $s=(string)$text;
 $s=preg_replace('~(?i)(https?://)[^/@\s]+@~','$1[REDACTED]@',$s);
 $s=preg_replace('~(?i)(https?://[^\s?#|]+)[?#][^\s|]*~','$1?[REDACTED]',$s);
 $s=preg_replace('~(?i)(["\x27]?(?:api[_-]?key|token|password|secret|authorization)["\x27]?\s*[:=]\s*)(["\x27]).*?\2~','$1[REDACTED]',$s);
 $s=preg_replace('~(?i)(authorization[=: ]+(?:bearer\s+|basic\s+)?)[^\s,;|]+~','$1[REDACTED]',$s);
 $s=preg_replace('~(?i)((?:api[_-]?key|token|password|secret)[=: ]+)[^\s,;|]+~','$1[REDACTED]',$s);
 return substr(preg_replace('/\s+/',' ',trim($s)),0,900);
}
function resolveJobCause(&$row,$at,$reason){
 $row['resolvedAt']=$at;$row['resolution']=$reason;
 $history=$row['recoveries']??[];if(!in_array($at,$history,true))$history[]=$at;
 $row['recoveries']=array_slice($history,-8);
}
function jobCause(&$cat,$key,$message,$severity,$at,$run,$source){
 $prior=$cat['issues'][$key]??null;
 $row=$prior??['id'=>$key,'firstSeen'=>$at,'lastSeen'=>$at,'affectedRuns'=>[],'resolvedAt'=>0,'occurrences'=>0];
 if(!in_array($run,$row['affectedRuns'],true)){$row['affectedRuns'][]=$run;$row['occurrences']++;}
 $row['affectedRuns']=array_slice($row['affectedRuns'],-128);
 if($prior && ($at<$prior['lastSeen'] || ($prior['resolvedAt']??0)>=$at)){
  $row['firstSeen']=min($row['firstSeen'],$at);$cat['issues'][$key]=$row;return;
 }
 if($prior && ($prior['resolvedAt']??0)>0)$row['firstSeen']=$at;
 $row['lastSeen']=$at;$row['message']=redactJob($message);$row['severity']=$severity;$row['source']=$source;$row['resolvedAt']=0;
 $cat['issues'][$key]=$row;
}

$cat=$old;$cat['lastScanAt']=$now;$paused=(bool)($input['paused']??false);
$observations=$input['observations']??[];
$invalid=false;foreach($observations as $key=>$o)if(preg_match('/:job-(evidence|unverified)$/',$key))$invalid=true;
$valid=!$paused && !$invalid && ($job['scanned']??0)>=$now-600 && ($job['scanned']??0)<=$now+300;
if($profile==='imagemaid')$valid=$valid && !($job['runLog']['gap']??true) && !($job['runLog']['backlog']??true);
$valid=$valid && !in_array($job['result']??'unknown',['unknown','completed-unverified'],true);
$cat['profile']=$profile;
$cat['coverage']=['valid'=>$valid,'paused'=>$paused,'source'=>$job['evidenceSource']??'unknown','checkedAt'=>$now];
if($paused){$cat['issues']=(object)$cat['issues'];$cat['runs']=(object)$cat['runs'];echo json_encode($cat,JSON_THROW_ON_ERROR);exit;}
$records=$profile==='imagemaid'?($job['runLog']['reviewRuns']??[]):($job['logState']['reviewRuns']??[]);
// A prior cached result has a date/outcome, but no reconstructed reason history.
// It cannot prove clean coverage or resolve any newly tracked finding.
if(!$records && ($job['finished']??0)>0)$records=[['id'=>'retained:'.($job['finished']), 'started'=>$job['started']??0,'finished'=>$job['finished'],'result'=>$job['result']??'unknown','complete'=>false,'findings'=>[],'source'=>$job['evidenceSource']??'unknown','retained'=>true]];
$cat['droppedAt']=max($cat['droppedAt']??0,$job['runLog']['reviewDroppedAt']??0,$job['logState']['reviewDroppedAt']??0);
foreach($records as $row)if(($row['captureLimited']??false) && ($row['finished']??0)>=$cutoff)$cat['droppedAt']=max($cat['droppedAt']??0,$row['finished']);
usort($records,fn($a,$b)=>($a['finished']??0)<=>($b['finished']??0));
$latestProcessed=(int)($cat['latestProcessed']??0);
foreach($records as $record){
 $at=$record['finished']??0;$id=$record['id']??'';
 if(is_int($at)&&$at<$cutoff)continue;
 if(!is_int($at)||$at>$now+300||!is_string($id)||$id===''||!is_array($record['findings']??[])){$cat['coverage']['valid']=false;continue;}
 $revision=hash('sha256',json_encode($record,JSON_THROW_ON_ERROR));
 $existing=$cat['runs'][$id]??null;
 if($existing && ($existing['revision']??'')===$revision)continue;
 $findings=$record['findings']??[];$counts=$record['counts']??[];$keys=[];$reasonsValid=true;
 foreach($findings as $f){
  if(!is_array($f)||!is_string($f['message']??null)){$reasonsValid=false;$cat['coverage']['valid']=false;continue;}
  $message=redactJob($f['message']);$severity=strtoupper($f['severity']??'WARNING');
  $key=substr(hash('sha256',$profile.'|'.$severity.'|'.$message),0,24);$keys[$key]=true;
  jobCause($cat,$key,$message,$severity,$at,$id,$record['source']??($job['evidenceSource']??'unknown'));
 }
 if(in_array($record['result']??'',['failed','completed-errors','completed-warnings','completed-unverified'],true) && !$keys){
  $message='Recorded job outcome: '.$record['result'].'; detailed reasons were not captured. Review the native run log.';
  $key=substr(hash('sha256',$profile.'|'.$message),0,24);$keys[$key]=true;
  jobCause($cat,$key,$message,'WARNING',$at,$id,$record['source']??'native job');
 }
 $complete=($record['complete']??false)===true && $reasonsValid && !($record['captureLimited']??false);
 // Exact complete clean scheduler/run evidence resolves processing causes.
 // Operational conditions (missed run/evidence) require their own recovery.
 if($at>=$latestProcessed && $complete && ($record['result']??'')==='success' && !$keys){
  foreach($cat['issues'] as &$issue)if(($issue['kind']??'processing')==='processing' && ($issue['lastSeen']??0)<$at && !($issue['resolvedAt']??0)){
   resolveJobCause($issue,$at,'A subsequent complete native run finished without recorded errors or warnings.');
  }unset($issue);
 }
 $cat['runs'][$id]=['id'=>$id,'started'=>$record['started']??0,'finished'=>$at,'result'=>$record['result']??'unknown','complete'=>$complete,'clean'=>($complete && ($record['result']??'')==='success' && !$keys),'counts'=>$counts,'revision'=>$revision,'retained'=>$record['retained']??false];
 $latestProcessed=max($latestProcessed,$at);
}
$cat['latestProcessed']=$latestProcessed;
// Late-arriving old failures remain in history without reopening a cause that
// a later complete native run has already cleared.
foreach($cat['issues'] as &$issue)if(($issue['kind']??'processing')==='processing' && !($issue['resolvedAt']??0)){
 foreach($cat['runs'] as $r)if(($r['clean']??false) && $r['finished']>$issue['lastSeen']){
  resolveJobCause($issue,$r['finished'],'A later complete clean native run already verified recovery when this older evidence arrived.');break;
 }
}unset($issue);

$activeOps=[];
foreach($observations as $key=>$o){
 // Processing errors come from exact run records above; retain failures even
 // if a later run succeeds before the weekly consumer runs.
 if(!preg_match('/:job-(overdue|frequency|overrun|evidence|unverified)$/',$key))continue;
 $id='operation:'.substr(hash('sha256',$key),0,24);$activeOps[$id]=true;
 jobCause($cat,$id,$o['message']??$key,$o['severity']??'WARNING',$now,'condition:'.($o['first']??$now),$job['evidenceSource']??'watchdog');
 $cat['issues'][$id]['kind']='operational';
}
if($valid)foreach($cat['issues'] as $id=>&$issue)if(($issue['kind']??'')==='operational' && !isset($activeOps[$id]) && !($issue['resolvedAt']??0)){
 resolveJobCause($issue,$now,'Docker watchdog confirmed that the exact job-evidence/deadline condition cleared with current valid evidence.');
}unset($issue);
$cat['runs']=array_filter($cat['runs'],fn($r)=>$r['finished']>=$cutoff);
uasort($cat['runs'],fn($a,$b)=>$a['finished']<=>$b['finished']);
if(count($cat['runs'])>128){$cat['droppedAt']=$now;$cat['runs']=array_slice($cat['runs'],-128,null,true);}
$cat['issues']=array_filter($cat['issues'],fn($r)=>!($r['resolvedAt']??0)||$r['resolvedAt']>=$cutoff);
if(count($cat['issues'])>256){uasort($cat['issues'],fn($a,$b)=>$a['lastSeen']<=>$b['lastSeen']);$cat['issues']=array_slice($cat['issues'],-256,null,true);$cat['droppedAt']=$now;}
if($cat['coverage']['valid'])$cat['lastEvidenceAt']=$now;
$cat['issues']=(object)$cat['issues'];$cat['runs']=(object)$cat['runs'];
echo json_encode($cat,JSON_THROW_ON_ERROR|JSON_UNESCAPED_SLASHES);

JOB_REVIEW_PHP
        then
            observe "$name:weekly-review-evidence" WARNING 'Weekly job catalogue could not be updated; previous findings retained; availability monitoring continues' 1 || return 1
            mutate --arg name "$name" --argjson now "$NOW" '.jobs[$name].weeklyReviewError=$now' || return 1
            continue
        fi
        mutate --arg name "$name" --argjson now "$NOW" --slurpfile review "$output" '.jobs //= {} | .jobs[$name] //= {firstSeen:$now,started:0,finished:0,success:0,result:"unknown",scanned:0,logState:{},runLog:{},history:[]} | .jobs[$name].weeklyReview=($review[0]+{containerName:$name}) | .jobs[$name].weeklyReviewError=0' || return 1
    done
}
# END WEEKLY JOB REVIEW REDUCER

weekly_job_delegates() {
    local base='[]' extra='[]'
    kometa_weekly_delegate_ready && base='["kometa","lometa"]'
    if [[ "$STACK_WEEKLY_REPORTING" == true && -f "$MEDIA_STACK_REPORT_STATE" && ! -L "$MEDIA_STACK_REPORT_STATE" ]] &&
       jq -e --argjson now "$NOW" '.schema==1 and (.reportCapabilities|index("scheduled-job-review-v1")!=null) and (.producerEvidenceOk|type)=="object" and .lastCheckedAt<=$now+300 and .lastCheckedAt>=$now-8*3600 and .nextDue>=$now-8*3600' "$MEDIA_STACK_REPORT_STATE" >/dev/null 2>&1;then
        extra=$(jq -c --slurpfile state "$STATE_WORK" --argjson now "$NOW" '[.producerEvidenceOk|to_entries[]|select(.value==true)|.key as $name|
          select(($state[0].jobs[$name].weeklyReview.profile|IN("recyclarr","imagemaid")) and ($state[0].jobs[$name].weeklyReviewError//0)==0 and
                 $state[0].jobs[$name].weeklyReview.lastScanAt>=$now-3600 and ($state[0].inventory[$name].retiredAt//0)==0)|$name]' "$MEDIA_STACK_REPORT_STATE") || return 1
    fi
    if [[ "$STACK_WEEKLY_REPORTING" == true && -f "$MEDIA_STACK_REPORT_STATE" && ! -L "$MEDIA_STACK_REPORT_STATE" ]] && jq -e --argjson now "$NOW" '.schema==1 and .metafusionEvidenceOk==true and .lastCheckedAt>=$now-8*3600 and .lastCheckedAt<=$now+300 and .nextDue>=$now-8*3600' "$MEDIA_STACK_REPORT_STATE" >/dev/null;then base=$(jq -c '.+["metafusion"]|unique' <<< "$base");fi
    jq -nc --argjson base "$base" --argjson extra "$extra" '$base+$extra|unique'
}

# Presentation only: group exact container keys; report changes and persistent
# critical conditions without repeating every unchanged warning in each email.
watchdog_notification_body() {
    jq -r --arg scope "${3:-all}" --argjson now "$NOW" --argjson current "$1" --argjson previous "$2" '
      def concise: gsub("[\\r\\n]+";" ")|if length>1200 then .[0:1200]+"… (additional evidence retained)" else . end;
      . as $state |
      [ .observations|to_entries[]|.key as $key|select($current|has($key))|
        .+{changed:($previous[$key]!=$current[$key]),app:(.key|split(":")[0]),kind:(.key|split(":")[1])}] as $active |
      [$active[]|select(.changed or .value.severity=="CRITICAL")] as $shown |
      ["DOCKER SERVICE REPORT",
       ([($active|map(select(.kind!="recovery-action"))|length|tostring)+" active finding(s)",
         ($active|map(select(.kind=="recovery-action"))|length|tostring)+" recovery verification(s) pending"]|join("; ")),""]+
      ([$shown|group_by(.app)[]]|sort_by([if any(.[];.value.severity=="CRITICAL") then 0 else 1 end,.[0].app])|
        map(["- "+.[0].app]+[.[]|
          "  "+(if .kind=="recovery-action" then "Recovery verifying" elif .value.severity=="CRITICAL" then "NEEDS ATTENTION" else "Finding" end)+": "+.kind+" — "+(.value.message|concise),
          (if (.value.runFinishedAt // 0)>0 then "  Native run: "+(.value.runFinishedAt|strflocaltime("%d %b %H:%M %Z"))+"; this reports that job outcome, not a new job failure at every check." else empty end),
          (if .kind=="recovery-action" then "  Pending: stable health checks after the verified container action."
           elif .kind=="probe-configuration" or .kind=="unclassified" then "  Recommended next step: correct this monitoring configuration; automatic restart is withheld."
           elif .kind=="availability" or .kind=="recovery-failed" or .kind=="recovery-budget" then "  Recommended next step: review current container/readiness evidence; bounded recovery continues only when its safeguards permit."
           elif .kind|startswith("job-") then "  Recommended next step: review the native job result; job/content findings do not authorize container restarts."
           else "  Recommended next step: review the stated condition; scheduled checks continue." end)]|join("\n")))+
      [if ($active|length)>($shown|length) then "\nUnchanged findings still active: "+([$active[]|select((.changed or .value.severity=="CRITICAL")|not)]|group_by(.app)|map(.[0].app+" ("+(length|tostring)+")")|join(", ")) else empty end]+
      [($previous|keys)-($current|keys)|.[]|. as $key|
        if ($state.inventory[($key|split(":")[0])].retiredAt // 0)>0 then "Retired alert: "+$key
        elif ($key|endswith(":job-failed")) and ($state.observations[(($key|split(":")[0])+":job-partial")].active // false) then "Job outcome reclassified: "+$key+"; partial item failures remain in weekly review; job success is not asserted."
        elif ($key|endswith(":job-failed")) and ($state.jobs[($key|split(":")[0])].maintenanceOutcome // null)!=null then "Job outcome reclassified: "+$key+"; maintenance blocked execution; success is unverified."
        else "Resolved: "+$key end]+
      [(.inventoryOutbox // {})|to_entries[]|select($scope=="all")|(if .value.kind=="recovery" then "Recovery: " else "Inventory: "+.key+" — " end)+.value.message] |
      join("\n")' "$STATE_WORK"
}

# SECTION: Grouped notification
# Deliver actionable lifecycle changes and retain failed delivery.
notify_changes() {
    local current previous body importance=normal description delegates scope="${1:-all}"
    delegates=$(weekly_job_delegates) || return 1
    current="$(jq -cS --arg scope "$scope" --argjson delegates "$delegates" '. as $state | .observations | with_entries(select(.value.active) | select($scope=="all" or (.key|startswith($scope))) | select((.key|endswith(":job-maintenance"))|not) |
        select(((.key|split(":")[0]) as $name|($delegates|index($name))!=null and (.key|test(":job-(errors|warnings|partial)$")))|not) |
        select((.key | test(":(availability|missing)$") | not) or
            (($state.flapping[(.key | split(":")[0])].unstable // false | not) and
             ($state.observations["monitor:shared-dependency"].active // false | not)))) | map_values(.severity)' "$STATE_WORK")" || return 1
    previous="$(jq -cS --arg scope "$scope" --argjson delegates "$delegates" '.notification.issues | with_entries(select($scope=="all" or (.key|startswith($scope))) | select((.key|endswith(":job-maintenance"))|not) | select(((.key|split(":")[0]) as $name|($delegates|index($name))!=null and (.key|test(":job-(errors|warnings|partial)$")))|not))' "$STATE_WORK")" || return 1
    local retired_pending
    retired_pending=0
    [[ "$scope" != all ]] || retired_pending=$(jq -r '(.inventoryOutbox // {})|length' "$STATE_WORK")
    if [[ "$current" == "$previous" && "$retired_pending" == 0 ]]; then mutate --arg scope "$scope" --argjson current "$current" '.notification.issues=(if $scope=="all" then $current else ((.notification.issues|with_entries(select(.key|startswith($scope)|not)))+$current) end)'; return $?; fi
    description="Docker watchdog: active findings require review"
    if [[ "$current" != '{}' ]] && jq -e 'all(keys[];test(":job-(errors|warnings|partial)$"))' <<<"$current" >/dev/null;then
        description="Docker watchdog: processing findings remain active"
    fi
    [[ "$current" != '{}' ]] || description="Docker watchdog findings cleared"
    if [[ "$current" == '{}' ]] && jq -e 'any(.observations|to_entries[];.value.active and (.key|endswith(":job-partial")))' "$STATE_WORK" >/dev/null;then description="Service availability clear; partial job findings delegated to weekly review";fi
    if ((retired_pending>0));then
        description='Monitoring inventory updated'
        if jq -e 'all(.inventoryOutbox[];.kind=="recovery")' "$STATE_WORK" >/dev/null;then description='Appdata maintenance recovery completed';fi
    fi
    [[ "$scope" != 'monitor:backup-' ]] || description='Appdata maintenance requires attention'
    if jq -e 'any(.[]; . == "CRITICAL")' <<<"$current" >/dev/null; then importance=alert
    elif [[ "$current" != '{}' ]]; then importance=warning; fi
    if [[ "$current" != '{}' ]] && jq -e 'all(keys[];endswith(":recovery-action"))' <<<"$current" >/dev/null;then
        description='Docker watchdog: recovery verification pending';importance=normal
    fi
    body=$(watchdog_notification_body "$current" "$previous" "$scope") || return 1
    body+=$'\n\n'"Detailed condition and recovery evidence: $LOG_FILE"
    if [[ ! -x "$NOTIFY_BIN" ]] || ! usr_ops_notify timeout 30 "$NOTIFY_BIN" -i "$importance" -s "Docker Service Watchdog" -d "$description" -m "$body"; then
        log ERROR "Notification failed; delivery checkpoint unchanged"
        return 1
    fi
    mutate --arg scope "$scope" --argjson current "$current" '.notification.issues=(if $scope=="all" then $current else ((.notification.issues|with_entries(select(.key|startswith($scope)|not)))+$current) end) | if $scope=="all" then .inventoryOutbox={} else . end'
}

write_receipt() {
    local status="$1" tmp
    tmp="$(mktemp "$STATUS_DIR/.docker-watchdog.XXXXXX")" || return 1
    jq -n --slurpfile state "$STATE_WORK" --arg name docker_service_watchdog --arg status "$status" --arg version "$SCRIPT_VERSION" \
        --arg summary "${BACKUP_SUPPRESSION_REASON:-Watchdog execution complete; status=$status; recovery_enabled=$AUTO_RESTART}" --arg log "$LOG_FILE" --argjson epoch "$NOW" \
        '$state[0] as $s | {name:$name,status:$status,scriptVersion:$version,summary:$summary,log:$log,epoch:$epoch,availabilityStatus:(if $status=="DEFERRED" then "UNVERIFIED" elif any($s.observations|to_entries[];.value.active and (.key|test(":(availability|probe-configuration|missing)$"))) then "ATTENTION" else "OK" end),jobReviewCount:([$s.observations|to_entries[]|select(.value.active and (.key|test(":job-(errors|warnings|partial)$")))]|length)}' >"$tmp" &&
        mv -f -- "$tmp" "$STATUS_DIR/docker_service_watchdog.json"
}

# SECTION: Run orchestration
# Discover current inventory, honour maintenance and publish health evidence.
main() {
    case "${1:-}" in --startup-policy|--startup-readiness|--update-schedule|--readiness|--update-readiness|--diagnose|--diagnose-vpn|--version|--help|-h|--maintenance) ;;
        *) exec {STATE_EXPORT_FD}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 1
           if ! flock -s -n "$STATE_EXPORT_FD"; then printf 'State export active; watchdog invocation deferred.\n'; return 0; fi;;
    esac
    local spec name url expected allowed uptime status=OK failed=false command
    case "${1:-}" in
        --help|-h) printf '%s\n' 'Usage: bash docker_service_watchdog.sh [--readiness CONTAINER|--update-readiness CONTAINER|--update-schedule CONTAINER|--version|--diagnose-vpn|--diagnose CONTAINER [URL]|--maintenance CONTAINER MINUTES REASON|--record-job PROFILE EXIT_CODE [START_EPOCH]]'
            printf '%s\n' 'Schedule every five minutes. Recovery requires global AND per-service permission.' \
                'Maintenance suppresses availability checks/restarts, freezes active findings, and expires within 24h.' \
                'Verified appdata backup defers all watchdog checks/alerts/restarts until completion plus two minutes; dead/expired owners resume checks.' \
                'Remove /run/docker-service-maintenance/CONTAINER.manual.json to end a manual lease early.' \
                'Healthy/unchanged runs stay silent. Failures and recovery require consecutive scans.' \
                'Internal schedulers need native status, timestamped whole-run evidence, or producer receipts.' \
                'Run docker_watchdog_liveness.sh independently every five minutes to monitor this script.' \
                '--startup-policy / --startup-readiness CONTAINER: read-only startup policy/probes; no incident updates, actions or job-history gates.' \
                '--update-schedule prints native scheduling inputs for the updater; never changes app schedules.' \
                '--diagnose-vpn prints read-only binding, exit-node, DNS and egress evidence; no state or notifications.'; return 0 ;;
        --startup-policy) [[ $# == 1 ]] || return 2;startup_policy_json;return $?;;
        --startup-readiness) [[ $# == 2 ]] || return 2;startup_readiness_json "$2";return $?;;
        --update-schedule) [[ $# == 2 ]] || return 2;container_update_schedule "$2";return $?;;
        --readiness|--update-readiness) [[ $# == 2 ]] || return 2;local purpose=health;[[ "$1" != --update-readiness ]] || purpose=update;readiness_json "$2" "$purpose";return $?;;
        --version) printf 'docker_service_watchdog.sh %s\n' "$SCRIPT_VERSION"; return 0 ;;
        --diagnose-vpn) [[ $# == 1 ]] || return 2; diagnose_vpn; return $? ;;
        --diagnose) [[ $# == 2 || $# == 3 ]] || return 2; diagnose_service "$2" "${3:-}"; return $? ;;
        --maintenance) [[ $# == 4 ]] || return 2; set_manual_maintenance "$2" "$3" "$4"; return $? ;;
        --record-job) [[ $# == 3 || $# == 4 ]] || return 2; record_job "$2" "$3" "${4:-0}"; return $? ;;
        '') ;;
        *) return 2 ;;
    esac
    for command in docker jq curl flock timeout sha256sum date stat; do command -v "$command" >/dev/null || return 1; done
    local -A configured=()
    for spec in "${SERVICE_SPECS[@]}"; do
        IFS='|' read -r name url expected allowed <<<"$spec"
        [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && ( "$expected" == always || "$expected" == on-demand ) && "$allowed" =~ ^[01]$ ]] || return 2
        [[ -z "$url" || "$url" =~ ^https?:// ]] || return 2
        [[ -z "${configured[$name]+yes}" ]] || return 2
        configured["$name"]=1
    done
    local number flag
    for number in "$COMMAND_TIMEOUT_SECONDS" "$HTTP_CONNECT_TIMEOUT" "$HTTP_MAX_TIME" "$FAILURE_CONFIRM_SCANS" "$RECOVERY_CONFIRM_SCANS" \
        "$CONSECUTIVE_FAILURES_BEFORE_RESTART" "$RESTART_COOLDOWN_SECONDS" "$RESTART_BUDGET_WINDOW_SECONDS" "$MAX_RESTART_ATTEMPTS" \
        "$RECOVERY_TIMEOUT_SECONDS" "$RECOVERY_POLL_SECONDS" "$MAX_MAINTENANCE_SECONDS" "$LOG_MAX_BYTES" "$PROBE_MAX_BYTES" "$JOB_READ_MAX_BYTES" \
        "$SHARED_FAILURE_THRESHOLD" "$FLAP_WINDOW_SECONDS" "$FLAP_TRANSITION_THRESHOLD" "$FLAP_STABLE_SECONDS" "$PROBE_UI_MAX_BYTES" "$PROBE_MAX_ROUTES" "$JOB_LOG_SCAN_MAX_BYTES"; do
        [[ "$number" =~ ^[1-9][0-9]*$ ]] || return 2
    done
    (( JOB_LOG_SCAN_MAX_BYTES >= 1024 && JOB_LOG_SCAN_MAX_BYTES <= 512 * 1024 * 1024 )) || return 2
    for number in "$BOOT_GRACE_SECONDS" "$CONTAINER_GRACE_SECONDS" "$LOG_SIZE_WARNING_BYTES" "$PROBE_MAX_REDIRECTS"; do [[ "$number" =~ ^[0-9]+$ ]] || return 2; done
    for flag in "$AUTO_RESTART" "$RECOVER_UNEXPECTED_EXITS" "$CHECK_LOG_SIZE" "$DISCOVER_UNCLASSIFIED" "$REQUIRE_VERIFIED_JOB_SUCCESS" "$KOMETA_WEEKLY_REPORTING" "$VPN_EGRESS_CHECK_ENABLED"; do [[ "$flag" == true || "$flag" == false ]] || return 2; done
    local profile max_age runtime source
    for spec in "${JOB_RULES[@]}"; do
        IFS='|' read -r profile max_age runtime source <<<"$spec"
        [[ "$profile" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && "$max_age" =~ ^(0|[1-9][0-9]*)$ && "$runtime" =~ ^(0|[1-9][0-9]*)$ ]] || return 2
    done
    local min_runs hours port path kind pattern
    for spec in "${JOB_FREQUENCY_RULES[@]}"; do
        IFS='|' read -r profile min_runs hours <<<"$spec"
        [[ "$profile" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && "$min_runs" =~ ^[1-9][0-9]*$ && "$hours" =~ ^[1-9][0-9]*$ ]] || return 2
    done
    for spec in "${PROBE_RULES[@]}"; do
        IFS='|' read -r profile port path kind pattern <<<"$spec"
        [[ "$profile" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && "$port" =~ ^[1-9][0-9]*$ && "$path" == /* ]] || return 2
        (( port <= 65535 )) || return 2
        case "$kind" in plex|ping|version|version-json|reachable) ;; recognize) [[ -n "$pattern" ]] || return 2;; *) return 2;; esac
    done
    exec 9>"$LOCK_FILE" || return 1
    flock -n 9 || { heartbeat_event skip; return 0; }
    heartbeat_event start || return 1
    HEARTBEAT_STARTED=true
    trap 'finish_watchdog "$?"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    mountpoint -q "$VAULT_MOUNT" || return 1
    usr_ops_storage_prepare "$STATE_DIR" || return 1
    mkdir -p -- "$STATE_DIR" "$STATUS_DIR" "$DOCKER_MAINTENANCE_DIR" || return 1
    bound_existing_logs || return 1
    TMP_DIR="$(mktemp -d /tmp/docker-watchdog.XXXXXX)" || return 1
    STATE_WORK="$TMP_DIR/state.json"
    load_state || return 1
    wd_prune_downtime || return 1
    watchdog_appdata_recovery || return 1
    local backup_gate_rc=0
    watchdog_backup_suppressed || backup_gate_rc=$?
    ((backup_gate_rc!=2)) || return 1
    if ((backup_gate_rc==0));then
        watchdog_capture_backup_plex_windows || log WARNING 'Plex maintenance timing capture unavailable; historical job classification remains conservative'
        mutate --argjson now "$NOW" --arg reason "$BACKUP_SUPPRESSION_REASON" '.backupMonitoring={status:"DEFERRED",observedAt:$now,reason:$reason}' || return 1
        # Only backup-owned exceptions may notify during blanket maintenance.
        if [[ "${BACKUP_EXCEPTION_NOTIFY:-false}" == true ]];then notify_changes 'monitor:backup-' || return 1;fi
        log INFO "$BACKUP_SUPPRESSION_REASON; unrelated findings preserved; only backup recovery/overrun changes can notify"
        save_state && write_receipt DEFERRED || return 1
        EXECUTION_COMPLETE=true
        return 0
    fi
    mutate '.backupMonitoring={status:"ACTIVE"}' || return 1
    watchdog_schedule_inventory || return 1
    watchdog_check_execution_audit || return 1
    read -r uptime _ <"$UPTIME_FILE" || return 1
    if (( ${uptime%%.*} < BOOT_GRACE_SECONDS )); then
        log INFO "Boot grace active; checks deferred"
        write_receipt WARNING
        EXECUTION_COMPLETE=true
        return 0
    fi
    if docker_cmd info >/dev/null 2>&1; then
        if resolve_inventory; then
            for spec in "${EFFECTIVE_SPECS[@]}"; do check_service "$spec" || { failed=true; break; }; done
        else failed=true; RECOVERY_SAFE=false; fi
    else
        RECOVERY_SAFE=false
        freeze_service_observations
        for spec in "${SERVICE_SPECS[@]}"; do FROZEN["${spec%%|*}"]=1; done
        observe monitor:docker CRITICAL "Docker daemon unavailable or timed out; container recovery prohibited" || return 1
    fi
    if [[ "$failed" == true ]]; then
        RECOVERY_SAFE=false
        freeze_service_observations
        observe monitor:execution CRITICAL "Monitoring/state operation failed; remaining service observations deferred" 1 || return 1
        for spec in "${SERVICE_SPECS[@]}"; do FROZEN["${spec%%|*}"]=1; done
    fi
    finish_observations || return 1
    update_weekly_job_reviews || return 1
    apply_flapping && evaluate_shared_failure || return 1
    if [[ "$failed" != true ]]; then
        for spec in "${RECOVERY_CANDIDATES[@]}"; do
            IFS='|' read -r name url status allowed <<<"$spec"
            attempt_recovery "$name" "$url" "$status" "$allowed" || { failed=true; break; }
        done
    fi
    status=OK
    notify_changes || failed=true
    if jq -e 'any(.observations[]; .active and .severity == "CRITICAL")' "$STATE_WORK" >/dev/null; then status=CRITICAL
    elif jq -e 'any(.observations[]; .active)' "$STATE_WORK" >/dev/null; then status=WARNING; fi
    [[ "$failed" != true ]] || status=FAILED
    save_state && write_receipt "$status" || return 1
    [[ "$failed" != true ]] || EXECUTION_COMPLETE=false
    [[ "$failed" == true ]] || EXECUTION_COMPLETE=true
    log INFO "Watchdog v$SCRIPT_VERSION complete; status=$status"
    [[ "$status" != CRITICAL && "$status" != FAILED ]]
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi

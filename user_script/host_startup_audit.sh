#!/bin/bash
#arrayStarted=true
#backgroundOnly=true
#clearLog=true
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="1.4.1"
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]];then
    printf 'host_startup_audit.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Check readiness after the array starts.
# WORKFLOW: Discover required startup services; run bounded parallel probes adjusted for load
#   and prior timing; publish readiness after stable observations.
# SAFETY LIMITS: Do not repair services or repeatedly treat an array-start event as a recurring
#   schedule; honour startup grace and maintenance.
# COORDINATION: Consume existing producer/watchdog evidence; publish one boot-specific
#   completion receipt for backup_health_audit.
# LOGGING: logs/current.log plus compressed logs/archive/; latest five runs total.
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

sd_pressure_workers() {
    local maximum="$1" load cores available total
    cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1);read -r load _ </proc/loadavg || load=0
    read -r available total < <(awk '/^MemAvailable:/{a=$2}/^MemTotal:/{t=$2}END{print a+0,t+0}' /proc/meminfo)
    if awk -v l="$load" -v c="$cores" -v a="$available" -v t="$total" 'BEGIN{exit !(l>c*.85 || (t>0&&a/t<.15))}';then printf '%s\n' "$((maximum>1?maximum/2:1))";else printf '%s\n' "$maximum";fi
}
# END SYSTEM DYNAMIC POLICIES
# BEGIN PER-RUN LOGGING
# Shared per-run operational logging. Caller acquires its normal script lock first.
# current.log is the latest run; archive/ contains up to RUN_LOG_KEEP-1 prior runs.
RUN_LOG_KEEP="${RUN_LOG_KEEP:-5}"
RUN_LOG_MAX_BYTES="${RUN_LOG_MAX_BYTES:-2097152}"

usr_run_log_bound() {
    local file="$1" max="${2:-2097152}" size temp
    [[ "$max" =~ ^[1-9][0-9]*$ ]] && ((max>=4096)) || return 1
    [[ -f "$file" && ! -L "$file" && $(stat -c %h "$file") == 1 ]] || return 1
    size=$(stat -c %s "$file") || return 1
    ((size<=max)) && return 0
    temp=$(mktemp "${file%/*}/.run-log-tail.XXXXXX") || return 1
    { printf '[Earlier output omitted by the per-run size safeguard]\n'; tail -c "$((max-128))" -- "$file"; } >"$temp" || { rm -f -- "$temp";return 1; }
    # Keep the inode: an existing tee/append descriptor must not become detached.
    cat "$temp" >"$file";local rc=$?;rm -f -- "$temp";return "$rc"
}

usr_run_log_prune() {
    local logs="$1" keep="${RUN_LOG_KEEP:-5}" retain file
    local -a entries=()
    [[ "$keep" =~ ^[1-9][0-9]*$ && -d "$logs/archive" && ! -L "$logs/archive" ]] || return 1
    retain=$keep;[[ ! -f "$logs/current.log" ]] || retain=$((keep-1))
    mapfile -t entries < <(find "$logs/archive" -maxdepth 1 -type f -name 'run-*.log.gz' -printf '%T@\t%f\n' | sort -nr | cut -f2-)
    local i
    for ((i=retain;i<${#entries[@]};i++));do
        file=${entries[$i]}
        [[ "$file" =~ ^run-[0-9]{8}_[0-9]{6}_[0-9]+_[0-9]+\.log\.gz$ && ! -L "$logs/archive/$file" ]] || return 1
        rm -f -- "$logs/archive/$file" || return 1
    done
}

usr_run_log_begin() (
    # A short lock protects publication only. No inherited lock can strand workers.
    local root="$1" logs="$1/logs" fd id old='' pid='' stamp='' boot='' current_boot current_stamp temp archive permissions mask
    [[ "$RUN_LOG_KEEP" =~ ^[1-9][0-9]*$ && "$RUN_LOG_MAX_BYTES" =~ ^[1-9][0-9]*$ ]] && ((RUN_LOG_MAX_BYTES>=4096)) || return 1
    [[ -d "$root" && ! -L "$root" && ! -L "$logs" ]] || return 1
    mkdir -p -- "$logs" || return 1
    for temp in "$logs/archive" "$logs/current.log" "$logs/.current-run" "$logs/.run-log.lock";do [[ ! -L "$temp" ]] || return 1;done
    mkdir -p -- "$logs/archive" || return 1
    exec {fd}>"$logs/.run-log.lock" || return 1
    flock -w 5 "$fd" || return 75
    current_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || current_boot=unavailable
    if [[ -f "$logs/.current-run" ]];then
        IFS='|' read -r old pid stamp boot <"$logs/.current-run" || return 1
        [[ "$old" =~ ^[0-9]{8}_[0-9]{6}_[0-9]+_[0-9]+$ && "$pid" =~ ^[0-9]+$ && "$stamp" =~ ^[0-9]+$ && "$boot" =~ ^[a-zA-Z0-9-]+$ ]] || return 1
        if [[ "$boot" == "$current_boot" ]] && kill -0 "$pid" 2>/dev/null;then
            current_stamp=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}') || current_stamp=0
            [[ -n "$current_stamp" ]] || current_stamp=0
            # Parent Bash owns this call; the helper itself is a short subshell.
            if [[ "$stamp" == "$current_stamp" ]];then
                [[ "$pid" == "${USR_RUN_LOG_OWNER:-}" ]] && return 0
                printf 'Run log is owned by an active invocation; no archive/truncation performed.\n' >&2;return 75
            fi
        fi
    fi
    mask=$(umask);permissions=$(printf '%o' "$((0666 & ~(8#$mask)))")
    if [[ -f "$logs/current.log" ]];then
        permissions=$(stat -c %a "$logs/current.log") || return 1
        [[ $(stat -c %h "$logs/current.log") == 1 ]] || return 1
        [[ -n "$old" ]] || old="$(date '+%Y%m%d_%H%M%S')_0_$RANDOM"
        archive="$logs/archive/run-$old.log.gz"
        if [[ -e "$archive" ]];then
            [[ -f "$archive" && ! -L "$archive" ]] && gzip -t -- "$archive" || return 1
            [[ $(gzip -dc -- "$archive" | sha256sum) == $(sha256sum <"$logs/current.log") ]] || return 1
        else
            temp=$(mktemp "$logs/archive/.run-log.XXXXXX") || return 1
            gzip -n -1 -c -- "$logs/current.log" >"$temp" && gzip -t -- "$temp" || { rm -f -- "$temp";return 1; }
            chmod "$permissions" "$temp" && mv -T -- "$temp" "$archive" || { rm -f -- "$temp";return 1; }
        fi
    fi
    pid="${USR_RUN_LOG_OWNER:?Caller process identity missing}"
    stamp=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}') || stamp=0
    [[ -n "$stamp" ]] || stamp=0
    id="$(date '+%Y%m%d_%H%M%S')_${pid}_$RANDOM"
    temp=$(mktemp "$logs/.run-log-meta.XXXXXX") || return 1
    printf '%s|%s|%s|%s\n' "$id" "$pid" "$stamp" "$current_boot" >"$temp" && chmod 600 "$temp" && mv -T -- "$temp" "$logs/.current-run" || { rm -f -- "$temp";return 1; }
    temp=$(mktemp "$logs/.run-log-current.XXXXXX") || return 1
    chmod "$permissions" "$temp" && mv -T -- "$temp" "$logs/current.log" || { rm -f -- "$temp";return 1; }
    usr_run_log_prune "$logs"
)

usr_run_log_start() {
    # Export only to the helper subshell, not to application workers.
    USR_RUN_LOG_OWNER="${BASHPID:-$$}" usr_run_log_begin "$1" || return $?
    USR_RUN_LOG_STARTED=true
}
# END PER-RUN LOGGING
# Startup timing, saved-state diagnostics and retry modes are configured below.
# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="host_startup_audit"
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

usr_scripts_verify_cron() {
    php /dev/stdin "$1" "$2" "${USER_SCRIPTS_NATIVE_HOOK_ROOT:-/usr/local/emhttp/plugins/user.scripts/cron}" <<'US_CRON_VERIFY'
<?php
try {
 [$catalogFile,$cronFile,$hooks]=array_slice($argv,1);$c=json_decode(file_get_contents($catalogFile),true,512,JSON_THROW_ON_ERROR);
 if(($c['valid']??false)!==true||!is_file($cronFile)||!is_readable($cronFile))throw new RuntimeException('Live scheduling evidence unavailable');
 function pathArg($s){$out='';$quote=null;$n=strlen($s);for($i=0;$i<$n;$i++){$ch=$s[$i];if($quote==="'"){if($ch==="'")$quote=null;else $out.=$ch;}elseif($quote==='"'){if($ch==='"')$quote=null;elseif($ch==='$'||$ch==='`')throw new RuntimeException('Expansion in launcher path refused');elseif($ch==='\\'&&$i+1<$n)$out.=$s[++$i];else $out.=$ch;}else{if($ch==="'"||$ch==='"')$quote=$ch;elseif($ch==='\\'&&$i+1<$n)$out.=$s[++$i];elseif(ctype_space($ch)||str_contains('$`;|&<>',$ch))throw new RuntimeException('Unexpected launcher arguments');else $out.=$ch;}}if($quote!==null)throw new RuntimeException('Unclosed launcher quoting');return $out;}
 function cronSignature($s){$s=trim(strtolower($s));$macros=['@hourly'=>'0 * * * *','@daily'=>'0 0 * * *','@midnight'=>'0 0 * * *','@weekly'=>'0 0 * * 0','@monthly'=>'0 0 1 * *','@yearly'=>'0 0 1 1 *','@annually'=>'0 0 1 1 *'];if($s==='@reboot')return 'reboot';$s=$macros[$s]??$s;$f=preg_split('/\s+/',$s);if(count($f)!==5)throw new RuntimeException('Unexpected cron field count');$names=[3=>['jan'=>1,'feb'=>2,'mar'=>3,'apr'=>4,'may'=>5,'jun'=>6,'jul'=>7,'aug'=>8,'sep'=>9,'oct'=>10,'nov'=>11,'dec'=>12],4=>['sun'=>0,'mon'=>1,'tue'=>2,'wed'=>3,'thu'=>4,'fri'=>5,'sat'=>6]];foreach($names as $i=>$map)$f[$i]=preg_replace_callback('/[a-z]+/',fn($m)=>isset($map[$m[0]])?(string)$map[$m[0]]:throw new RuntimeException('Unknown cron name'),$f[$i]);$result=[];foreach([[0,59],[0,23],[1,31],[1,12],[0,7]] as $i=>[$lo,$hi]){$values=[];foreach(explode(',',$f[$i]) as $piece){if(!preg_match('~^(\*|[0-9]+(?:-[0-9]+)?)(?:/([0-9]+))?$~D',$piece,$m))throw new RuntimeException('Invalid cron expression');$step=(int)($m[2]??1);if($step<1)throw new RuntimeException('Invalid cron step');if($m[1]==='*'){$a=$lo;$b=$hi;}elseif(str_contains($m[1],'-'))[$a,$b]=array_map('intval',explode('-',$m[1]));else{$a=(int)$m[1];$b=isset($m[2])?$hi:$a;}if($a<$lo||$b>$hi||$a>$b)throw new RuntimeException('Cron value out of range');for($v=$a;$v<=$b;$v+=$step)$values[$i===4&&$v===7?0:$v]=true;}ksort($values);$result[]=array_keys($values);}$result[]=[str_starts_with($f[2],'*'),str_starts_with($f[4],'*')];return json_encode($result);}
 $actual=[];$issues=[];
 foreach(explode("\n",file_get_contents($cronFile)) as $line){if(trim($line)===''||preg_match('/^\s*#/',$line)||!str_contains($line,'/user.scripts/startCustom.php'))continue;
  if(!preg_match('~^\s*(.*?)\s+/usr/local/emhttp/plugins/user\.scripts/startCustom\.php\s+(.+?)\s+>\s*/dev/null\s+2>&1\s*$~D',$line,$m)){$issues[]='Unrecognized User Scripts launcher line; no shell code executed';continue;}
  try{$path=pathArg($m[2]);$path=preg_replace('~^/usr/local/emhttp/plugins/user\.scripts/scripts/~','/boot/config/plugins/user.scripts/scripts/',$path);$actual[$path][]=cronSignature($m[1]);}catch(Throwable $e){$issues[]='Invalid live launcher timing/path: '.$e->getMessage();}
 }
 $wanted=[];
 foreach($c['jobs'] as $job){if(!$job['present']||!$job['enabled'])continue;
  if($job['frequency']==='custom'){$path=$job['path'];$wanted[$path]=true;$expected=cronSignature($job['event']?'@reboot':($job['cron']??''));if(!isset($actual[$path]))$issues[]=$job['name'].': active launcher missing';elseif(count($actual[$path])!==1)$issues[]=$job['name'].': duplicate live launchers';elseif($actual[$path][0]!==$expected)$issues[]=$job['name'].': live cron timing differs from schedule.json';}
  elseif(in_array($job['frequency'],['hourly','daily','weekly','monthly'],true)){if(!$job['cron'])$issues[]=$job['name'].': native dispatcher timing unavailable';$hook=$hooks.'/user.script.start.'.$job['frequency'].'.sh';if(!is_readable($hook)||!str_contains(file_get_contents($hook),'startSchedule.php'))$issues[]=$job['name'].': native dispatcher hook unavailable';}
 }
 foreach($actual as $path=>$times)if(!isset($wanted[$path]))$issues[]='Launcher has no installed enabled schedule: '.$path;
 echo json_encode(['schema'=>1,'valid'=>!$issues,'checkedAt'=>time(),'issues'=>array_values(array_unique($issues))],JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR);
 if($issues)exit(1);
}catch(Throwable $e){echo json_encode(['schema'=>1,'valid'=>false,'issues'=>[$e->getMessage()]]);exit(1);}
US_CRON_VERIFY
}
# END EMBEDDED USER SCRIPTS CATALOG
# BEGIN STARTUP MOUNT HELPERS
# Shared read-only native mount helpers.
HH_TIMEZONE="${HH_TIMEZONE:-Asia/Singapore}"
hh_mount_info() {
    local mount="$1" value fs options
    value=$(timeout --kill-after=1 4 findmnt -rn -M "$mount" -o FSTYPE,OPTIONS 9>&- 2>/dev/null) || value=''
    read -r fs options <<< "$value"
    if [[ -z "$fs" ]];then printf '{"mounted":false,"readOnly":false,"type":""}\n';return;fi
    jq -nc --arg fs "$fs" --arg options "$options" '{mounted:true,type:$fs,readOnly:($options|split(",")|index("ro")!=null)}'
}

hh_array_state() {
    awk -F= 'tolower($1)=="mdstate" {gsub(/[" \r]/,"",$2);print tolower($2);exit}' "${HH_VAR_INI:-/var/local/emhttp/var.ini}" 2>/dev/null
}

hh_expected_mounts() {
    printf '/boot\n'
    [[ "$(hh_array_state)" == started ]] || return 0
    # Native Unraid shareUser=e enables the /mnt/user FUSE share mount.
    if grep -Eq '^shareUser="?e"?[[:space:]]*$' "${HH_VAR_INI:-/var/local/emhttp/var.ini}" 2>/dev/null;then printf '/mnt/user\n';fi
    awk -F= '
      function emit(){if(slot ~ /^[A-Za-z0-9_.-]+$/ && (type=="Data" || type=="Cache") && fs!="" && (device!="" || identity!="" || assigned!="" || status=="DISK_DSBL" || status=="DISK_MISSING"))print "/mnt/"slot}
      /^\[/{emit();slot=$0;gsub(/[\[\]"\r]/,"",slot);type=fs=device=status=identity=assigned="";next}
      {v=$2;gsub(/["\r]/,"",v)} $1=="type"{type=v} $1=="fsType"{fs=v} $1=="device"{device=v} $1=="status"{status=v} $1=="id"{identity=v} $1=="idSb"{assigned=v} END{emit()}
    ' "${HH_DISKS_INI:-/var/local/emhttp/disks.ini}" 2>/dev/null
    if grep -Eqi '^DOCKER_ENABLED="?(yes|true|1)"?$' "${HH_DOCKER_CFG:-/boot/config/docker.cfg}" 2>/dev/null;then printf '/var/lib/docker\n';fi
}
# END STARTUP MOUNT HELPERS
# BEGIN APPDATA BACKUP DEFERRAL
# shellcheck shell=bash
# Shared, embedded runtime check for media monitor backup deferral.
# Return success only for a verified live producer or its bounded recovery grace.
# Invalid/stale ownership never suppresses monitoring; the Docker watchdog reports it.
appdata_backup_deferred() {
    local file="${DOCKER_MAINTENANCE_DIR:-/run/docker-service-maintenance}/backup-active.json"
    local now boot pid start phase actual
    APPDATA_BACKUP_REASON=''
    [[ -f "$file" && ! -L "$file" ]] || return 1
    [[ $(stat -c %u "$file" 2>/dev/null) == "$(id -u)" ]] || return 1
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id) || return 1
    jq -e --arg boot "$boot" --argjson now "$now" '
      .schema==1 and .producer=="backup_cache_appdata" and .boot==$boot and
      (.pid|type=="number" and .>0 and .==floor) and (.processStart|type=="string" and length>0) and
      (.startedAt|type=="number" and .>0 and .==floor) and .startedAt<=$now and
      (.expires|type=="number" and .>0 and .==floor) and .expires>$now and
      (if .phase=="active" then .expires==(.startedAt+86400)
       elif .phase=="grace" then (.finishedAt|type=="number" and .>0 and .==floor) and
         .finishedAt>=.startedAt and .finishedAt<=$now and .expires==(.finishedAt+120)
       else false end)' "$file" >/dev/null 2>&1 || return 1
    read -r pid start phase < <(jq -r '[.pid,.processStart,.phase]|@tsv' "$file")
    if [[ "$phase" == active ]];then
        kill -0 "$pid" 2>/dev/null || return 1
        actual=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}')
        [[ -n "$actual" && "$actual" == "$start" ]] || return 1
        APPDATA_BACKUP_REASON='Appdata backup active; checks, notifications and automated actions deferred'
    else
        APPDATA_BACKUP_REASON='Appdata backup recovery grace; checks, notifications and automated actions deferred'
    fi
}
# END APPDATA BACKUP DEFERRAL
set -uo pipefail
umask 077

# Decision deadline includes initial settling and probe time. Notification delivery
# has its own bounded timeout. These are settings, never persistent cron entries.
INITIAL_SETTLE_SECONDS="${INITIAL_SETTLE_SECONDS:-30}"
POLL_SECONDS="${POLL_SECONDS:-15}"
DECISION_SECONDS="${DECISION_SECONDS:-300}"
PROBE_SECONDS="${PROBE_SECONDS:-12}"
MAX_PROBE_WORKERS="${MAX_PROBE_WORKERS:-4}"
VAULT_MOUNT="${VAULT_MOUNT:-/mnt/vault}"
STATE_DIR="${STATE_DIR:-/mnt/vault/cloud/logs/script/host_startup_audit}"
RAM_DIR="${RAM_DIR:-/run/host_startup_audit}"
STATUS_DIR="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}"
SCRIPTS_ROOT="${SCRIPTS_ROOT:-/boot/config/plugins/user.scripts/scripts}"
SCHEDULE_FILE="${SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}"
AUTOSTART_FILE="${AUTOSTART_FILE:-/var/lib/docker/unraid-autostart}"
DOCKER_CONFIG="${DOCKER_CONFIG:-/boot/config/docker.cfg}"
VAR_INI="${VAR_INI:-/var/local/emhttp/var.ini}"
DISKS_INI="${DISKS_INI:-/var/local/emhttp/disks.ini}"
HOST_RECEIPT="${HOST_RECEIPT:-/run/host-health-receipt.json}"
RAM_BINDINGS="${RAM_BINDINGS:-/mnt/vault/cloud/logs/script/user_scripts_status/ram-log-bindings.json}"
NOTIFY_BIN="${NOTIFY_BIN:-/usr/local/emhttp/webGui/scripts/notify}"
SA_SCRIPT="${BASH_SOURCE[0]}"
BACKUP_DEFERRED=false
WORK='' CHILDREN=() PUBLISHED=false EXECUTION_STARTED=false START_EPOCH=0 MODE=run REPORT_ROOT='' START=0 DEADLINE=0 BOOT='' BOOT_EPOCH=0

sa_log() {
    local line;line=$(usr_ops_log_line "$1" startup "$2");printf '%s\n' "$line" >&2
    [[ "$MODE" == run && -n "$REPORT_ROOT" && "${USR_RUN_LOG_STARTED:-false}" == true ]] || return 0
    printf '%s\n' "$line" >>"$REPORT_ROOT/logs/current.log" || return 0
    usr_run_log_bound "$REPORT_ROOT/logs/current.log" 131072 || true
}
sa_row() {
    jq -nc --arg id "$1" --arg status "$2" --arg detail "$3" --arg source "${4:-direct-read-only}" \
      '{id:$id,status:$status,detail:$detail,source:$source}'
}
sa_limit() {
    local remaining=$((DEADLINE-SECONDS)) limit=$PROBE_SECONDS
    ((remaining>0)) || return 124
    ((limit<=remaining)) || limit=$remaining
    timeout --signal=TERM --kill-after=1 "$limit" "$@"
}
sa_safe_dir() {
    [[ "$1" == /*/* && ! -L "$1" && $(realpath -m "$1") == "$1" ]] || return 1
    mkdir -p -- "$1" && [[ $(stat -c %u "$1") == "$EUID" ]] && chmod 700 "$1"
}
sa_atomic() {
    local target="$1" tmp
    [[ ! -L "$target" ]] || return 1
    tmp=$(mktemp "${target%/*}/.startup.XXXXXX") || return 1
    if cat >"$tmp" && chmod 600 "$tmp" && mv -f -- "$tmp" "$target";then return 0;fi
    rm -f -- "$tmp";return 1
}
sa_cleanup() {
    local rc=$? pid
    trap - EXIT
    for pid in "${CHILDREN[@]}";do kill -TERM "$pid" 2>/dev/null || true;done
    for pid in "${CHILDREN[@]}";do wait "$pid" 2>/dev/null || true;done
    if [[ "$EXECUTION_STARTED" == true ]];then
      if [[ "$PUBLISHED" != true && -d "$WORK" ]];then
        [[ -f "$WORK/checks.json" ]] || printf '[]' >"$WORK/checks.json"
        sa_report INCOMPLETE && sa_store "$WORK/report.json" true || true
      fi
      usr_ops_execution_record finish "$START_EPOCH" "$$" "$rc" || true
    fi
    [[ -z "$WORK" ]] || rm -rf -- "$WORK"
}

sa_array() {
    local value
    value=$(php -r '
      $v=@parse_ini_file($argv[1]);$d=@parse_ini_file($argv[2],true);
      if(!is_array($v)||!is_array($d))exit(1);$bad=[];
      foreach($d as $n=>$disk){if(($disk["device"]??"")===""&&($disk["idSb"]??"")==="")continue;
        if(($disk["status"]??"")!=="DISK_OK")$bad[]=$n.":".($disk["status"]??"unknown");}
      echo json_encode(["state"=>$v["mdState"]??"unknown","assignedFaults"=>$bad]);' "$VAR_INI" "$DISKS_INI") || { sa_row array UNVERIFIED 'Native array/device inventory unavailable';return; }
    if [[ $(jq -r .state <<<"$value") != STARTED ]];then sa_row array PENDING "Array state=$(jq -r .state <<<"$value")"
    elif jq -e '.assignedFaults|length>0' <<<"$value" >/dev/null;then sa_row array FAILED "Assigned-device faults: $(jq -r '.assignedFaults|join(", ")' <<<"$value")"
    else sa_row array READY 'Array started; assigned native devices report DISK_OK. Unassigned slots excluded.';fi
}
# SECTION: Readiness collectors
# Check native state with bounded commands; no repairs are attempted.
sa_mounts() {
    local path info count=0 failed='' unknown=''
    while IFS= read -r path;do
      [[ "$path" == /* ]] || continue;count=$((count+1));info=$(hh_mount_info "$path")
      if ! jq -e '.mounted==true and .readOnly==false' <<<"$info" >/dev/null;then failed+=" $path";fi
    done < <(HH_VAR_INI="$VAR_INI" HH_DISKS_INI="$DISKS_INI" HH_DOCKER_CFG="$DOCKER_CONFIG" hh_expected_mounts | sort -u)
    if [[ -n "$failed" ]];then sa_row mounts FAILED "Required mounts absent/read-only:$failed"
    elif ((count==0));then sa_row mounts UNVERIFIED 'No native mount inventory returned'
    else sa_row mounts READY "$count native mounts present and writable; no media files scanned";fi
    while IFS= read -r path;do
      [[ -n "$path" ]] || continue
      info=$(findmnt -rn -T "$path" -o OPTIONS 2>/dev/null) || info=''
      if [[ ! -d "$path" || ! -r "$path" || ! -w "$path" || -z "$info" || ",$info," == *,ro,* ]];then unknown+=" $path";fi
    done < <(jq -r '.[].mounts[]?|select(.destination=="/config" and .type=="bind" and .rw==true)|.source' "$WORK/inventory.json" | sort -u)
    if [[ -n "$unknown" ]];then sa_row appdata-paths FAILED "Expected Docker config paths inaccessible/read-only:$unknown"
    else sa_row appdata-paths READY 'Discovered Docker config paths accessible; no application files changed';fi
    if [[ "$MODE" == run ]] && mountpoint -q "$VAULT_MOUNT" && [[ -d "$STATE_DIR" && -w "$STATE_DIR" ]];then
      local test;test=$(mktemp "$STATE_DIR/.readiness.XXXXXX") && printf startup >"$test" && rm -- "$test" && sa_row working-storage READY 'Audit state/log location passed a tiny write/remove check' || sa_row working-storage FAILED 'Audit state/log write check failed'
    elif [[ "$MODE" == check ]];then
      if mountpoint -q "$VAULT_MOUNT" && [[ -w "${STATE_DIR%/*}" ]];then sa_row working-storage READY 'Vault mounted; log parent writable (diagnostic makes no persistent writes)'
      else sa_row working-storage UNVERIFIED 'Vault or writable state/log parent unavailable';fi
    else sa_row working-storage FAILED 'Durable vault logging unavailable; report retained in RAM';fi
}
sa_host() {
    local file="$HOST_RECEIPT" source=scheduled-watchdog
    if ! sa_fresh "$file" 900;then
      file="$WORK/direct-host.json";source=on-demand-host-collector
      sa_limit bash "$SCRIPTS_ROOT/host_health_watchdog/script" --startup-observations >"$file" 2>/dev/null || { sa_row host-probes UNVERIFIED 'Host collector did not return within its bounded probe allowance';return; }
    fi
    if ! sa_fresh "$file" 900 || ! jq -e '.status=="COMPLETE" and (.observations|type)=="array"' "$file" >/dev/null;then sa_row host-probes UNVERIFIED 'Host evidence is stale, malformed or from another boot';return;fi
    jq -c --arg source "$source" '. as $receipt|.observations[]|select(.id!="monitor:daily-health" and .id!="monitor:external-observer" and .id!="monitor:mount-inventory" and (.id|startswith("mount:")|not))|
      {id:("host/"+.id),status:(if .severity=="ok" then "READY" elif (.severity=="warning" or .severity=="critical") then "FAILED" elif .severity=="deferred" then "INFO" else "UNVERIFIED" end),detail:(.title+": "+.detail),source:$source,observedAt:$receipt.observedAt}' "$file"
    jq -c '.health.storage.openXfsSources[]? | {id:("storage/xfs/"+.source),status:"FAILED",detail:("Retained XFS fault marker requires review: "+.action),source:"host-health-owner"}' "$file"

}
sa_fresh() {
    [[ -f "$1" && ! -L "$1" ]] || return 1
    jq -e --arg boot "$BOOT" --argjson bootAt "$BOOT_EPOCH" --argjson now "$(date +%s)" --argjson age "$2" \
      '.schema==1 and .bootId==$boot and .observedAt>=$bootAt and .observedAt>=$now-$age and .observedAt<=$now+30' "$1" >/dev/null 2>&1
}
sa_dns() {
    local file="$WORK/dns.json" role status extra
    if ! sa_limit bash "$SCRIPTS_ROOT/dns_redundancy_watchdog/script" --startup-probe >"$file" 2>/dev/null || ! sa_fresh "$file" 60;then
      sa_row dns UNVERIFIED 'Read-only DNS adapter unavailable/timed out; no resolver recovery attempted';return
    fi
    for role in primary fallback;do
      status=READY
      if [[ "$role" == primary && "$BACKUP_DEFERRED" == true ]];then status=DEFERRED
      elif ! jq -e --arg role "$role" '.[$role].ready==true' "$file" >/dev/null;then status=FAILED;fi
      extra='';[[ "$status" != DEFERRED ]] || extra='; verified appdata maintenance active'
      sa_row "dns/$role" "$status" "$(jq -r --arg role "$role" '.[$role]|"Resolver \(.server): UDP=\(.udp), TCP=\(.tcp), local=\(.local)"' "$file")$extra" dns-watchdog-read-only
    done
}
sa_ram() {
    local root path failures='' count=0
    if [[ -f "$WORK/docker-disabled" ]];then sa_row ram-logs INFO 'Docker disabled by native configuration; no Docker RAM-log binding readiness required';return;fi
    root=$(jq -r 'select(.schema==1 and .complete==true)|.root' "$RAM_BINDINGS" 2>/dev/null) || root=''
    if [[ "$root" != /mnt/* || "$root" == *'/../'* ]];then
      sa_row ram-logs UNVERIFIED 'RAM-log binding inventory unavailable; expected root cannot be confirmed';return
    fi
    if [[ $(findmnt -rn -M "$root" -o FSTYPE 2>/dev/null) != tmpfs ]];then
      sa_row ram-logs FAILED "Expected RAM-log tmpfs missing: $root";return
    fi
    while IFS= read -r path;do
      [[ -n "$path" ]] || continue;count=$((count+1));[[ -d "$path" && -w "$path" ]] || failures+=" $path"
    done < <(jq -r --arg root "$root" '.[].mounts[]?|select(.type=="bind" and (.source|startswith($root+"/")))|.source' "$WORK/inventory.json" | sort -u)
    if [[ -n "$failures" ]];then sa_row ram-logs FAILED "RAM-backed Docker log directories unavailable:$failures"
    else sa_row ram-logs READY "RAM tmpfs present; $count current Docker log bindings accessible. Retained archive checks remain with RAM watchdog.";fi
}
sa_scheduler() {
    local catalog="$WORK/catalog.json" count cron="$WORK/cron-verification.json"
    if ! sa_limit bash -c 'pgrep -x crond >/dev/null' || ! usr_scripts_catalog "$SCHEDULE_FILE" "$SCRIPTS_ROOT" >"$catalog";then
      sa_row scheduler FAILED 'crond or native User Scripts schedule inventory unavailable';return
    fi
    count=$(jq '[.jobs[]|select(.enabled and .present)]|length' "$catalog")
    if ! jq -e 'all(.jobs[];(.enabled|not) or .present)' "$catalog" >/dev/null;then sa_row scheduler FAILED 'Enabled schedule references an absent script; no schedule was modified'
    elif [[ ! -x /usr/local/emhttp/plugins/user.scripts/event/disks_mounted ]];then sa_row scheduler FAILED 'Native array-start scheduling hook is missing'
    elif ! usr_scripts_verify_cron "$catalog" /etc/cron.d/root >"$cron";then
      sa_row scheduler FAILED "Live cron differs from native schedule: $(jq -r '.issues|join("; ")' "$cron")"
    elif [[ -f /tmp/user.scripts/schedule.json ]] && ! cmp -s "$SCHEDULE_FILE" /tmp/user.scripts/schedule.json;then
      sa_row scheduler FAILED 'Native runtime schedule cache differs from saved schedule'
    else sa_row scheduler READY "$count enabled script schedules resolved; live cron timing and array-start hook verified. Future daily/weekly jobs were not forced.";fi
    if ! ip -4 route show default | grep -q ' dev ';then sa_row network FAILED 'No IPv4 default route'
    else sa_row network READY 'IPv4 default route present; interface/link observations collected by host adapter';fi
    if command -v ntpq >/dev/null;then
      if sa_limit ntpq -pn 2>/dev/null | grep -q '^\*';then sa_row clock READY 'NTP has a selected synchronization peer'
      else sa_row clock PENDING 'NTP synchronization not yet established';fi
    else sa_row clock UNVERIFIED 'NTP collector unavailable; clock synchronization not asserted';fi
}
sa_application() {
    local name="$1" file="$WORK/app-$1.json" state status detail
    if [[ "$BACKUP_DEFERRED" == true ]];then sa_row "docker/$name" DEFERRED 'Verified appdata backup/recovery grace active; application readiness deferred';return;fi
    if ! sa_limit bash "$SCRIPTS_ROOT/docker_service_watchdog/script" --startup-readiness "$name" >"$file" 2>/dev/null ||
       ! jq -e --arg n "$name" '.schema==1 and .name==$n and (.ready|type)=="boolean"' "$file" >/dev/null 2>&1;then
      sa_row "docker/$name" UNVERIFIED 'Read-only application probe unavailable/timed out';return
    fi
    state=$(jq -r '.classification' "$file");detail=$(jq -r .detail "$file");status=UNVERIFIED
    if jq -e '.ready==true' "$file" >/dev/null;then status=READY
    else case "$state" in maintenance) status=DEFERRED;; unavailable|unhealthy) status=FAILED;; starting|transport|http|failed) status=PENDING;; esac;fi
    sa_row "docker/$name" "$status" "$detail" "$(jq -r .source "$file")"
}
sa_inventory() {
    local -a ids=();local policy="$WORK/policy.json"
    rm -f "$WORK/docker-disabled"
    if grep -Eqi '^DOCKER_ENABLED="?(no|false|0)"?[[:space:]]*$' "$DOCKER_CONFIG";then
      touch "$WORK/docker-disabled";printf '[]' >"$WORK/inventory.json";printf '[]' >"$WORK/expected.json"
      sa_row docker-daemon INFO 'Docker disabled by native Unraid configuration; no containers required' >"$WORK/inventory-error.jsonl"
      return
    fi
    if ! command -v docker >/dev/null;then
      sa_row docker-daemon UNVERIFIED 'Docker command unavailable; daemon health not asserted' >"$WORK/inventory-error.jsonl"
      printf '[]' >"$WORK/inventory.json";printf '[]' >"$WORK/expected.json";return
    fi
    sa_limit docker info --format '{{.ServerVersion}}' >/dev/null 2>&1 || { sa_row docker-daemon FAILED 'Docker daemon unavailable' >"$WORK/inventory-error.jsonl";printf '[]' >"$WORK/inventory.json";printf '[]' >"$WORK/expected.json";return; }
    sa_row docker-daemon READY 'Docker daemon responded; expected installed applications discovered separately' >"$WORK/inventory-error.jsonl"
    sa_limit bash "$SCRIPTS_ROOT/docker_service_watchdog/script" --startup-policy >"$policy" 2>/dev/null || return 1
    mapfile -t ids < <(sa_limit docker container ls -aq);((${#ids[@]}<=256)) || return 1
    if ((${#ids[@]}));then
      sa_limit docker inspect "${ids[@]}" | jq '[.[]|{name:(.Name|ltrimstr("/")),id:.Id,startedAt:.State.StartedAt,state:{status:.State.Status,health:(.State.Health.Status//"none"),running:.State.Running},mounts:[.Mounts[]?|{type:.Type,source:.Source,destination:.Destination,rw:.RW}]}]' >"$WORK/inventory.json" || return 1
    else printf '[]' >"$WORK/inventory.json";fi
    [[ -r "$AUTOSTART_FILE" ]] || return 1
    jq -n --slurpfile inventory "$WORK/inventory.json" --slurpfile policy "$policy" --rawfile auto "$AUTOSTART_FILE" '
      $policy[0] as $p | ($auto|split("\n")|map(gsub("^\\s+|\\s+$";"")|split(" ")[0])) as $a |
      [$inventory[0][].name as $name | select(($p.disabled|index($name))==null) |
       select(($a|index($name))!=null or any($p.profiles[]; .name==$name and .expected=="always") or any($p.aliases[];. as $alias|$alias[1]==$name and any($p.profiles[];.name==$alias[0] and .expected=="always")))|$name]|unique' >"$WORK/expected.json"
}
sa_launch() {
    local key="$1"
    (
      local worker='' remaining=$((DEADLINE-SECONDS)) limit worker_rc=1 probe_started=0
      limit=$(sd_allowance "probe/$key" "$PROBE_SECONDS" 4 "$PROBE_SECONDS")
      trap '[[ -z "$worker" ]] || kill -TERM -- "-$worker" 2>/dev/null; [[ -z "$worker" ]] || wait "$worker" 2>/dev/null;exit 143' TERM INT HUP
      ((limit<=remaining)) || limit=$remaining
      if ((limit>0));then
        setsid timeout --signal=TERM --kill-after=1 "$limit" bash "$SA_SCRIPT" --worker "$WORK" "$key" "$BOOT" "$BOOT_EPOCH" "$BACKUP_DEFERRED" "$MODE" \
          >"$WORK/$key.jsonl" 2>"$WORK/$key.stderr" &
        worker=$!;probe_started=$(date +%s)
        worker_rc=0;wait "$worker" || worker_rc=$?;worker=''
      fi
      if ! [[ -s "$WORK/$key.jsonl" ]] || ! jq -se 'all(.[];(.id|type)=="string" and (.status|IN("READY","INFO","FAILED","PENDING","DEFERRED","UNVERIFIED")))' "$WORK/$key.jsonl" >/dev/null 2>&1;then
        sa_row "$key" UNVERIFIED 'Collector returned no valid bounded result' >"$WORK/$key.jsonl"
      fi
      if ((worker_rc==0)) && jq -se 'length>0 and all(.[];.status|IN("READY","INFO"))' "$WORK/$key.jsonl" >/dev/null;then sd_record_timing "probe/$key" "$(( $(date +%s)-probe_started ))" 0 || true;fi
    ) &
    CHILDREN+=("$!")
    if ((${#CHILDREN[@]}>=MAX_PROBE_WORKERS));then wait "${CHILDREN[0]}" || true;CHILDREN=("${CHILDREN[@]:1}");fi
}

# Each fixed worker is an isolated Bash process under timeout; all of its probe
# children share the bounded worker group. No arbitrary function is dispatched.
sa_round() {
    local name pid
    MAX_PROBE_WORKERS=$(sd_pressure_workers "${SA_PROBE_WORKER_CEILING:-$MAX_PROBE_WORKERS}")
    [[ ! -f "$WORK/checks.json" ]] || mv "$WORK/checks.json" "$WORK/previous-checks.json"
    rm -f "$WORK/"*.jsonl
    BACKUP_DEFERRED=false;appdata_backup_deferred && BACKUP_DEFERRED=true
    export BACKUP_DEFERRED
    if ! sa_inventory;then
      printf '[]' >"$WORK/inventory.json";printf '[]' >"$WORK/expected.json"
      sa_row inventory UNVERIFIED 'Docker policy/inventory incomplete; no expected-app conclusions drawn' >"$WORK/inventory-error.jsonl"
    fi
    sa_launch array sa_array
    sa_launch mounts sa_mounts
    sa_launch host sa_host
    sa_launch dns sa_dns
    sa_launch ram sa_ram
    sa_launch scheduler sa_scheduler
    while IFS= read -r name;do
      [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || continue
      sa_launch "service-$name" sa_application "$name"
    done < <(jq -r '.[]' "$WORK/expected.json")
    for pid in "${CHILDREN[@]}";do wait "$pid" || true;done;CHILDREN=()
    jq -sc '.' "$WORK/"*.jsonl >"$WORK/checks.json"
    # An unavailable refresh cannot clear a fault observed during this audit.
    if [[ -f "$WORK/previous-checks.json" ]];then
      jq --slurpfile previous "$WORK/previous-checks.json" '($previous[0]|map({key:.id,value:.})|from_entries) as $old |
        map(if .status=="UNVERIFIED" and $old[.id].status=="FAILED" then $old[.id]+{detail:($old[.id].detail+"; latest refresh unverified") } else . end)' \
        "$WORK/checks.json" >"$WORK/checks.next" && mv "$WORK/checks.next" "$WORK/checks.json"
    fi
}
# SECTION: Boot outcome
# Summarise readiness, incomplete evidence and any required intervention.
sa_report() {
    local forced="${1:-}" now
    now=$(date +%s)
    jq -n --slurpfile checks "$WORK/checks.json" --arg forced "$forced" --arg boot "$BOOT" --arg version "$SCRIPT_VERSION" --argjson now "$now" --argjson duration "$((SECONDS-START))" '
      $checks[0] as $c | (if $forced!="" then $forced elif any($c[];.status=="FAILED") then "ATTENTION" elif any($c[];.status|IN("PENDING","DEFERRED","UNVERIFIED")) then "INCOMPLETE" else "READY" end) as $status |
      {schema:1,name:"host_startup_audit",scriptVersion:$version,bootId:$boot,epoch:$now,observedAt:$now,duration_seconds:$duration,status:$status,
       summary:("Startup readiness: "+$status),checks:$c,counts:($c|group_by(.status)|map({key:.[0].status,value:length})|from_entries),
       notification:{status:"pending",lastAttemptAt:0},scope:"Post-array readiness only; no SMART tests, media scan, backup/restore, repair, update or restart. Historical scheduled job findings and VPN-egress verification excluded; existing watchdogs retain ownership."}' >"$WORK/report.json"
}
sa_body() {
    TZ=Asia/Singapore jq -r '
      "Status: "+.status+"\nSummary: Hubble startup readiness\n\n"+
      "Ready: "+((.counts.READY//0)|tostring)+" | Needs attention: "+((.counts.FAILED//0)|tostring)+" | Pending/deferred: "+(((.counts.PENDING//0)+(.counts.DEFERRED//0))|tostring)+" | Unverified: "+((.counts.UNVERIFIED//0)|tostring)+" | Informational: "+((.counts.INFO//0)|tostring)+"\n\n"+
      ([.checks[]|select(.status|IN("FAILED","PENDING","DEFERRED","UNVERIFIED"))]|group_by([.status,.detail])|sort_by(if .[0].status=="FAILED" then 0 elif .[0].status=="UNVERIFIED" then 1 else 2 end)|
       map("- "+(map(.id|ltrimstr("docker/"))|join(", "))+" — "+.[0].status+" ("+(length|tostring)+")\n  Finding: "+.[0].detail)|join("\n\n")),
      "\nAction taken: Startup readiness checked; recovery remains owned by the existing watchdogs.",
      (if .status=="READY" then "Result: Startup checks passed; no intervention indicated." else "Next step: Review the failed/unverified checks above; pending/deferred checks retain their stated prerequisites." end),
      "\nCoverage: "+(.checks|length|tostring)+" checks in "+(.duration_seconds|tostring)+" seconds; observed "+(.observedAt|strflocaltime("%Y-%m-%d %H:%M:%S %Z"))+". Startup readiness is not a full media/backup integrity test."' "$1"
}

sa_store() {
    local file="$1" archive="${2:-false}" fd
    # RAM is authoritative for this boot, including when a pool is missing or a
    # backup holds the state-export lock. Never create directories on an absent pool.
    if [[ "$archive" == true && -f "$RAM_DIR/report-latest.json" ]];then
      cp -p "$RAM_DIR/report-latest.json" "$RAM_DIR/report-previous.json" || return 1
    fi
    sa_atomic "$RAM_DIR/report-latest.json" <"$file" || return 1
    mountpoint -q "$VAULT_MOUNT" || return 0
    exec {fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 0
    if ! flock -s -n "$fd";then exec {fd}>&-;return 0;fi
    if usr_ops_storage_prepare "$STATE_DIR" && sa_safe_dir "$STATE_DIR" && sa_safe_dir "$STATUS_DIR";then
      [[ ! -L "$STATE_DIR/receipts/report-latest.json" && ! -L "$STATE_DIR/receipts/report-previous.json" ]] || { exec {fd}>&-;return 1; }
      if [[ -f "$STATE_DIR/receipts/report-latest.json" ]] && ! jq -e --arg boot "$BOOT" '.bootId==$boot' "$STATE_DIR/receipts/report-latest.json" >/dev/null;then
        cp -p "$STATE_DIR/receipts/report-latest.json" "$STATE_DIR/receipts/report-previous.json" || { exec {fd}>&-;return 1; }
      fi
      sa_atomic "$STATE_DIR/receipts/report-latest.json" <"$RAM_DIR/report-latest.json" || { exec {fd}>&-;return 1; }
      jq --arg log "$STATE_DIR/logs/host-startup-audit.log" 'del(.checks)+{log:$log}' "$RAM_DIR/report-latest.json" | sa_atomic "$STATUS_DIR/host_startup_audit.json" || { exec {fd}>&-;return 1; }
    fi
    exec {fd}>&-
}

sa_deliver() {
    local file="$RAM_DIR/report-latest.json" now body importance=normal tmp
    [[ -f "$file" ]] || return 0
    jq -e --arg boot "$BOOT" '.bootId==$boot and .notification.status=="pending"' "$file" >/dev/null || return 0
    now=$(date +%s)
    ((now-$(jq -r '.notification.lastAttemptAt//0' "$file")>=240)) || return 0
    body=$(sa_body "$file");[[ $(jq -r .status "$file") == READY ]] || importance=warning
    tmp="$RAM_DIR/.delivery.$$"
    jq --argjson now "$now" '.notification.lastAttemptAt=$now' "$file" >"$tmp";sa_store "$tmp" || return 1
    if usr_ops_notify "$NOTIFY_BIN" -e 'Unraid Status' -s 'Host Startup Audit' -d "$(jq -r .summary "$file")" -i "$importance" -m "$body" >/dev/null 2>&1;then
      jq --argjson now "$now" '.notification.status="accepted"|.notification.acceptedAt=$now' "$tmp" >"$tmp.accepted"
      sa_store "$tmp.accepted" || return 1
      rm -f "$tmp" "$tmp.accepted";return 0
    fi
    rm -f "$tmp";sa_log WARNING 'Startup notification remains pending; host watchdog will retry without repeating checks';return 1
}
# SECTION: Run orchestration
# Check this boot once, with bounded rounds and maintenance awareness.
main() {
    local arg="${1:-}" n fingerprint previous='' stable=0 status gap
    if [[ "$arg" == --worker ]];then
      [[ $# == 7 && "$2" == /tmp/host-startup-audit.* && ! -L "$2" && -d "$2" && $(stat -c %u "$2") == "$EUID" && $(realpath -e "$2") == "$2" ]] || return 2
      WORK="$2";BOOT="$4";BOOT_EPOCH="$5";BACKUP_DEFERRED="$6";MODE="$7"
      [[ "$BOOT_EPOCH" =~ ^[0-9]+$ && "$BOOT" == "$(cat /proc/sys/kernel/random/boot_id)" && "$MODE" =~ ^(run|check)$ ]] || return 2
      DEADLINE=$((SECONDS+PROBE_SECONDS))
      case "$3" in array) sa_array;;mounts) sa_mounts;;host) sa_host;;dns) sa_dns;;ram) sa_ram;;scheduler) sa_scheduler;;service-*)
        [[ "${3#service-}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 2;sa_application "${3#service-}";;*) return 2;;esac
      return
    fi
    case "$arg" in
      --help|-h) printf '%s\n' 'Usage: bash script [--check|--status|--retry-notification|--version]' 'Default: first-array-start audit, 30s settling, 15s polls, two stable observations, 300s decision deadline; one grouped email per boot and two retained reports.' '--check: one immediate read-only observation, JSON stdout; no mail, persistent writes or boot marker. Exit 0 READY, 1 ATTENTION, 2 INCOMPLETE.' '--status: print latest retained report. --retry-notification: retry pending current-boot delivery only; no probes.';return;;
      ''|--check|--status|--retry-notification) [[ $# -le 1 ]] || return 2;;*) return 2;;
    esac
    if [[ "$arg" == --status ]];then
      if [[ -f "$RAM_DIR/report-latest.json" ]];then sa_body "$RAM_DIR/report-latest.json";else sa_body "$STATE_DIR/receipts/report-latest.json";fi;return
    fi
    for n in bash jq php timeout flock findmnt mountpoint realpath stat ip pgrep setsid;do command -v "$n" >/dev/null || { printf 'Missing startup capability: %s\n' "$n" >&2;return 2; };done
    for n in "$INITIAL_SETTLE_SECONDS" "$POLL_SECONDS" "$DECISION_SECONDS" "$PROBE_SECONDS" "$MAX_PROBE_WORKERS";do [[ "$n" =~ ^(0|[1-9][0-9]{0,3})$ ]] || return 2;done
    ((POLL_SECONDS>=1 && DECISION_SECONDS>=30 && DECISION_SECONDS<=300 && PROBE_SECONDS>=1 && PROBE_SECONDS<=20 && MAX_PROBE_WORKERS>=1 && MAX_PROBE_WORKERS<=8 && INITIAL_SETTLE_SECONDS<DECISION_SECONDS)) || return 2
    SA_PROBE_WORKER_CEILING=$MAX_PROBE_WORKERS
    START=$SECONDS;DEADLINE=$((START+DECISION_SECONDS));BOOT=$(cat /proc/sys/kernel/random/boot_id);BOOT_EPOCH=$(awk '/^btime /{print $2}' /proc/stat)
    if [[ "$arg" == --check ]];then MODE=check
    else
      sa_safe_dir "$RAM_DIR" || return 1
      exec 9>"$RAM_DIR/audit.lock";flock -n 9 || return 0
      REPORT_ROOT="$RAM_DIR"
      if mountpoint -q "$VAULT_MOUNT" && usr_ops_storage_prepare "$STATE_DIR" && sa_safe_dir "$STATE_DIR";then REPORT_ROOT="$STATE_DIR";fi
      if [[ ! -f "$RAM_DIR/report-latest.json" && -f "$STATE_DIR/receipts/report-latest.json" ]] && jq -e --arg boot "$BOOT" '.bootId==$boot' "$STATE_DIR/receipts/report-latest.json" >/dev/null;then
        sa_atomic "$RAM_DIR/report-latest.json" <"$STATE_DIR/receipts/report-latest.json" || return 1
      fi
      if [[ "$arg" == --retry-notification ]];then
        if [[ -f "$RAM_DIR/report-latest.json" ]] && jq -e --arg boot "$BOOT" '.bootId==$boot' "$RAM_DIR/report-latest.json" >/dev/null;then
          if mountpoint -q "$VAULT_MOUNT" && ! cmp -s "$RAM_DIR/report-latest.json" "$STATE_DIR/receipts/report-latest.json";then sa_store "$RAM_DIR/report-latest.json" || true;fi
          sa_deliver
        fi
        return
      fi
      if [[ -f "$RAM_DIR/report-latest.json" ]] && jq -e --arg boot "$BOOT" '.bootId==$boot' "$RAM_DIR/report-latest.json" >/dev/null;then sa_deliver;return;fi
    fi
    [[ "$MODE" != run ]] || usr_run_log_start "$REPORT_ROOT" || return 1
    WORK=$(mktemp -d /tmp/host-startup-audit.XXXXXX) || return 1
    trap sa_cleanup EXIT
    trap 'sa_log WARNING "Startup audit interrupted; no final readiness asserted";exit 130' INT TERM HUP
    if [[ "$MODE" == run ]];then
      START_EPOCH=$(date +%s);EXECUTION_STARTED=true
      usr_ops_execution_record start "$START_EPOCH" "$$" || sa_log WARNING 'Execution receipt unavailable; checks continue'
    fi
    if [[ "$MODE" == run ]];then sa_log INFO 'Startup readiness audit started; read-only collection, 300s maximum decision allowance';sleep "$INITIAL_SETTLE_SECONDS";fi
    while :;do
      sa_round
      sa_report
      status=$(jq -r .status "$WORK/report.json")
      if [[ "$MODE" == check ]];then cat "$WORK/report.json";case "$status" in READY) return 0;;ATTENTION) return 1;;*) return 2;;esac;fi
      fingerprint=$(jq -nc --slurpfile checks "$WORK/checks.json" --slurpfile inventory "$WORK/inventory.json" --slurpfile expected "$WORK/expected.json" \
        '{checks:($checks[0]|map({id,status})|sort_by(.id)),instances:([$inventory[0][]|. as $c|select($expected[0]|index($c.name))|{name,id,startedAt}]|sort_by(.name))}')
      if [[ "$fingerprint" == "$previous" ]];then stable=$((stable+1));else stable=1;fi
      previous="$fingerprint"
      # Unsupported probes are explicit terminal gaps. They cannot become READY
      # by waiting; known failure/startup/maintenance conditions keep polling.
      if ((stable>=2)) && ! jq -e 'any(.[];.status|IN("FAILED","PENDING","DEFERRED"))' "$WORK/checks.json" >/dev/null;then break;fi
      ((SECONDS<DEADLINE)) || break
      gap=$POLL_SECONDS;((gap<=DEADLINE-SECONDS)) || gap=$((DEADLINE-SECONDS));((gap>0)) || break
      sleep "$gap"
    done
    sa_store "$WORK/report.json" true || { sa_log ERROR 'Final report could not be retained';return 1; }
    [[ "$status" != READY ]] || sd_record_timing startup "$((SECONDS-START))" 0 || true
    PUBLISHED=true
    sa_log INFO "$(jq -r '.summary+"; conditions="+(.checks|length|tostring)+"; duration="+(.duration_seconds|tostring)+"s"' "$WORK/report.json")"
    sa_deliver || true
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]];then main "$@";fi

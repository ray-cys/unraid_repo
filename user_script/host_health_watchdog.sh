#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="1.20.0"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'host_health_watchdog.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Monitor fast-changing host conditions and actionable syslog events.
# WORKFLOW: Collect critical host probes; drain syslog within a load aware budget; share current
#   findings and bounded peer freshness with the daily monitor.
# SAFETY LIMITS: Unknown or stale evidence cannot confirm recovery; deduplicate events and
#   respect native ignore rules and maintenance.
# COORDINATION: Combine current probes with host_health_monitor evidence; provide external
#   status and startup readiness to companion checks.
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

sd_freshness() {
    local role="$1" fallback="$2" grace="$3" ceiling="$4" evidence interval allowance
    evidence=$(usr_scripts_schedule_evidence "$role") || evidence='{}'
    interval=$(jq -r 'if .verified==true and .event!=true then .intervalSeconds//0 else 0 end' <<<"$evidence")
    if [[ "$interval" =~ ^[1-9][0-9]*$ ]];then
        allowance=$(sd_allowance total "$grace" 1 "$ceiling" "$role") || allowance=$grace
        ((interval+allowance<ceiling)) && printf '%s\n' "$((interval+allowance))" || printf '%s\n' "$ceiling"
    else printf '%s\n' "$fallback";fi
}

sd_pressure_workers() {
    local maximum="$1" load cores available total
    cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1);read -r load _ </proc/loadavg || load=0
    read -r available total < <(awk '/^MemAvailable:/{a=$2}/^MemTotal:/{t=$2}END{print a+0,t+0}' /proc/meminfo)
    if awk -v l="$load" -v c="$cores" -v a="$available" -v t="$total" 'BEGIN{exit !(l>c*.85 || (t>0&&a/t<.15))}';then printf '%s\n' "$((maximum>1?maximum/2:1))";else printf '%s\n' "$maximum";fi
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
# Read-only native User Scripts timing.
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

usr_scripts_schedule_evidence() {
    local role="$1" file="${USER_SCRIPTS_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}" tmp window
    tmp=$(mktemp /tmp/user-script-schedule.XXXXXX) || return 1
    if usr_scripts_catalog "$file" "${USER_SCRIPTS_PHYSICAL_ROOT:-$(dirname "$file")/scripts}" >"$tmp";then
        window=$(usr_scripts_due_window "$tmp" "$role" "$(date +%s)" 0 288000) || window='{}'
        jq -c --arg role "$role" --argjson window "$window" '[.jobs[]|select((.role==$role or .name==$role) and .present and .enabled)] |
          if length==1 then .[0]|{verified:true,cron,frequency,event,timezone:"Asia/Singapore",intervalSeconds:(if ($window.lastDue|type)=="number" and ($window.cutoff|type)=="number" then $window.lastDue-$window.cutoff else null end)} else {verified:false,reason:"Enabled schedule missing or ambiguous"} end' "$tmp"
    else printf '{"verified":false,"reason":"Native schedule inventory unavailable"}\n';fi
    rm -f -- "$tmp"
}
# Purpose: Frequent syslog, CPU/disk temperature, memory, mount, capacity,
# LAN and monitoring-freshness checks with grouped actionable notifications.
# Native Unraid temperature readings do not poll SMART or wake sleeping disks.
# Missing evidence cannot clear an incident; recovery needs healthy confirmation.
# The daily monitor owns SMART, endurance, disk tests and scrub verification.
# Host lifecycle state is RAM-first and mirrored to the vault; syslog incident
# history and review markers retain their existing durable storage and policies.
# Bounded chronological syslog processing resumes from its cursor. A separate
# critical-tail check protects urgent events when an ordinary backlog remains.
# --health-status reads the coordinated receipt. --help lists supported read-only
# status and incident-review commands. Scheduling remains in Unraid User Scripts.

# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="host_health_watchdog"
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

usr_ops_incident_publish() (
    local root="${USR_INFRA_ROOT:-/run/user-script-incidents}" fd temp old='{}' now boot roots
    [[ "${HH_PREPARED:-0}" == 1 && ! -L "$root" ]] || return 0
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id) || return 0
    roots=$(jq -nc --argjson obs "$HH_OBSERVATIONS" --argjson state "$HH_STATE" '$obs|map(. as $o|select(.id|startswith("mount:"))|select(.severity=="critical" and ($state.conditions[.id].active//false))|{id,path:(.id|sub("^mount:";"")),notifiedAt:(if ($state.conditions[.id].pending//"")=="" then ($state.conditions[.id].notifiedAt//0) else 0 end)})') || return 0
    mkdir -m 700 -p "$root" || return 0
    [[ ! -L "$root/state.json" ]] || return 0
    exec {fd}>"$root/state.lock";flock -w 1 "$fd" || return 0
    [[ ! -f "$root/state.json" ]] || old=$(cat "$root/state.json")
    temp=$(mktemp "$root/.incident.XXXXXX") || return 0
    jq -nc --arg boot "$boot" --argjson roots "$roots" --argjson old "$old" --argjson now "$now" '{schema:1,owner:"host_health_watchdog",boot:$boot,observedAt:$now,expiresAt:($now+600),roots:$roots,related:(if $old.boot==$boot then ($old.related//[]) else [] end)}' >"$temp" && chmod 600 "$temp" && mv "$temp" "$root/state.json" || { rm -f "$temp";return 0; }
)

usr_ops_incident_context() {
    USR_SHARED_ATTACHED=false
    local file="${USR_INFRA_ROOT:-/run/user-script-incidents}/state.json" context
    [[ "${HH_PREPARED:-0}" == 1 && -f "$file" && ! -L "$file" ]] || return 0
    context=$(jq -r '.roots as $roots|[.related[]?|select(.pending==true)|select(.root as $id|any($roots[];.id==$id))|.script]|unique|if length>0 then "Related workflows blocked by this confirmed mount incident: "+join(", ")+". No corrective action was forced; owners retry after the mount returns." else "" end' "$file") || return 0
    [[ -n "$context" ]] || return 0
    HH_PENDING_BODY+="${HH_PENDING_BODY:+$'\n\n'}$context";HH_PENDING_IMPORTANCE=alert;USR_SHARED_ATTACHED=true
}

usr_ops_incident_ack() (
    [[ "${USR_SHARED_ATTACHED:-false}" == true ]] || return 0
    local root="${USR_INFRA_ROOT:-/run/user-script-incidents}" tmp fd
    [[ ! -L "$root/state.json" ]] || return 0
    exec {fd}>"$root/state.lock";flock -w 1 "$fd" || return 0
    tmp=$(mktemp "$root/.ack.XXXXXX") || return 0
    jq '.roots as $roots|.related|=map(if .pending==true and (.root as $id|any($roots[];.id==$id)) then .pending=false else . end)' "$root/state.json" >"$tmp" && mv "$tmp" "$root/state.json" || rm -f "$tmp"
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
set -uo pipefail


###############################################################################
# CONFIGURATION
###############################################################################

# ---------------------------------------------------------------------------
# Syslog
# ---------------------------------------------------------------------------

SYSLOG_FILE="/var/log/syslog"

# Keywords are matched case-insensitively using extended regular expressions.
#
# "fail" intentionally also matches:
#
#   fail
#   failed
#   failure
#
ERROR_REGEX="GPU HANG|GPU.*wedged|(i915|xe|drm).*(reset|stopped heartbeat|timed out)|corrupt|error|fail|tainted|out of memory|oom-kill|invoked oom-killer|killed process|blocked for more than|soft lockup|hard lockup|NETDEV WATCHDOG|transmit queue.*timed out|reset adapter|resetting (chip|adapter)"
STORAGE_MATCH_REGEX='XFS.*(shutdown|shut down|shutting down)'
# Use the deployed User Scripts directory, not the generated execution copy.
XFS_INCIDENT_FILE="/boot/config/plugins/user.scripts/scripts/host_health_watchdog/xfs_faults.tsv"
# Event deduplication; repeats after this interval are reminders, not new faults.
# Silence is not proof of recovery from an OOM or hardware fault.
INCIDENT_REMINDER_SECONDS=86400
INCIDENT_RETENTION_SECONDS=604800
INCIDENT_MAX_ENTRIES=2000


# ---------------------------------------------------------------------------
# Ignore patterns
# ---------------------------------------------------------------------------

# Known benign or unwanted syslog messages.
#
# Each entry is an extended regular expression.
#
LOG_IGNORED_LINES=false
IGNORE_REGEX=(
    # -----------------------------------------------------------------------
    # CIFS / SMB benign messages
    # -----------------------------------------------------------------------

    '^.*kernel:[[:space:]]+CIFS:[[:space:]]+VFS:[[:space:]].*error[[:space:]]+-9[[:space:]]+on[[:space:]]+ioctl[[:space:]]+to[[:space:]]+get[[:space:]]+interface[[:space:]]+list.*$'

    '^.*smbd[^:]*:[[:space:]]+sys_path_to_bdev\(\)[[:space:]]+failed[[:space:]]+for[[:space:]]+path[[:space:]]+\[.*\]!.*$'


    # -----------------------------------------------------------------------
    # SSH benign disconnects
    # -----------------------------------------------------------------------

    '^.*sshd[^:]*:[[:space:]]+Read[[:space:]]+error[[:space:]]+from[[:space:]]+remote[[:space:]]+host[[:space:]].*[[:space:]]+port[[:space:]].*:[[:space:]].*$'


    # -----------------------------------------------------------------------
    # Nginx / Unraid WebGUI benign messages
    # -----------------------------------------------------------------------

    # Missing Ace editor mode-log.js asset.
    '^.*nginx[^:]*:.*ace/mode-log\.js"?[[:space:]]+failed[[:space:]].*[[:space:]]+while[[:space:]]+sending[[:space:]]+to[[:space:]]+client.*$'

    # Temporary unavailable Unix socket/upstream.
    '^.*nginx[^:]*:.*connect\(\)[[:space:]]+to[[:space:]]+unix:[^[:space:]]+[[:space:]]+failed[[:space:]].*[[:space:]]+while[[:space:]]+connecting[[:space:]]+to[[:space:]]+upstream.*$'

    # Browser requests for optional Apple/favicon assets not present in WebGUI.
    '^.*nginx[^:]*:.*open\(\)[[:space:]]+"[^"]*/(apple-touch-icon(-precomposed)?(-[0-9]+x[0-9]+)?\.png|favicon\.ico)"[[:space:]]+failed[[:space:]]+\(2:[[:space:]]+No[[:space:]]+such[[:space:]]+file[[:space:]]+or[[:space:]]+directory\)[[:space:]]+while[[:space:]]+sending[[:space:]]+to[[:space:]]+client.*$'

    # Browser requests for optional Nginx asset not present in WebGUI.
    '^.*nginx[^:]*:.*open\(\)[[:space:]]+"[^"]*/plugins/prometheus_node_exporter/images/prometheus_node_exporter\.png"[[:space:]]+failed[[:space:]]+\(2:[[:space:]]+No[[:space:]]+such[[:space:]]+file[[:space:]]+or[[:space:]]+directory\)[[:space:]]+while[[:space:]]+sending[[:space:]]+to[[:space:]]+client.*$'
)


# ---------------------------------------------------------------------------
# Initial scan / rotation recovery
# ---------------------------------------------------------------------------

# Number of recent lines to inspect when no previous state exists.
#
STARTUP_LOOKBACK_LINES=100

# Number of rotated syslog generations to inspect when recovering a cursor
# after log rotation.
#
# Example files:
#
#   /var/log/syslog.1
#   /var/log/syslog.1.gz
#   /var/log/syslog.2.gz
#
ROTATION_SCAN_DEPTH=5


# ---------------------------------------------------------------------------
# Notification
# ---------------------------------------------------------------------------

NOTIFY_BIN="/usr/local/emhttp/webGui/scripts/notify"
NOTIFY_SUBJECT="Host Health Watchdog"

# Maximum number of matching syslog lines included in one notification.
#
# All matches are still counted, but very large bursts will not create an
# excessively large Unraid notification.
#
MAX_NOTIFY_LINES=20
SYSLOG_BATCH_MAX_LINES=500
SYSLOG_BATCH_MAX_BYTES=1048576
SYSLOG_FILTER_BUDGET_SECONDS=30
NVME_KERNEL_PREFIX='^([A-Z][a-z]{2}[[:space:]]+[0-9]+[[:space:]]+[0-9:]+|[0-9]{4}-[^[:space:]]+)[[:space:]]+[^[:space:]]+[[:space:]]+kernel:[[:space:]]+nvme[[:space:]]+(nvme[0-9]+):'
NVME_URGENT='controller is down|device not ready.*(timeout|abort)|reset.*(failed|failure)|disabling device|removing after probe failure|timeout.*reset controller'
NVME_TRANSIENT='timeout|timed out|resetting controller|reset controller'
NVME_WINDOW_SECONDS=1200
CRITICAL_REGEX="GPU HANG|GPU.*wedged|(i915|xe|drm).*(wedged|reset.*failed|reset.*failure|unrecoverable)|out of memory|oom-kill|killed process|kernel panic|BUG:|soft lockup|hard lockup|blocked for more than|corrupt|I/O error|input/output error|read-only file system|XFS.*(shutdown|error)|BTRFS.*(error|critical)|EXT4-fs error|Syslog coverage error|${NVME_KERNEL_PREFIX}.*(${NVME_URGENT})"
# Observed incidents are dynamic; detection/ignore rules are never auto-edited.
# JSON is bounded to 2,000 incidents / 90 days; repeats use observations, not
# an invented count of distinct kernel events. A quiet log does not prove repair.


# ---------------------------------------------------------------------------
# /var/log utilization
# ---------------------------------------------------------------------------

# Send one alert when /var/log reaches this percentage.
#
SYSLOG_USAGE_ALERT_PERCENT=90

# Clear the alert latch only when usage falls to or below this percentage.
#
# The gap between ALERT and RECOVER prevents repeated notifications when usage
# fluctuates around the alert threshold.
#
SYSLOG_USAGE_RECOVER_PERCENT=85

# Number of largest /var/log entries to include in a usage alert.
#
SYSLOG_USAGE_TOP_ENTRIES=10


# ---------------------------------------------------------------------------
# Runtime state
# ---------------------------------------------------------------------------

STATE_DIR="/tmp/host_health_watchdog_state"

CURSOR_FILE="${STATE_DIR}/cursor"
USAGE_ALERT_FILE="${STATE_DIR}/usage_alerted"


# ---------------------------------------------------------------------------
# Lock
# ---------------------------------------------------------------------------

LOCK_FILE="/tmp/host_health_watchdog.lock"


###############################################################################
# RUNTIME STATE
#
# Internal values below this point should not normally be modified.
###############################################################################

CURRENT_FILE_ID=""
CURRENT_LINE_COUNT=0
CURRENT_LAST_LINE_HASH=""

SAVED_FILE_ID=""
SAVED_LINE_COUNT=0
SAVED_LAST_LINE_HASH=""

TEMP_FILES=()


###############################################################################
# LOCKING
###############################################################################

###############################################################################
# GENERIC HELPERS
###############################################################################

log() {
    local category="$1"
    local level="$2"
    shift 2

    usr_ops_log_line "$level" "$category" "$*"
}


ensure_dir() {
    local path="$1"

    if [ -d "$path" ]; then
        return 0
    fi

    mkdir -p -- "$path"
}


notify_unraid() {
    local importance="$1"
    local description="$2"
    local message="$3"

    local host_attached=0 peer_context
    peer_context=$(hc_notification_context "$(date +%s)") || peer_context="Coverage: daily disk evidence unavailable; check its last completion."
    if [[ "${HH_PREPARED:-0}" == 1 && -n "${HH_PENDING_BODY:-}" ]];then
        message+=${message:+$'\n\n'}"$HH_PENDING_BODY"
        host_attached=1
        case "$HH_PENDING_IMPORTANCE" in alert) importance=alert;; warning) [[ "$importance" == alert ]] || importance=warning;;esac
    fi
    [[ -z "$peer_context" ]] || message+=$'\n\n'"$peer_context"
    message="HOST HEALTH WATCHDOG"$'\n\n'"$message"
    if [ ! -x "$NOTIFY_BIN" ]; then
        log "NOTIFY" "ERROR" \
            "Unraid notification helper unavailable: $NOTIFY_BIN"

        return 1
    fi

    if ! usr_ops_notify "$NOTIFY_BIN" \
        -i "$importance" \
        -b \
        -s "$NOTIFY_SUBJECT" \
        -d "$description" \
        -m "$message"
    then
        log "NOTIFY" "ERROR" \
            "Failed to send Unraid notification"

        return 1
    fi

    if ((host_attached));then hh_delivered || return 1;fi
    return 0
}


cleanup_temp_files() {
    local file=""

    for file in "${TEMP_FILES[@]}"; do
        [ -n "$file" ] || continue

        rm -f -- "$file" 2>/dev/null || true
    done
}


###############################################################################
# HASH / FILE HELPERS
###############################################################################

hash_text() {
    sha256sum |
        awk '{print $1}'
}


get_file_id() {
    local file="$1"

    stat \
        -Lc '%d:%i' \
        "$file" \
        2>/dev/null
}


get_plain_line_count() {
    local file="$1"

    wc -l <"$file" 2>/dev/null |
        tr -d '[:space:]'
}




read_log_from_line() {
    local file="$1"
    local start_line="$2"

    if [[ "$file" == *.gz ]]; then
        gzip -cd -- "$file" |
            tail -n +"$start_line"
    else
        tail -n +"$start_line" "$file"
    fi
}


read_log_line() {
    local file="$1"
    local line_number="$2"

    if [[ "$file" == *.gz ]]; then
        gzip -cd -- "$file" |
            sed -n "${line_number}p"
    else
        sed -n "${line_number}p" "$file"
    fi
}


hash_log_line() {
    local file="$1"
    local line_number="$2"
    local line=""

    if [ "$line_number" -le 0 ]; then
        printf '\n'
        return 0
    fi

    line="$(
        read_log_line \
            "$file" \
            "$line_number" \
            2>/dev/null ||
            true
    )"

    if [ -z "$line" ]; then
        printf '\n'
        return 0
    fi

    printf '%s' "$line" |
        hash_text
}


###############################################################################
# CURSOR STATE
###############################################################################

load_cursor() {
    SAVED_FILE_ID=""
    SAVED_LINE_COUNT=0
    SAVED_LAST_LINE_HASH=""

    if [ ! -f "$CURSOR_FILE" ]; then
        return 1
    fi

    IFS='|' read -r \
        SAVED_FILE_ID \
        SAVED_LINE_COUNT \
        SAVED_LAST_LINE_HASH \
        <"$CURSOR_FILE"

    if [ -z "$SAVED_FILE_ID" ] ||
       ! [[ "$SAVED_LINE_COUNT" =~ ^[0-9]+$ ]]
    then
        SAVED_FILE_ID=""
        SAVED_LINE_COUNT=0
        SAVED_LAST_LINE_HASH=""

        return 1
    fi

    return 0
}


capture_current_syslog_state() {
    CURRENT_FILE_ID="$(
        get_file_id "$SYSLOG_FILE"
    )"

    CURRENT_LINE_COUNT="$(
        get_plain_line_count "$SYSLOG_FILE"
    )"

    if ! [[ "$CURRENT_LINE_COUNT" =~ ^[0-9]+$ ]]; then
        CURRENT_LINE_COUNT=0
    fi

    if [ "$CURRENT_LINE_COUNT" -gt 0 ]; then
        CURRENT_LAST_LINE_HASH="$(
            hash_log_line \
                "$SYSLOG_FILE" \
                "$CURRENT_LINE_COUNT"
        )"
    else
        CURRENT_LAST_LINE_HASH=""
    fi

    if [ -z "$CURRENT_FILE_ID" ]; then
        return 1
    fi

    return 0
}


write_cursor() {
    local tmp_file=""

    tmp_file="${CURSOR_FILE}.tmp"

    if ! printf '%s|%s|%s\n' \
        "$CURRENT_FILE_ID" \
        "$CURRENT_LINE_COUNT" \
        "$CURRENT_LAST_LINE_HASH" \
        >"$tmp_file"
    then
        log "STATE" "ERROR" \
            "Unable to write temporary cursor file"

        return 1
    fi

    if ! mv -f -- "$tmp_file" "$CURSOR_FILE"; then
        log "STATE" "ERROR" \
            "Unable to promote cursor file"

        rm -f -- "$tmp_file" 2>/dev/null || true

        return 1
    fi

    return 0
}


###############################################################################
# SYSLOG ROTATION HELPERS
###############################################################################

get_rotated_syslog() {
    local generation="$1"

    local plain="${SYSLOG_FILE}.${generation}"
    local compressed="${plain}.gz"

    if [ -f "$plain" ]; then
        printf '%s\n' "$plain"
        return 0
    fi

    if [ -f "$compressed" ]; then
        printf '%s\n' "$compressed"
        return 0
    fi

    return 1
}


find_previous_cursor_log() {
    local generation=0
    local file=""
    local candidate_hash=""

    if [ "$SAVED_LINE_COUNT" -le 0 ] ||
       [ -z "$SAVED_LAST_LINE_HASH" ]
    then
        return 1
    fi

    for ((generation = 1; generation <= ROTATION_SCAN_DEPTH; generation++)); do
        file="$(
            get_rotated_syslog "$generation" ||
            true
        )"

        [ -n "$file" ] || continue

        candidate_hash="$(
            hash_log_line \
                "$file" \
                "$SAVED_LINE_COUNT"
        )"

        if [ -n "$candidate_hash" ] &&
           [ "$candidate_hash" = "$SAVED_LAST_LINE_HASH" ]
        then
            printf '%s|%s\n' \
                "$generation" \
                "$file"

            return 0
        fi
    done

    return 1
}


###############################################################################
# BUILD NEW SYSLOG CHUNK
###############################################################################

# Read bounded chronological slices. The cursor always names the last consumed
# source/line, including rotated files; unread bytes are never acknowledged.
syslog_append_segment() {
    local source="$1" start="$2" output="$3" remain_lines remain_bytes meta="$STATE_DIR/slice.meta" slice="$STATE_DIR/slice.data" rc=0 count full source_id
    source_id=$(get_file_id "$source") || return 1
    remain_lines=$((SYSLOG_BATCH_MAX_LINES-$(wc -l <"$output")))
    remain_bytes=$((SYSLOG_BATCH_MAX_BYTES-$(stat -c %s "$output")))
    ((remain_lines>0 && remain_bytes>0)) || { SYSLOG_BACKLOG=true;return 10; }
    # A partial final line is not acknowledged; the captured newline boundary
    # also prevents concurrent writers advancing this batch beyond its snapshot.
    if [[ "$source" == "$SYSLOG_FILE" && ${SYSLOG_CAPTURED_ACTIVE_LINES:-} =~ ^[0-9]+$ ]];then
        local captured_remaining=$((SYSLOG_CAPTURED_ACTIVE_LINES-start+1))
        ((captured_remaining>0)) || return 0
        ((remain_lines<=captured_remaining)) || remain_lines=$captured_remaining
    fi
    read_log_from_line "$source" "$start" | awk -v lines="$remain_lines" -v bytes="$remain_bytes" -v meta="$meta" '
      NR>lines || used+length($0)+1>bytes {full=1;exit} {print;used+=length($0)+1;n++}
      END{print n+0,full+0 >meta}' >"$slice"
    local -a codes=("${PIPESTATUS[@]}")
    ((codes[1]==0 && (codes[0]==0 || codes[0]==141))) || return 1
    [[ $(get_file_id "$source") == "$source_id" ]] || { log SYSLOG WARNING "Syslog rotated during bounded read; cursor retained for retry";return 1; }
    IFS=' ' read -r count full <"$meta"
    if ((count==0 && full==1));then
        notify_unraid alert 'Syslog processing requires attention' "A syslog record exceeds the $SYSLOG_BATCH_MAX_BYTES-byte batch limit. Cursor retained; inspect $source at line $start. No log was deleted or acknowledged." || true
        return 1
    fi
    if ((count>0));then
        printf '%s\t%s\t%s\t%s\t%s\n' "$(( $(wc -l <"$output")+1 ))" "$count" "$start" "$source" "$source_id" >>"$STATE_DIR/slice-map.tsv" || return 1
        cat "$slice" >>"$output" || return 1
        CURRENT_FILE_ID="$source_id"
        CURRENT_LINE_COUNT=$((start+count-1))
        CURRENT_LAST_LINE_HASH=$(hash_log_line "$slice" "$count") || return 1
    fi
    ((full==0)) || { SYSLOG_BACKLOG=true;return 10; }
}

syslog_cursor_after_processed() {
    local processed="$1" first count start source source_id found=false
    while IFS=$'\t' read -r first count start source source_id;do
        ((processed>=first)) || break
        local consumed=$((processed-first+1));((consumed<=count)) || consumed=$count
        CURRENT_FILE_ID="$source_id"
        CURRENT_LINE_COUNT=$((start+consumed-1))
        CURRENT_LAST_LINE_HASH=$(hash_log_line "$SYSLOG_CURRENT_CHUNK" "$((first+consumed-1))") || return 1
        found=true
    done <"$STATE_DIR/slice-map.tsv"
    [[ "$found" == true ]] || { CURRENT_FILE_ID="$SAVED_FILE_ID";CURRENT_LINE_COUNT="$SAVED_LINE_COUNT";CURRENT_LAST_LINE_HASH="$SAVED_LAST_LINE_HASH"; }
}

build_new_syslog_chunk() {
    local output="$1" active_id="$CURRENT_FILE_ID" active_count="$CURRENT_LINE_COUNT" previous generation file start=1 rc
    SYSLOG_CURRENT_CHUNK="$output"
    SYSLOG_CAPTURED_ACTIVE_LINES="$active_count"
    : >"$output";: >"$STATE_DIR/slice-map.tsv";SYSLOG_BACKLOG=false
    if ! load_cursor;then
        start=$((active_count-STARTUP_LOOKBACK_LINES+1));((start>0)) || start=1
        rc=0;syslog_append_segment "$SYSLOG_FILE" "$start" "$output" || rc=$?;((rc==0 || rc==10));return
    fi
    if [[ "$SAVED_FILE_ID" == "$active_id" ]] && ((SAVED_LINE_COUNT<=active_count)) && { ((SAVED_LINE_COUNT==0)) || [[ $(hash_log_line "$SYSLOG_FILE" "$SAVED_LINE_COUNT") == "$SAVED_LAST_LINE_HASH" ]]; };then
        rc=0;syslog_append_segment "$SYSLOG_FILE" "$((SAVED_LINE_COUNT+1))" "$output" || rc=$?;((rc==0 || rc==10));return
    fi
    previous=$(find_previous_cursor_log || true)
    if [[ -n "$previous" ]];then
        IFS='|' read -r generation file <<<"$previous"
        rc=0;syslog_append_segment "$file" "$((SAVED_LINE_COUNT+1))" "$output" || rc=$?
        ((rc!=10)) || return 0;((rc==0)) || return 1
        for ((generation--;generation>=1;generation--));do
            file=$(get_rotated_syslog "$generation" || true)
            if [[ -z "$file" ]];then printf 'Syslog coverage error: missing rotated generation %s.\n' "$generation" >>"$output";continue;fi
            rc=0;syslog_append_segment "$file" 1 "$output" || rc=$?;((rc!=10)) || return 0;((rc==0)) || return 1
        done
        rc=0;syslog_append_segment "$SYSLOG_FILE" 1 "$output" || rc=$?;((rc==0 || rc==10));return
    fi
    printf '%s\n' 'Syslog coverage error: previous cursor was rewritten/unavailable; bounded lookback follows.' >>"$output"
    start=$((active_count-STARTUP_LOOKBACK_LINES+1));((start>0)) || start=1
    rc=0;syslog_append_segment "$SYSLOG_FILE" "$start" "$output" || rc=$?;((rc==0 || rc==10))
}

syslog_incident_severity() {
    if grep -Eiq "($CRITICAL_REGEX|$STORAGE_MATCH_REGEX)" <<<"$1";then printf CRITICAL;else printf WARNING;fi
}

commit_incident_delivery() {
    local bounded="$STATE_DIR/incidents.bounded" target="$STATE_DIR/incidents.tsv"
    awk -F '\t' '{seen[$1]=$2} END {for (key in seen) print key "\t" seen[key]}' "$INCIDENT_NEXT" |
        LC_ALL=C sort -k2,2n -k1,1 | tail -n "$INCIDENT_MAX_ENTRIES" >"$bounded" || return 1
    if cmp -s "$bounded" "$target"; then rm -f -- "$bounded"
    else mv -f -- "$bounded" "$target" || return 1;fi
    rm -f -- "$INCIDENT_NEXT"
}

syslog_record_incidents() {
    local rows="$STATE_DIR/incident-observations.jsonl" root="$STATE_DIR" target temp now
    [[ -s "$rows" ]] || return 0
    if mountpoint -q "${SYSLOG_VAULT_MOUNT:-/mnt/vault}";then root="${SYSLOG_INCIDENT_ROOT:-/mnt/vault/cloud/logs/script/host_health_watchdog}";fi
    [[ ! -L "$root" && $(realpath -m "$root") == "$root" ]] || return 1
    if [[ "$root" == "$STATE_DIR" ]];then mkdir -p "$root" || return 1;target="$root/incidents.json";else usr_ops_storage_prepare "$root" || return 1;target="$root/state/incidents.json";fi
    [[ ! -L "$target" ]] || return 1
    [[ -f "$target" ]] || printf '{"schema":1,"incidents":{}}' >"$target"
    jq -e '.schema==1 and (.incidents|type)=="object"' "$target" >/dev/null || return 1
    # Merge a RAM spool after the vault returns. Remove it only after the
    # persistent atomic commit, so an interrupted migration retains evidence.
    local spool="$STATE_DIR/incidents.json" merge="$STATE_DIR/incidents.merge.json"
    if [[ "$target" != "$spool" && -f "$spool" && ! -L "$spool" ]];then
        jq -e '.schema==1 and (.incidents|type)=="object"' "$spool" >/dev/null || return 1
        jq -s '.[0] as $a | .[1] as $b | $a | .incidents=($a.incidents as $x | reduce ($b.incidents|to_entries[]) as $e ($x; .[$e.key]=(
          if .[$e.key]==null then $e.value else .[$e.key] as $old |
          (if $old.lastSeen>$e.value.lastSeen then $old else $e.value end)+
          {firstSeen:([$old.firstSeen,$e.value.firstSeen]|min),observations:([$old.observations,$e.value.observations]|max)} end)))' "$target" "$spool" >"$merge" || return 1
    else cp "$target" "$merge" || return 1;fi
    temp=$(mktemp "$root/.incidents.XXXXXX") || return 1;now=$(date +%s)
    jq --slurpfile rows "$rows" --argjson now "$now" --argjson max "$INCIDENT_MAX_ENTRIES" '
      reduce $rows[] as $r (.;del(.incidents[$r.id].disposition,.incidents[$r.id].status,.incidents[$r.id].reclassifiedAt,.incidents[$r.id].reason)|.incidents[$r.id]=((.incidents[$r.id] // {firstSeen:$r.at,observations:0})+
        {lastSeen:$r.at,severity:$r.severity,example:$r.example,source:"Unraid syslog",observations:((.incidents[$r.id].observations // 0)+1),requiresAttention:($r.severity=="CRITICAL")})) |
      .updatedAt=$now|.incidents|=with_entries(select(.value.lastSeen>=$now-90*86400)) |
      .incidents|=(to_entries|sort_by(.value.lastSeen)|reverse|.[:$max]|from_entries)' "$merge" >"$temp" && chmod 600 "$temp" && mv "$temp" "$target" || return 1
    if [[ "$target" != "$spool" ]];then rm -f -- "$spool";fi
    rm -f -- "$merge"
}

# Independent bounded tail check prevents a large ordinary backlog delaying
# attention for a current kernel/storage/OOM event. It never advances the cursor.
syslog_critical_tail() {
    [[ "${SYSLOG_BACKLOG:-false}" == true ]] || return 0
    local chunk="$STATE_DIR/critical-tail.chunk" matches="$STATE_DIR/critical-tail.matches"
    tail -n 2000 -- "$SYSLOG_FILE"|grep -Ei "($CRITICAL_REGEX|$STORAGE_MATCH_REGEX)"|tail -n "$MAX_NOTIFY_LINES" -- - >"$chunk" || true
    [[ -s "$chunk" ]] || return 0
    filter_matching_errors "$chunk" "$matches" || return 1
    [[ -s "$matches" ]] || return 0
    if notify_unraid alert 'Critical Unraid syslog events require attention' "Critical kernel/storage/system events detected beyond the chronological scan slice. No automatic repair, log deletion or service restart was attempted.
$(cat "$matches")
Incident JSON: ${SYSLOG_INCIDENT_ROOT:-/mnt/vault/cloud/logs/script/host_health_watchdog}/incidents.json
Repeated identical incidents retain the normal daily reminder limit; unread normal backlog is preserved.";then
        commit_incident_delivery || return 1
    else return 1;fi
}


###############################################################################
# ERROR FILTERING
###############################################################################

syslog_fcp_explicitly_ignored() {
    # Trust only FCP's own logger format and terminal ignore marker. Other
    # applications saying "ignored" are not automatically suppressed.
    local pattern='^([A-Z][a-z]{2}[[:space:]]+[0-9]{1,2}[[:space:]]+[0-9:]+|[0-9]{4}-[^[:space:]]+)[[:space:]]+[^[:space:]]+[[:space:]]+(root|logger)(\[[0-9]+\])?:[[:space:]]+Fix Common Problems:.*[[:space:]]+\*\*[[:space:]]+Ignored[[:space:]]*$'
    [[ "$1" =~ $pattern ]]
}

syslog_expected_ramlogs_mount() {
    [[ "$1" == *'Fix Common Problems: Error: Invalid folder ramlogs contained within /mnt ** Ignored' ]] || return 1
    mountpoint -q /mnt/ramlogs && [[ $(findmnt -n -o FSTYPE --mountpoint /mnt/ramlogs 2>/dev/null) == tmpfs ]]
}

syslog_missing_cleanup_preview() {
    # Unraid Browse can request a thumbnail after the cleanup artifact vanished.
    # Require matching open/GET paths AND the same Browse directory. No broad
    # nginx/ENOENT ignore; permissions, I/O and critical events stay visible.
    local line="$1" path parent encoded
    local pattern='nginx[^:]*:.*open\(\)[[:space:]]+"/usr/local/emhttp(/mnt/[^/"[:space:]]+/appdata/metafusion/quarantine/cleanup/[a-f0-9]{32}\.(jpg|jpeg|png|webp))"[[:space:]]+failed[[:space:]]+\(2:[[:space:]]+No[[:space:]]+such[[:space:]]+file[[:space:]]+or[[:space:]]+directory\)[[:space:]]+while[[:space:]]+sending[[:space:]]+to[[:space:]]+client,'
    [[ "$line" =~ $pattern ]] || return 1
    path="${BASH_REMATCH[1]}";parent="${path%/*}";encoded="${parent//\//%2F}"
    local request='request:[[:space:]]+"GET[[:space:]]+([^"[:space:]]+)[[:space:]]+HTTP/(1\.[01]|2(\.0)?|3(\.0)?)"'
    [[ "$line" =~ $request && "${BASH_REMATCH[1]}" == "$path" ]] || return 1
    local referrer='referrer:[[:space:]]+"https?://[^/"[:space:]]+/Main/Browse\?dir='
    [[ "$line" =~ $referrer ]] || return 1
    [[ "${line,,}" == *'/main/browse?dir='"${encoded,,}"'"'* ]] || return 1
    [[ "$(syslog_incident_severity "$line")" != CRITICAL ]]
}

syslog_reconcile_expected_incidents() {
    # Preserve the original observation; classify proven managed infrastructure,
    # never infer recovery merely because new lines stopped appearing.
    local root target rows="$STATE_DIR/expected-incident-ids.jsonl" id example next now disposition reason
    : >"$rows"
    for root in "$STATE_DIR" "${SYSLOG_INCIDENT_ROOT:-/mnt/vault/cloud/logs/script/host_health_watchdog}";do
        [[ -d "$root" && ! -L "$root" ]] || continue
        if [[ "$root" == "$STATE_DIR" ]];then target="$root/incidents.json";else target="$root/state/incidents.json";fi
        [[ -f "$target" && ! -L "$target" ]] || continue
        jq -e '.schema==1 and (.incidents|type)=="object"' "$target" >/dev/null || return 1
        : >"$rows"
        while IFS=$'\t' read -r id example;do
            disposition='';reason=''
            if syslog_fcp_explicitly_ignored "$example";then
                disposition='ignored-by-fcp';reason='Fix Common Problems explicitly marked this ordinary event ignored; original observation retained'
            elif syslog_expected_ramlogs_mount "$example";then
                disposition='expected-managed-mount';reason='Exact ignored FCP warning refers to the confirmed /mnt/ramlogs tmpfs mount; original observation retained'
            elif syslog_missing_cleanup_preview "$example";then
                disposition='ignored-browser-preview';reason='Missing MetaFusion cleanup image requested by the matching Unraid Browse page; alert suppressed, original observation retained; no filesystem recovery asserted'
            fi
            [[ -z "$disposition" ]] || jq -nc --arg id "$id" --arg disposition "$disposition" --arg reason "$reason" '{id:$id,disposition:$disposition,reason:$reason}' >>"$rows"
        done < <(jq -r '.incidents|to_entries[]|select(.value.severity!="CRITICAL" and .value.disposition!="ignored-by-fcp" and .value.disposition!="expected-managed-mount" and .value.disposition!="ignored-browser-preview")|[.key,.value.example]|@tsv' "$target")
        [[ -s "$rows" ]] || continue
        now=$(date +%s);next=$(mktemp "$root/.incidents-reclassified.XXXXXX") || return 1
        jq --slurpfile ids "$rows" --argjson now "$now" '
          reduce $ids[] as $row (.;.incidents[$row.id].disposition=$row.disposition|
            .incidents[$row.id].status="INFORMATIONAL"|.incidents[$row.id].requiresAttention=false|
            .incidents[$row.id].reclassifiedAt=$now|.incidents[$row.id].reason=$row.reason)' "$target" >"$next" && chmod 600 "$next" && mv "$next" "$target" || return 1
        log SYSLOG INFO 'Reclassified ignored FCP, verified infrastructure and matching browser-preview warnings; original incidents retained; critical incidents unchanged.'
    done
}

is_ignored_line() {
    local line="$1"
    local regex=""
    syslog_fcp_explicitly_ignored "$line" && return 0
    syslog_expected_ramlogs_mount "$line" && return 0
    syslog_missing_cleanup_preview "$line" && return 0

    for regex in "${IGNORE_REGEX[@]}"; do
        if printf '%s\n' "$line" |
            grep -Eq "$regex"
        then
            return 0
        fi
    done

    return 1
}


xfs_fault_source() {
    local prefix='^[^ ]+ +([0-9]+ [0-9:]+ +)?[^ ]+ +kernel: +XFS +\(([[:alnum:]_.-]+)\):'
    [[ "$1" =~ $prefix ]] || return 1
    local source="${BASH_REMATCH[2]}"
    case "${1,,}" in
        *corrupt*|*shutdown*|*"shut down"*|*"shutting down"*) printf '%s\n' "$source" ;;
        *) return 1 ;;
    esac
}

xfs_incident_state() {
    local operation="$1" source="${2:-}" now="${3:-}" temp
    local parent="${XFS_INCIDENT_FILE%/*}"
    [[ -d "$parent" && ! -L "$parent" && -O "$parent" ]] || return 1
    # Unraid boot storage is usually FAT and cannot enforce POSIX write bits.
    # Do not read or replace symlinks (including the ledger itself).
    [[ ! -L "$XFS_INCIDENT_FILE" ]] || return 1
    if [[ -e "$XFS_INCIDENT_FILE" ]]; then
        [[ -f "$XFS_INCIDENT_FILE" && -O "$XFS_INCIDENT_FILE" ]] || return 1
    fi
    if [[ "$operation" == list ]]; then
        if [[ -f "$XFS_INCIDENT_FILE" ]]; then cat -- "$XFS_INCIDENT_FILE"; fi
        return
    fi
    [[ "$source" =~ ^[[:alnum:]_.-]+$ ]] || return 2
    case "$operation" in
        open)
            if [[ -f "$XFS_INCIDENT_FILE" ]] &&
               awk -F '\t' -v source="$source" '$1==source { found=1 } END { exit !found }' "$XFS_INCIDENT_FILE"; then
                return 0
            fi ;;
        ack) [[ -f "$XFS_INCIDENT_FILE" ]] || return 0 ;;
        *) return 2 ;;
    esac
    temp=$(mktemp "$parent/.xfs_faults.XXXXXX") || return 1
    TEMP_FILES+=("$temp")
    if [[ -f "$XFS_INCIDENT_FILE" ]]; then
        awk -F '\t' -v source="$source" '$1!=source' "$XFS_INCIDENT_FILE" >"$temp" || return 1
    fi
    if [[ "$operation" == open ]]; then
        printf '%s\t%s\n' "$source" "$now" >>"$temp" || return 1
    fi
    mv -f -- "$temp" "$XFS_INCIDENT_FILE"
}

filter_matching_errors() {
    local chunk_file="$1"
    local match_file="$2"

    local line="" scrubbed key now previous xfs_source xfs_opened severity raw_number
    local nvme event prefix count
    local -A nvme_lines=() nvme_severity=()
    local deadline=$(( $(date +%s)+SYSLOG_FILTER_BUDGET_SECONDS ))
    : >"$STATE_DIR/incident-observations.jsonl"
    now=$(date +%s)
    INCIDENT_NEXT="${STATE_DIR}/incidents.pending"
    local history="${STATE_DIR}/incidents.tsv"
    : >"$INCIDENT_NEXT"
    if [ -f "$history" ]; then
        awk -F '\t' -v cutoff="$((now-INCIDENT_RETENTION_SECONDS))" -v recent="$((now-NVME_WINDOW_SECONDS))" \
            '$2>=(index($1,"nvme-seen:")==1 ? recent : cutoff)' "$history" |
            tail -n "$INCIDENT_MAX_ENTRIES" >"$INCIDENT_NEXT" || return 1
    fi
    : >"$match_file"

    while IFS= read -r line; do
        raw_number=${line%%:*};line=${line#*:}
        if (( $(date +%s)>=deadline ));then SYSLOG_BACKLOG=true;if [[ "$chunk_file" == "${SYSLOG_CURRENT_CHUNK:-}" ]];then syslog_cursor_after_processed "$((raw_number-1))" || return 1;fi;break;fi
        [ -n "$line" ] || continue

        # Remove only explicit zero-valued counters, then re-evaluate. An OOM
        # on a line also containing failures=0 must still alert.
        scrubbed=$(printf '%s\n' "$line" | sed -E 's/(errors?|failures?|failed)[=:][[:space:]]*0([^0-9]|$)/ /gI')
        xfs_source=$(xfs_fault_source "$line") || xfs_source=""
        nvme=''
        severity=$(syslog_incident_severity "$scrubbed")
        if [[ "$line" =~ $NVME_KERNEL_PREFIX ]] &&
           [[ "${line,,}" =~ ($NVME_TRANSIENT|$NVME_URGENT) ]]; then
            nvme="${line#*kernel:}"; nvme="${nvme#*nvme }"; nvme="${nvme%%:*}"
            [[ "$nvme" =~ ^nvme[0-9]+$ ]] || continue
            key="nvme:$nvme"
            if [[ "$severity" != CRITICAL ]]; then
                prefix="nvme-seen:$nvme:"
                event="$prefix$(printf '%s' "$line" | hash_text)" || return 1
                if ! awk -F '\t' -v key="$event" '$1==key{found=1} END{exit !found}' "$INCIDENT_NEXT"; then
                    printf '%s\t%s\n' "$event" "$now" >>"$INCIDENT_NEXT" || return 1
                fi
                count=$(awk -F '\t' -v p="$prefix" 'index($1,p)==1{n++} END{print n+0}' "$INCIDENT_NEXT")
                ((count>=2)) || continue
            fi
        elif [[ -n "$xfs_source" ]]; then
            xfs_incident_state open "$xfs_source" "$now" || return 1
            # Group corruption/shutdown lines for the same XFS source.
            xfs_opened=$(awk -F '\t' -v source="$xfs_source" '$1==source {print $2; exit}' "$XFS_INCIDENT_FILE") || return 1
            [[ "$xfs_opened" =~ ^[1-9][0-9]{0,11}$ ]] || return 1
            key="xfs:$xfs_source:$xfs_opened"
        else
            printf '%s\n' "$scrubbed" | grep -Eiq "($ERROR_REGEX|$CRITICAL_REGEX)" || continue
            # Daily health owns link-instability trends, but not actual I/O failures.
            if [[ "$line" =~ kernel:[[:space:]]+ata[0-9]+ ]] &&
               [[ "${line,,}" =~ hard\ resetting\ link|link\ is\ slow\ to\ respond|exception\ emask ]] &&
               [[ ! "${line,,}" =~ i/o\ error|read\ error|write\ error|failed\ command ]]; then
                continue
            fi
            key=""
        fi
        if [[ -z "$xfs_source" && "$severity" != CRITICAL ]] && is_ignored_line "$line"; then
            if [ "$LOG_IGNORED_LINES" = "true" ]; then
                log "SYSLOG" "INFO" \
                    "Ignored matching line: $line"
            fi

            continue
        fi

        [[ -n "$key" ]] || key=$(printf '%s\n' "$line" | sed -E \
          's/^[A-Z][a-z]{2} +[0-9]+ [0-9:]+ [^ ]+ //; s/^[0-9]{4}-[0-9T:.+-]+ [^ ]+ //; s/\[[0-9]+\]/[PID]/g; s/Killed process [0-9]+/Killed process PID/g; s/task [^ ]+:[0-9]+/task PROCESS:PID/g' | sha256sum | awk '{print $1}')
        key="$severity:$key"
        jq -nc --arg id "$key" --arg severity "$severity" --arg example "${line:0:2048}" --argjson at "$now" '{id:$id,at:$at,severity:$severity,example:$example}' >>"$STATE_DIR/incident-observations.jsonl" || return 1
        previous=$(awk -F '\t' -v key="$key" '$1==key {v=$2} END {print v+0}' "$INCIDENT_NEXT")
        if (( previous>0 && now-previous<INCIDENT_REMINDER_SECONDS )); then continue; fi
        if [[ -n "$nvme" ]]; then
            if [[ "$severity" != CRITICAL ]] && awk -F '\t' -v key="CRITICAL:nvme:$nvme" \
                -v cutoff="$((now-INCIDENT_REMINDER_SECONDS))" '$1==key && $2>cutoff{found=1} END{exit !found}' "$INCIDENT_NEXT"; then
                continue
            fi
            if [[ "${nvme_severity[$nvme]:-}" != CRITICAL ]]; then
                nvme_lines[$nvme]="$line"; nvme_severity[$nvme]="$severity"
            fi
            continue
        fi
        printf '%s\t%s\n' "$key" "$now" >>"$INCIDENT_NEXT"
        printf '%s\n' "$line" >>"$match_file"

    done < <(
        grep \
            -nEi \
            "(${ERROR_REGEX}|${STORAGE_MATCH_REGEX}|${CRITICAL_REGEX}|${NVME_KERNEL_PREFIX}.*(${NVME_TRANSIENT}))" \
            "$chunk_file" \
            2>/dev/null ||
            true
    )
    for nvme in "${!nvme_lines[@]}"; do
        printf '%s\t%s\n' "${nvme_severity[$nvme]}:nvme:$nvme" "$now" >>"$INCIDENT_NEXT" || return 1
        printf '%s\n' "${nvme_lines[$nvme]}" >>"$match_file" || return 1
    done
    syslog_record_incidents && syslog_reconcile_expected_incidents || return 1
}


###############################################################################
# SYSLOG ERROR CHECK
###############################################################################

check_syslog_errors() {
    local chunk_file=""
    local match_file=""

    local match_count=0

    local body="" importance=warning critical=0

    chunk_file="$(
        mktemp /tmp/host_health_watchdog_chunk.XXXXXX
    )"

    match_file="$(
        mktemp /tmp/host_health_watchdog_matches.XXXXXX
    )"

    TEMP_FILES+=(
        "$chunk_file"
        "$match_file"
    )

    if ! build_new_syslog_chunk "$chunk_file"; then
        log "SYSLOG" "ERROR" \
            "Unable to build new syslog chunk"

        return 1
    fi

    filter_matching_errors \
        "$chunk_file" \
        "$match_file" || return 1

    match_count="$(
        wc -l <"$match_file" |
            tr -d '[:space:]'
    )"

    if ! [[ "$match_count" =~ ^[0-9]+$ ]]; then
        match_count=0
    fi

    # No relevant new errors.
    if [ "$match_count" -eq 0 ]; then
        log "SYSLOG" "INFO" \
            "No new matching syslog errors"

        if ! commit_incident_delivery || ! write_cursor; then
            return 1
        fi

        return 0
    fi

    log "SYSLOG" "WARN" \
        "Detected ${match_count} new syslog finding(s)"

    while IFS= read -r line; do
        [ -n "$line" ] || continue

        log "SYSLOG" "WARN" "$line"

    done <"$match_file"

    critical=$(grep -Eic "${CRITICAL_REGEX}|${STORAGE_MATCH_REGEX}" "$match_file" || true)
    (( critical==0 )) || importance=alert
    body=$(jq -nr --rawfile lines "$match_file" --arg critical "($CRITICAL_REGEX|$STORAGE_MATCH_REGEX)" --argjson limit "$MAX_NOTIFY_LINES" '
      ($lines|split("\n")|map(select(length>0)|{sample:.,key:(sub("^[A-Z][a-z]{2} +[0-9]+ [0-9:]+ [^ ]+ ";"")|gsub("\\[[0-9]+\\]";"[pid]"))})|group_by(.key)) as $groups |
      "SYSLOG FINDINGS\nEvents: "+($groups|map(length)|add|tostring)+" | Related groups: "+($groups|length|tostring)+"\n\n"+
      ($groups|sort_by(if any(.[];.sample|test($critical;"i")) then 0 else 1 end)|.[:$limit]|
       map("- "+(if any(.[];.sample|test($critical;"i")) then "CRITICAL" else "WARNING" end)+" — "+(length|tostring)+" occurrence(s)\n  Finding: "+(.[-1].sample|if length>600 then .[:600]+"…" else . end))|join("\n\n"))+
      "\n\nAction taken: Events recorded and grouped.\nNext step: Check the named device/service and its current status; a quiet log alone does not prove recovery.\nIdentical events remind at most once per 24 hours."+
      (if ($groups|length)>$limit then "\nAdditional groups retained: "+(($groups|length)-$limit|tostring) else "" end)') || return 1

    if ! notify_unraid \
        "$importance" \
        "Host watchdog: ${match_count} new/reminder event(s) need review" \
        "$body"
    then
        # Do NOT advance the cursor if notification delivery failed.
        #
        # This allows the same lines to be retried on the next run.
        return 1
    fi

    # Commit event delivery only after notification succeeds. A failed send
    # keeps the old cursor and old incident ledger for a safe retry.
    commit_incident_delivery || return 1
    # Advance to the exact point captured before scanning.
    #
    # Lines written after CURRENT_LINE_COUNT will therefore still be processed
    # on the next run instead of being accidentally skipped.
    if ! write_cursor; then
        return 1
    fi

    return 0
}


###############################################################################
# /VAR/LOG UTILIZATION
###############################################################################

get_log_usage_percent() {
    local usage=""

    usage="$(
        df \
            -P \
            /var/log \
            2>/dev/null |
            awk '
                NR == 2 {
                    gsub(/%/, "", $5)
                    print $5
                }
            '
    )"

    if [[ "$usage" =~ ^[0-9]+$ ]]; then
        printf '%s\n' "$usage"
        return 0
    fi

    return 1
}


build_log_usage_detail() {
    du \
        -ah \
        /var/log \
        2>/dev/null |
        sort -h |
        tail -n "$SYSLOG_USAGE_TOP_ENTRIES"
}


check_log_usage() {
    local usage=0
    local body=""

    if ! usage="$(
        get_log_usage_percent
    )"
    then
        log "SPACE" "ERROR" \
            "Unable to determine /var/log utilization"

        return 1
    fi

    log "SPACE" "INFO" \
        "/var/log utilization: ${usage}%"

    # -----------------------------------------------------------------------
    # Alert threshold reached
    # -----------------------------------------------------------------------

    if [ "$usage" -ge "$SYSLOG_USAGE_ALERT_PERCENT" ]; then
        if [ -f "$USAGE_ALERT_FILE" ]; then
            log "SPACE" "INFO" \
                "/var/log remains above alert threshold; notification already sent"

            return 0
        fi

        body+="NEEDS ATTENTION"$'\n'"- /var/log capacity"$'\n'"Current /var/log usage: ${usage}%"$'\n'
        body+="Alert threshold: ${SYSLOG_USAGE_ALERT_PERCENT}%"$'\n'
        body+="Recovery threshold: ${SYSLOG_USAGE_RECOVER_PERCENT}%"$'\n'
        body+=$'\n'
        body+="Largest log entries:"$'\n'
        body+="$(build_log_usage_detail)"$'\n\n'"Action taken: Log capacity and largest entries checked."$'\n'"Next step: Review the growing log/service and its native retention settings."

        if ! notify_unraid \
            "alert" \
            "/var/log utilization ${usage}%" \
            "$body"
        then
            return 1
        fi

        if ! touch "$USAGE_ALERT_FILE"; then
            log "STATE" "ERROR" \
                "Unable to create /var/log utilization alert latch"

            return 1
        fi

        log "SPACE" "WARN" \
            "/var/log utilization alert sent at ${usage}%"

        return 0
    fi


    # -----------------------------------------------------------------------
    # Recovery
    # -----------------------------------------------------------------------

    if [ -f "$USAGE_ALERT_FILE" ] &&
       [ "$usage" -le "$SYSLOG_USAGE_RECOVER_PERCENT" ]
    then
        if ! notify_unraid normal "/var/log utilization recovered (${usage}%)" \
          "RECOVERED"$'\n'"- /var/log capacity: ${usage}%; recovery threshold ${SYSLOG_USAGE_RECOVER_PERCENT}%."$'\n'"Action taken: Recovery confirmed by the current utilization reading."; then return 1; fi
        rm -f -- "$USAGE_ALERT_FILE"

        log "SPACE" "INFO" \
            "/var/log usage recovered to ${usage}%; alert latch cleared"
    fi

    return 0
}


###############################################################################
# MAIN
###############################################################################

# BEGIN HOST HEALTH COMMON
# shellcheck shell=bash
# Shared read-only host/storage parsers. Embedded in standalone User Scripts.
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

hh_btrfs_metrics() {
    local usage="$1" show="${2:-}" parsed missing=false
    grep -qiE 'Some devices missing|path[[:space:]]+missing' <<< "$show" && missing=true
    parsed=$(awk '
      function number(s){gsub(/[^0-9]/,"",s);return s+0}
      /^ *Device size:/{size=number($3);gotSize=1}
      /^ *Device unallocated:/{unallocated=number($3);gotUnallocated=1}
      /^ *Device missing:/{missing=number($3);gotMissing=1}
      /^ *Free \(estimated\):/{free=number($3);gotFree=1}
      /^ *Global reserve:/{reserve=number($5)}
      /^Metadata,/{split($2,a,":");split($3,b,":");meta+=number(a[2]);used+=number(b[2]);gotMeta=1}
      END{printf "{\"valid\":%s,\"deviceBytes\":%.0f,\"unallocatedBytes\":%.0f,\"missingBytes\":%.0f,\"estimatedFreeBytes\":%.0f,\"metadataBytes\":%.0f,\"metadataUsedBytes\":%.0f,\"reserveUsedBytes\":%.0f}",
        (gotSize&&gotUnallocated&&gotMissing&&gotFree&&gotMeta&&meta>0?"true":"false"),size,unallocated,missing,free,meta,used,reserve}
    ' <<< "$usage") || return 1
    jq -c --argjson absent "$missing" '.+{missingMembers:$absent,metadataPercent:(if .metadataBytes>0 then 100*.metadataUsedBytes/.metadataBytes else null end)} |
      .+{severity:(if (.missingBytes>0 or .missingMembers) then "critical"
         elif .valid!=true then "unknown"
         elif (.metadataPercent>=95 and .unallocatedBytes<([1073741824,2*.metadataBytes]|max)) then
           (if .metadataPercent>=99 and .reserveUsedBytes>0 then "critical" else "warning" end)
         else "ok" end)}' <<< "$parsed"
}

hh_cron_last_due() {
    local expression="$1" now="$2"
    php /dev/stdin "$expression" "$now" "$HH_TIMEZONE" <<'PHP'
<?php
function field($s,$min,$max,$dow=false){$out=[];foreach(explode(',',$s)as$p){$parts=explode('/',$p);if(count($parts)>2)return null;$step=$parts[1]??'1';if(!ctype_digit($step)||intval($step)<1)return null;$base=$parts[0];
if($base==='*'){ $a=$min;$b=$max; }elseif(preg_match('/^(\d+)-(\d+)$/',$base,$m)){ $a=intval($m[1]);$b=intval($m[2]); }elseif(ctype_digit($base)){ $a=intval($base);$b=count($parts)>1?$max:$a; }else return null;
if($a<$min||$b>$max||$a>$b)return null;for($i=$a;$i<=$b;$i+=intval($step))$out[$dow&&$i===7?0:$i]=true;}return $out;}
$e=preg_split('/\s+/',trim($argv[1]));$now=intval($argv[2]);try{$tz=new DateTimeZone($argv[3]);}catch(Throwable $x){echo '{"valid":false}';exit;}
if(count($e)!==5){echo '{"valid":false}';exit;}$bounds=[[0,59],[0,23],[1,31],[1,12],[0,7]];$f=[];foreach($e as$i=>$s){$v=field($s,$bounds[$i][0],$bounds[$i][1],$i===4);if($v===null){echo '{"valid":false}';exit;}$f[]=$v;}
$base=(new DateTimeImmutable('@'.$now))->setTimezone($tz)->setTime(0,0);$hours=array_keys($f[1]);$minutes=array_keys($f[0]);rsort($hours);rsort($minutes);
for($d=0;$d<=400;$d++){$day=$base->modify('-'.$d.' days');if(!isset($f[3][intval($day->format('n'))]))continue;
$dom=isset($f[2][intval($day->format('j'))]);$dow=isset($f[4][intval($day->format('w'))]);$domStar=str_starts_with($e[2],'*');$dowStar=str_starts_with($e[4],'*');
$match=$domStar&&$dowStar?($dom&&$dow):($domStar?$dow:($dowStar?$dom:($dom||$dow)));if(!$match)continue;
foreach($hours as$h)foreach($minutes as$m){$t=$day->setTime($h,$m)->getTimestamp();if($t<=$now){echo json_encode(['valid'=>true,'dueEpoch'=>$t,'dueLocal'=>$day->setTime($h,$m)->format('Y-m-d H:i:s T')]);exit;}}}
echo '{"valid":true,"dueEpoch":0}';
PHP
}
# END HOST HEALTH COMMON

# BEGIN HOST HEALTH PROBES
# shellcheck shell=bash
# Fast host checks: read-only, every existing watchdog invocation. No disk tests,
# network restarts, balancing, filesystem repair, or application changes.
# Warning conditions require three samples; recoveries require two good samples.
# Unknown/unsupported results never clear a known incident. Delivery is journaled.
HH_RAM_ROOT="${HH_RAM_ROOT:-/run}"
HH_PROC_ROOT="${HH_PROC_ROOT:-/proc}"
HH_SYS_ROOT="${HH_SYS_ROOT:-/sys}"
HH_MIRROR="${HH_MIRROR:-/mnt/vault/cloud/logs/script/host_health_watchdog/state/host-health.json}"
HH_PENDING_BODY='' HH_PENDING_IMPORTANCE=normal HH_PREPARED=0 HH_DIRTY=0
hh_atomic() {
    local target="$1" value="$2" temp
    [[ -d "${target%/*}" && ! -L "$target" ]] || return 1
    if [[ -e "$target" ]];then [[ -f "$target" && $(stat -c %u "$target") == "$EUID" && $(stat -c %h "$target") == 1 ]] || return 1;fi
    temp=$(mktemp "${target%/*}/.host-health.XXXXXX") || return 1
    if printf '%s\n' "$value" > "$temp" && chmod 600 "$temp" && mv -f -- "$temp" "$target";then return 0;fi
    rm -f -- "$temp";return 1
}
hh_observe() {
    local id="$1" severity="$2" title="$3" detail="$4" confirmations="${5:-3}" evidence_at="${6:-null}" action
    action=$(hc_probe_action "$id")
    HH_OBSERVATIONS=$(jq -c --arg id "$id" --arg severity "$severity" --arg title "$title" --arg detail "$detail" --argjson confirmations "$confirmations" --arg action "$action" --argjson evidence "$evidence_at" '.+[{id:$id,severity:$severity,title:$title,detail:$detail,confirmations:$confirmations,action:$action}+ (if $evidence==null then {} else {evidenceAt:$evidence} end)]' <<< "$HH_OBSERVATIONS")
}

hh_platform_inventory() {
    local root="$HH_SYS_ROOT/class/dmi/id" cpu mem dimms='' board bios serial=''
    board=$(jq -nc --rawfile vendor "$root/board_vendor" --rawfile name "$root/board_name" \
        '[$vendor,$name]|map(gsub("[[:space:]]+$";""))|join(" ")|select(test("[[:alnum:]]"))' 2>/dev/null) || board=null
    # Store no motherboard or DIMM serial numbers in the receipt or email.
    # A populated DIMM fingerprint also detects same-capacity replacements when
    # firmware supplies usable slot, part and serial information.
    if command -v dmidecode >/dev/null; then
        dimms=$(timeout --kill-after=1 3 dmidecode -t 17 9>&- 2>/dev/null |
            awk -F ': *' '/^[[:space:]]*(Size|Locator|Bank Locator|Manufacturer|Part Number|Serial Number):/{print}' ) || dimms=''
    fi
    [[ -z "$dimms" ]] || dimms=$(printf '%s' "$dimms" | hash_text)
    bios=$(head -c 256 "$root/bios_version" 2>/dev/null) || bios=''
    serial=$(head -c 256 "$root/board_serial" 2>/dev/null) || serial=''
    case "${serial,,}" in ""|default*|unknown|*"to be filled"*|*"not specified"*|*"system serial number"*) serial='' ;; esac
    [[ -z "$serial" ]] || serial=$(printf '%s' "$serial" | hash_text)
    cpu=$(awk -F ': *' '/^(model name|Hardware)[[:space:]]*:/{print $2;exit}' "$HH_PROC_ROOT/cpuinfo" 2>/dev/null) || cpu=''
    mem=$(awk '/^MemTotal:/ && $2 ~ /^[1-9][0-9]*$/ {print $2;exit}' "$HH_PROC_ROOT/meminfo" 2>/dev/null) || mem=''
    [[ -n "$mem" ]] || mem=null
    jq -nc --argjson board "$board" --arg bios "$bios" --arg cpu "$cpu" --arg dimms "$dimms" --arg serial "$serial" --argjson mem "$mem" '
        {board:$board,boardId:$serial,bios:$bios,cpu:$cpu,ramKiB:$mem,dimms:$dimms} |
        with_entries(select(.value!=null and .value!=""))'
}

hh_assigned_inventory() {
    local rows
    rows=$(awk -F= '
        function emit() {
            if (slot ~ /^[A-Za-z0-9_.-]+$/ && (type=="Data" || type=="Parity" || type=="Cache") &&
                status=="DISK_OK" && dev ~ /^(sd[a-z]+|nvme[0-9]+n[0-9]+)$/ && id ~ /^[[:alnum:]_.: +()-]+$/)
                print slot "\t" dev "\t" id
        }
        /^\[/ {emit();slot=$0;gsub(/[\[\]"\r]/,"",slot);type=status=dev=id="";next}
        {v=substr($0,index($0,"=")+1);gsub(/["\r]/,"",v)}
        $1=="type"{type=v} $1=="status"{status=v} $1=="device"{dev=v} $1=="id"{id=v}
        END{emit()}
    ' "${HH_DISKS_INI:-/var/local/emhttp/disks.ini}" 2>/dev/null) || return 1
    [[ -n "$rows" ]] || { printf '{}\n';return; }
    local slot device identity
    while IFS=$'\t' read -r slot device identity; do
        identity=$(printf '%s' "$identity" | hash_text) || return 1
        printf '%s\t%s\t%s\n' "$slot" "$device" "$identity"
    done <<< "$rows" | jq -Rsc '
        split("\n") | map(select(length>0)|split("\t")) |
        . as $rows | map(select(. as $r|([$rows[]|select(.[0]==$r[0] or .[1]==$r[1] or .[2]==$r[2])]|length)==1)) |
        map({key:.[0], value:{device:.[1],id:.[2]}}) | from_entries'
}

# Update the existing watchdog state, not a new collection of history files.
# First observations establish baselines; missing data cannot replace them.
hh_inventory_update() {
    jq -c --arg boot "$HH_BOOT" --argjson now "$HH_NOW" --argjson platform "$1" \
        --argjson slots "$2" --argjson scan "${3:-true}" '
        .hardware //= {} | .hardware as $h | ($h.platform//{}) as $p |
        ($h.slots//{}) as $old |
        (if $scan then $old + $slots else $old end) as $current |
        ([$platform|to_entries[] | . as $item |
            select($p[$item.key]!=null and $p[$item.key]!=$item.value) |
            select(.key!="ramKiB" or (($p.ramKiB-.value)|fabs)>=131072) | .key]
          | map(if .=="ramKiB" then "usable RAM capacity"
                elif .=="dimms" then "DIMM inventory"
                elif .=="board" or .=="boardId" then "motherboard"
                elif .=="bios" then "BIOS version" else "CPU" end) | unique) as $changes |
        (if ($h.slots|type)!="object" then [] else
            [$slots|to_entries[]|. as $r|
             select($old[$r.key]!=null and $old[$r.key].id!=$r.value.id)|
             {slot:.key,id:.value.id,at:$now}] end) as $replaced |
        # A changed Linux path with the same assigned identity is not a swap.
        .hardware.platform=($p+$platform) |
        .hardware.platformBoot=$boot |
        (if $scan and ($slots|length)>0 then .hardware.slots=$current else . end) |
        .hardware.replaced=(reduce $replaced[] as $r (($h.replaced//{}); .[$r.slot]={id:$r.id,at:$r.at})) |
        .hardware.pending=((($h.pending//[]) +
            (if ($changes|length)>0 then ["Platform changed: "+($changes|join(", "))+ "."]
                else [] end) +
            [$replaced[]|"Storage identity changed in "+.slot+". Confirm the assignment, redundancy and fresh SMART coverage."])
            | unique | .[:24]) |
        if any($changes[];.=="CPU" or .=="motherboard")
        then .conditions |= with_entries(select((.key|startswith("cpu:"))|not))
        else . end
        ' <<< "$HH_STATE"
}

hh_inventory() {
    local array_state="$1" platform='{}' slots='{}' previous candidate inventory_before inventory_after
    if [[ $(jq -r '.hardware.platformBoot//""' <<< "$HH_STATE") != "$HH_BOOT" ]];then
        platform=$(hh_platform_inventory) || platform='{}'
    fi
    if [[ "$array_state" == started ]];then slots=$(hh_assigned_inventory) || slots='{}';fi
    # Require two consecutive identical assignments; don't learn a transient
    # rebalance or a half-readable array. Preserve slots not currently visible.
    previous=$(jq -cS '.hardware.slotCandidate//{}' <<< "$HH_STATE") || return 1
    candidate=$(jq -cS . <<< "$slots") || return 1
    inventory_before=$(jq -cS '[.hardware.platform,.hardware.slots]' <<< "$HH_STATE") || return 1
    if [[ "$candidate" != "$previous" ]]; then
        HH_STATE=$(hh_inventory_update "$platform" '{}' false) || return 1
    else
        HH_STATE=$(hh_inventory_update "$platform" "$slots") || return 1
    fi
    HH_STATE=$(jq -c --argjson candidate "$candidate" '.hardware.slotCandidate=$candidate' <<< "$HH_STATE") || return 1
    inventory_after=$(jq -cS '[.hardware.platform,.hardware.slots]' <<< "$HH_STATE") || return 1
    if [[ "$inventory_before" != "$inventory_after" ]]; then HH_DIRTY=1;fi
}

hh_replacement_coverage() {
    local entries slot status detail daily="${HC_DAILY_SNAPSHOT:-}"
    entries=$(jq -nr --argjson state "$HH_STATE" --argjson daily "${daily:-"{}"}" --argjson now "$HH_NOW" '
        ($state.hardware.slots//{}) as $slots |
        ($state.hardware.slotCandidate//{}) as $current |
        ($state.hardware.replaced//{})|to_entries[]|. as $r |
        [$daily.coverage.devices[]? |
            select(.slot==$r.key and .device==("/dev/"+($slots[$r.key].device//"")) and
                (.identitySource|IN("wwn","by-id","serial")) and .lastSuccessfulReadEpoch>=$r.value.at)] as $fresh |
        [ .key, (if $current[.key].id!=$r.value.id then "unknown"
                 elif ($fresh|length)==1 then "ok"
                 elif $now-.value.at>=172800 and $daily.schedule=="enabled" then "warning"
                 else "deferred" end)] | @tsv') || return 1
    while IFS=$'\t' read -r slot status; do
        [[ -n "$slot" ]] || continue
        case "$status" in
            ok) detail='Stable assignment and a fresh SMART sample were verified after replacement.' ;;
            warning) detail='No verified SMART sample within two days of replacement. Check controller access or arrange a read while the disk is awake.' ;;
            unknown) detail='Current assignment is unavailable or not yet confirmed. No recovery is inferred.' ;;
            *) detail='Waiting for a fresh SMART sample on the normal schedule; no disk was woken.' ;;
        esac
        hh_observe "replacement:$slot" "$status" "Replacement storage coverage: $slot" "$detail"
    done <<< "$entries"
}

hh_memory_reliability() {
    local c ce ue controllers=0 corrected=0 uncorrected=0 previous
    for c in "$HH_SYS_ROOT"/devices/system/edac/mc/mc[0-9]*; do
        [[ -r "$c/ce_count" && -r "$c/ue_count" ]] || continue
        read -r ce <"$c/ce_count"; read -r ue <"$c/ue_count"
        [[ "$ce" =~ ^(0|[1-9][0-9]{0,11})$ && "$ue" =~ ^(0|[1-9][0-9]{0,11})$ ]] || continue
        ((controllers+=1, corrected+=ce, uncorrected+=ue))
    done
    if ((controllers==0)); then
        hh_observe memory:edac unsupported 'Memory error telemetry' 'No readable EDAC controller; memory error coverage is not verified.'
    elif ((uncorrected>0)); then
        hh_observe memory:edac critical 'Uncorrectable memory errors' "EDAC reports $uncorrected uncorrected errors across $controllers controller(s) this boot; check memory and platform reliability before trusting new writes." 1
    else
        previous=$(jq -r '.conditions["memory:edac"].active//false' <<< "$HH_STATE")
        if [[ "$previous" == true ]]; then
            hh_observe memory:edac unknown 'Uncorrectable memory errors' 'Current counters are zero; reboot or a counter reset does not establish that a prior error was repaired.'
        else
            hh_observe memory:edac ok 'Memory error telemetry' "EDAC coverage: $controllers controller(s), $corrected corrected and zero uncorrected this boot; corrected counts alone are recorded, not emailed."
        fi
    fi
}
hh_usage() {
    local path="$1" numbers total avail inode_total inode_free used severity=ok
    numbers=$(timeout --kill-after=1 4 stat -f -c '%b %a %c %d' "$path" 9>&- 2>/dev/null) || { hh_observe "space:$path" unknown "Capacity $path" 'Filesystem capacity could not be read';return; }
    read -r total avail inode_total inode_free <<< "$numbers"
    [[ "$total" =~ ^[0-9]+$ && "$avail" =~ ^[0-9]+$ && "$total" -gt 0 ]] || return
    used=$((100*(total-avail)/total));((used>=90)) && severity=warning;((used>=97)) && severity=critical
    # Capacity hysteresis: do not clear a previous finding until below 85%.
    if ((used>=85 && used<90)) && jq -e --arg id "space:$path" '.conditions[$id].active==true' <<< "$HH_STATE" >/dev/null;then severity=warning;fi
    hh_observe "space:$path" "$severity" "Capacity $path" "Used ${used}%; warning 90%, critical 97%, recovery below 85%." 2
    if [[ "$inode_total" =~ ^[0-9]+$ && "$inode_total" -gt 0 && "$inode_free" =~ ^[0-9]+$ ]];then
        used=$((100*(inode_total-inode_free)/inode_total));severity=ok
        ((used>=90)) && severity=warning;((used>=97)) && severity=critical
        hh_observe "inodes:$path" "$severity" "Inodes $path" "Allocated inode use ${used}%." 3
    fi
}
hh_cpu() {
    local sensor name input label current maximum critical severity id previous found=0
    for sensor in "$HH_SYS_ROOT"/class/hwmon/hwmon*;do
        [[ -r "$sensor/name" ]] || continue;read -r name < "$sensor/name"
        case "$name" in coretemp|k10temp|zenpower) ;; *) continue;;esac
        for input in "$sensor"/temp*_input;do
            [[ -r "$input" ]] || continue;label=$(cat "${input%_input}_label" 2>/dev/null)
            case "$label" in 'Package id '*|Tctl|Tdie) ;; *) continue;;esac
            current=$(cat "$input");maximum=$(cat "${input%_input}_max" 2>/dev/null);critical=$(cat "${input%_input}_crit" 2>/dev/null)
            [[ "$current" =~ ^[0-9]+$ && "$maximum" =~ ^[0-9]+$ && "$critical" =~ ^[0-9]+$ ]] || continue
            ((maximum>0 && critical>=maximum && current<200000)) || continue
            id="cpu:$name:$label";found=1;severity=ok
            ((current>=maximum)) && severity=warning;((current>=critical)) && severity=critical
            previous=$(jq -r --arg id "$id" '.conditions[$id].active//false' <<< "$HH_STATE")
            if [[ "$severity" == ok && "$previous" == true ]] && ((current>maximum-5000));then severity=warning;fi
            hh_observe "$id" "$severity" 'CPU temperature' "$label $((current/1000))C; driver limit $((maximum/1000))C, critical $((critical/1000))C." 1
        done
    done
    if ((found==0));then
        if jq -e 'any(.conditions|keys[];startswith("cpu:") and .!="cpu:coverage")' <<< "$HH_STATE" >/dev/null;then
            hh_observe cpu:coverage warning 'CPU temperature sensor unavailable' 'A previously observed CPU sensor is unavailable; previous incidents are retained and no healthy temperature inferred.' 3
        else hh_observe cpu:coverage unsupported 'CPU temperature coverage' 'No trusted package sensor with firmware limits; no guessed limit applied.';fi
    else hh_observe cpu:coverage ok 'CPU temperature coverage' 'Trusted CPU package sensors were collected.';fi
}
# Native device/driver probes only; no stress test, debugfs reset or package install.
hh_gpu() {
    local device slot class vendor driver renders node severity id seen='[]' prior sensor name input maximum critical current label
    for device in "$HH_SYS_ROOT"/bus/pci/devices/*;do
        [[ -r "$device/class" && -r "$device/vendor" ]] || continue
        read -r class <"$device/class";[[ "$class" == 0x03* ]] || continue
        slot=${device##*/};read -r vendor <"$device/vendor"
        id="gpu:$slot";seen=$(jq -c --arg id "$id" '.+[$id]' <<<"$seen")
        driver=$(readlink "$device/driver" 2>/dev/null || true);driver=${driver##*/}
        if [[ -z "$driver" ]];then
            hh_observe "$id" warning 'GPU driver unavailable' "PCI $slot vendor=$vendor has no bound driver. No driver reload or container restart attempted." 3
            continue
        fi
        # vfio-bound devices may intentionally belong to VMs; do not demand DRM.
        if [[ "$driver" == vfio-pci ]];then hh_observe "$id" unsupported 'GPU assigned outside host' "PCI $slot uses vfio-pci; host render availability is not expected.";continue;fi
        case "$driver" in i915|xe|amdgpu|nouveau) ;;*) hh_observe "$id" unsupported 'GPU driver coverage' "PCI $slot uses $driver; no generic render-node requirement inferred for this driver.";continue;;esac
        renders=0
        for node in "$device"/drm/renderD*;do
            [[ -e "$node" ]] || continue
            if [[ -c "${HH_DEV_ROOT:-/dev}/dri/${node##*/}" ]];then renders=$((renders+1));fi
        done
        severity=ok;((renders>0)) || severity=warning
        hh_observe "$id" "$severity" 'GPU device and driver' "PCI $slot vendor=$vendor; driver=$driver; render devices=$renders. Device presence does not prove container permissions or successful decoding." 3
    done
    # A previously observed adapter disappearing is evidence, even if DRM vanishes.
    while read -r prior;do
        [[ -n "$prior" ]] || continue
        jq -e --arg id "$prior" 'index($id)!=null' <<<"$seen" >/dev/null && continue
        hh_observe "$prior" warning 'Previously observed GPU unavailable' 'GPU missing from native PCI inventory; confirm hardware/passthrough changes. No device restart attempted.' 3
    done < <(jq -r '.conditions|keys[]|select(startswith("gpu:") and .!="gpu:coverage" and (startswith("gpu:temperature:")|not))' <<<"$HH_STATE")
    if [[ "$seen" == '[]' ]];then hh_observe gpu:coverage unsupported 'GPU inventory' 'No native display adapter found; no healthy GPU result inferred.'
    else hh_observe gpu:coverage ok 'GPU inventory' "$(jq length <<<"$seen") native adapter(s) inspected.";fi
    # CPU package temperature is not relabelled as GPU temperature. Only a native
    # GPU hwmon source and driver-supplied thresholds qualify.
    local sensors=0
    for sensor in "$HH_SYS_ROOT"/class/hwmon/hwmon*;do
        [[ -r "$sensor/name" ]] || continue;read -r name <"$sensor/name"
        case "$name" in i915|xe|amdgpu|nouveau) ;;*) continue;;esac
        for input in "$sensor"/temp*_input;do
            [[ -r "$input" ]] || continue
            current=$(cat "$input");maximum=$(cat "${input%_input}_max" 2>/dev/null || true);critical=$(cat "${input%_input}_crit" 2>/dev/null || true)
            [[ "$current" =~ ^[0-9]+$ && "$maximum" =~ ^[0-9]+$ && "$critical" =~ ^[0-9]+$ ]] || continue
            ((maximum>0 && critical>=maximum && current<200000)) || continue
            label=$(cat "${input%_input}_label" 2>/dev/null || true);id="gpu:temperature:$name:${input##*/}";severity=ok;sensors=$((sensors+1))
            ((current>=maximum)) && severity=warning;((current>=critical)) && severity=critical
            if [[ "$severity" == ok ]] && ((current>maximum-5000)) && jq -e --arg id "$id" '.conditions[$id].active==true' <<<"$HH_STATE" >/dev/null;then severity=warning;fi
            hh_observe "$id" "$severity" 'GPU temperature' "$name $label: $((current/1000))C; native warning=$((maximum/1000))C, critical=$((critical/1000))C." 1
        done
    done
    if ((sensors==0));then hh_observe gpu:temperature:coverage unsupported 'GPU temperature coverage' 'No dedicated GPU temperature sensor with trusted native limits; CPU package readings remain separate.';fi
}

hh_network() {
    local iface base carrier speed supported max_speed expected mac old previous_at delta_e delta_p errors packets severity detail flags
    # Only physical interfaces participating in an active default-route bridge,
    # bond or direct route. Excludes Docker/veth/Tailscale and unused adapters.
    local route interfaces=''
    route=$(ip -o route show default 2>/dev/null | awk '{for(i=1;i<NF;i++)if($i=="dev")print $(i+1)}' | sort -u)
    for iface in $route;do
        if [[ -d "$HH_SYS_ROOT/class/net/$iface/device" ]];then interfaces+="$iface ";fi
        for base in "$HH_SYS_ROOT/class/net/$iface/brif/"* "$HH_SYS_ROOT/class/net/$iface/lower_"*;do
            [[ -e "$base" ]] || continue
            local member;member=${base##*/};member=${member#lower_}
            if [[ -d "$HH_SYS_ROOT/class/net/$member/device" ]];then interfaces+="$member ";fi
            if [[ -r "$HH_SYS_ROOT/class/net/$member/bonding/slaves" ]];then interfaces+="$(cat "$HH_SYS_ROOT/class/net/$member/bonding/slaves") ";fi
        done
        [[ ! -r "$HH_SYS_ROOT/class/net/$iface/bonding/slaves" ]] || interfaces+="$(cat "$HH_SYS_ROOT/class/net/$iface/bonding/slaves") "
    done
    for iface in $(tr ' ' '\n' <<< "$interfaces" | sort -u);do
        base="$HH_SYS_ROOT/class/net/$iface";[[ -d "$base/device" ]] || continue
        flags=$(cat "$base/flags" 2>/dev/null);[[ "$flags" =~ ^0x[0-9a-fA-F]+$ ]] || continue
        (( (flags&1)==1 )) || continue
        carrier=$(cat "$base/carrier" 2>/dev/null);speed=$(cat "$base/speed" 2>/dev/null);mac=$(cat "$base/address")
        old=$(jq -c --arg id "$iface:$mac" '.baselines.network[$id]//{}' <<< "$HH_STATE")
        previous_at=$(jq -r '.at//0' <<< "$old");max_speed=$(jq -r '.maxSpeed//0' <<< "$old")
        [[ "$speed" =~ ^[0-9]+$ ]] || speed=0
        supported=$(timeout --kill-after=1 3 ethtool "$iface" 9>&- 2>/dev/null | sed -n '/Supported link modes:/,/Supported pause frame use:/p' | grep -oE '[0-9]+base' | sed 's/base//' | sort -nr | head -n1) || supported=''
        if [[ "$supported" =~ ^[0-9]+$ ]];then expected=$((supported<2500?supported:2500));else expected=$max_speed;fi
        severity=ok;detail="Link ${speed}Mb/s; expected at least ${expected}Mb/s."
        if [[ "$carrier" == 0 ]];then severity=critical;detail='Active LAN carrier is down.'
        elif [[ "$carrier" != 1 ]];then severity=unknown
        elif ((expected>0 && speed<expected));then severity=warning;fi
        hh_observe "network:link:$iface:$mac" "$severity" "LAN link $iface" "$detail" 2
        errors=0;packets=0
        local metric value valid=true
        for metric in rx_errors tx_errors rx_packets tx_packets;do
            value=$(cat "$base/statistics/$metric" 2>/dev/null)
            [[ "$value" =~ ^[0-9]+$ ]] || { valid=false;break; }
            case "$metric" in *_errors) errors=$((errors+value));; *) packets=$((packets+value));;esac
        done
        severity=unknown;detail='New baseline or sampling gap; lifetime counters are not treated as current errors.'
        if [[ "$valid" == true ]] && ((previous_at>0 && HH_NOW>previous_at && HH_NOW-previous_at<=1200));then
            delta_e=$((errors-$(jq -r '.errors//0' <<< "$old")));delta_p=$((packets-$(jq -r '.packets//0' <<< "$old")))
            if ((delta_e>=0 && delta_p>=0));then
                severity=ok;((delta_e>=5 && delta_e*1000>=delta_p)) && severity=warning
                detail="New RX/TX errors=$delta_e; packets=$delta_p since previous sample. Drops alone are excluded."
            fi
        fi
        hh_observe "network:errors:$iface:$mac" "$severity" "LAN errors $iface" "$detail" 3
        if [[ "$valid" == true ]];then
            ((speed>max_speed)) && max_speed=$speed
            HH_STATE=$(jq -c --arg id "$iface:$mac" --argjson at "$HH_NOW" --argjson errors "$errors" --argjson packets "$packets" --argjson speed "$max_speed" '.baselines.network[$id]={at:$at,errors:$errors,packets:$packets,maxSpeed:$speed}' <<< "$HH_STATE")
        fi
    done
}
# Optional external-observer enrollment. Read the Pi's atomic runtime state with
# the existing management SSH identity; never invoke a repair or expose mail keys.
hh_external_observer() {
    local config="${HH_EXTERNAL_OBSERVER_CONFIG:-/boot/config/plugins/user.scripts/scripts/host_health_watchdog/external-observer.json}" target installed raw now="$HH_NOW" severity=ok detail
    [[ -e "$config" ]] || return 0
    if [[ -L "$config" || $(stat -c %u "$config") != "$EUID" ]] ||
       ! jq -e '.schema==1 and (.enabled|type)=="boolean"' "$config" >/dev/null 2>&1;then
        hh_observe monitor:external-observer warning 'External observer enrollment' 'External observer configuration is unsafe or invalid; no remote command was attempted.' 3;return
    fi
    [[ $(jq -r '.enabled' "$config") == true ]] || return 0
    target=$(jq -r '.sshTarget' "$config");installed=$(jq -r '.installedAt//0' "$config")
    [[ "$target" =~ ^[a-zA-Z0-9_-]+@[0-9.]+$ && "$installed" =~ ^[0-9]+$ ]] || { hh_observe monitor:external-observer warning 'External observer enrollment' 'Enrollment target or timestamp is invalid.' 3;return; }
    if ! raw=$(timeout --kill-after=1 8 ssh -n -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=4 -o ConnectionAttempts=1 "$target" 'sudo -n /bin/cat /var/lib/hubble_availability_watchdog/state.json' 9>&- 2>/dev/null | head -c 65537) ||
       (( ${#raw}>65536 )) || ! jq -e '.schema==1 and (.lastRun.epoch|type)=="number" and (.delivery|type)=="object"' <<< "$raw" >/dev/null 2>&1;then
        severity=warning;detail='Pi observer state could not be read or validated; its execution/mail coverage is unverified. No Pi or DNS restart was attempted.'
        ((now-installed>=900)) || severity=unknown
    elif ! jq -e --argjson now "$now" '.lastRun.epoch<=$now+300 and .lastRun.epoch>=$now-600' <<< "$raw" >/dev/null;then
        severity=warning;detail='Pi observer execution is stale (over ten minutes) or its clock disagrees; inspect its cron/service. No stale result was declared current.'
    elif jq -e '(.delivery.failures//0)>0' <<< "$raw" >/dev/null;then
        severity=warning;detail='Pi observer is running but independent SMTP delivery is failing; pending outage/recovery events remain queued for retry.'
    else detail='Pi observer has a recent completed scan; no outstanding SMTP delivery failure is recorded.';fi
    hh_observe monitor:external-observer "$severity" 'External Hubble observer' "$detail" 3
}
hh_collect() {
    local path info severity type uptime available total percent emergency metrics usage show uuid member rotational all_ssd scope="${1:-scheduled}"
    HH_OBSERVATIONS='[]';uptime=${HH_UPTIME:-$(cut -d. -f1 "$HH_PROC_ROOT/uptime")}
    local array_state
    array_state=$(hh_array_state)
    case "$array_state" in
      started|stopped|stopping|starting) hh_observe monitor:mount-inventory ok 'Native mount inventory' "Unraid array state=$array_state; stopped storage is intentionally excluded.";; *)
        hh_observe monitor:mount-inventory warning 'Native mount inventory unavailable' 'Unraid array state could not be read; assigned mount coverage is unverified.' 3;;esac
    while IFS= read -r path;do
        info=$(hh_mount_info "$path");severity=ok
        if [[ $(jq -r '.mounted' <<< "$info") != true ]];then
            severity=critical;((uptime<600)) && severity=unknown
        elif [[ $(jq -r '.readOnly' <<< "$info") == true ]];then severity=critical;fi
        hh_observe "mount:$path" "$severity" "Required mount $path" "Mount evidence: $info. No repair or remount attempted." 1
        [[ "$severity" == ok ]] || continue
        case "$path" in /boot|/var/lib/docker) hh_usage "$path";; /mnt/*)
            # Never poll rotating array disks for capacity or Btrfs pressure.
            [[ "$path" == /mnt/disk[0-9]* ]] && continue
            type=$(jq -r '.type' <<< "$info");[[ "$type" == btrfs ]] || continue
            uuid=$(findmnt -rn -M "$path" -o UUID);all_ssd=true
            [[ -n "$uuid" && -d "$HH_SYS_ROOT/fs/btrfs/$uuid/devices" ]] || all_ssd=false
            for member in "$HH_SYS_ROOT/fs/btrfs/$uuid/devices/"*;do
                [[ -e "$member" ]] || { all_ssd=false;break; }
                rotational=$(lsblk -ndo ROTA "/dev/${member##*/}" 2>/dev/null)
                [[ "$rotational" == 0 ]] || all_ssd=false
            done
            [[ "$all_ssd" == true ]] || continue
            usage=$(timeout --kill-after=1 5 btrfs filesystem usage -b "$path" 9>&- 2>/dev/null) || usage=''
            show=$(timeout --kill-after=1 5 btrfs filesystem show "$path" 9>&- 2>/dev/null) || show=''
            metrics=$(hh_btrfs_metrics "$usage" "$show")
            hh_observe "btrfs:$path" "$(jq -r '.severity' <<< "$metrics")" "Btrfs pool $path" "$(jq -r '"Metadata use=\((.metadataPercent//0)*10|round|./10)%; unallocated=\(.unallocatedBytes/1073741824|floor)GiB; missing device bytes=\(.missingBytes); missing members=\(.missingMembers); reserve used=\(.reserveUsedBytes)B. Metadata pressure requires low unallocated headroom. No balance or repair was attempted."' <<< "$metrics")" 2
            ;;
        esac
    done < <(hh_expected_mounts | sort -u)
    if [[ "$scope" != startup ]];then hc_daily_probe || return 1;fi
    hc_disk_temperatures
    hh_usage /
    read -r total available < <(awk '/^MemTotal:/{t=$2}/^MemAvailable:/{a=$2}END{print t+0,a+0}' "$HH_PROC_ROOT/meminfo")
    if ((total>0));then
        percent=$((100*available/total));severity=ok;((percent<10)) && severity=warning;((percent<3)) && severity=critical
        hh_observe memory "$severity" 'Available memory' "MemAvailable=${percent}% (${available}KiB of ${total}KiB); reclaimable cache is included." 2
    else hh_observe memory unknown 'Available memory' 'MemAvailable could not be read.';fi
    if [[ "$scope" != startup ]];then
        hh_inventory "$array_state" && hh_replacement_coverage || return 1
    fi
    hh_cpu;hh_memory_reliability;hh_gpu;hh_network
    if [[ "$scope" != startup ]];then hh_external_observer;fi
    emergency="$HH_RAM_ROOT/host-health-monitor-emergency.json"
    if [[ -f "$emergency" && ! -L "$emergency" ]] && jq -e --arg boot "$HH_BOOT" '.bootId==$boot and (.healthy|type)=="boolean"' "$emergency" >/dev/null 2>&1;then
        severity=$(jq -r 'if .healthy then "ok" else "critical" end' "$emergency")
        hh_observe monitor:disk-state "$severity" 'Daily disk monitor state access' "$(jq -r '.detail' "$emergency")" 1
    fi
}
hh_lifecycle() {
    # Keep delivery state separate from observations. A failed notification never
    # consumes an event. Consecutive samples must be close enough to be sustained.
    HH_STATE=$(jq -c --argjson observations "$HH_OBSERVATIONS" --argjson now "$HH_NOW" '
      .conditions //= {} | . as $root |
      reduce $observations[] as $o (. ; .conditions[$o.id] as $previous |
        ($previous//{active:false,bad:0,good:0,notifiedAt:0}) as $p |
        ($p + {title:$o.title,detail:$o.detail,action:($o.action//"Review reported evidence; no repair was attempted."),lastSeen:$now}) as $c |
        (if (($p.lastSeen//0)<$now-1200) then $c+{bad:0,good:0} else $c end) as $c |
        # Temperature counters use distinct native readings and elapsed time.
        # Retire old below-limit advisory state without calling it a recovery.
        (if $o.thermalPolicy==1 then
           $c+{thermalPolicy:1,temperature:$o.temperature,warningTemperature:$o.warningTemperature,
             criticalTemperature:$o.criticalTemperature,mover:$o.mover,
             lastMoverActiveAt:(if $o.mover=="active" then $now else ($p.lastMoverActiveAt//0) end),
             moverFinishedObservedAt:(if $p.mover=="active" and $o.mover=="inactive" then $now else ($p.moverFinishedObservedAt//0) end),
             peakTemperature:(if $p.active==true or ($p.bad//0)>0 then ([$p.peakTemperature//$o.temperature,$o.temperature]|max) else $o.temperature end)} |
           if $p.active==true and $p.thermalPolicy!=1 and $p.severity!="critical" and $o.temperature<$o.warningTemperature then
             .+{active:false,pending:"",bad:0,good:0,policyReconciledAt:$now,policyNote:"Earlier below-warning advisory retired; no overheating recovery inferred."}
           else . end
         else $c end) as $c |
        ($c.active==true) as $wasActive |
        if ($o.delegated//false) then .conditions[$o.id]=($c+{active:false,pending:"",bad:0,good:0,delegatedTo:"host_health_monitor"})
        elif ($o.evidenceAt!=null and ($p.evidenceAt//0)>=$o.evidenceAt and $o.severity!="critical") then .
        elif ($o.severity=="warning" or $o.severity=="critical") then
          ($c+{bad:($c.bad+1),good:0,coolSince:0,hotSince:(if $c.bad==0 then $now else ($p.hotSince//$now) end),evidenceAt:($o.evidenceAt//$p.evidenceAt)}) as $c |
          (if $o.severity=="critical" then $o.confirmations else 3 end) as $required |
          if $c.bad >= $required and ($o.thermalPolicy!=1 or $o.severity=="critical" or $wasActive or $now-$c.hotSince>=600) then
            .conditions[$o.id]=($c+{active:true,severity:(if $o.thermalPolicy==1 and $wasActive and $p.severity=="critical" then "critical" else $o.severity end),
              incidentStartedAt:(if $wasActive then ($p.incidentStartedAt//$p.hotSince//$now) else $now end)} |
              if ($p.active!=true or $p.severity!=.severity or ($now-($p.notifiedAt//0)>=86400 and ($p.pending//"")==""))
              then .pending=(if $p.active!=true then "RAISED" elif $p.severity!=.severity then "SEVERITY CHANGED" else "REMINDER" end) else . end)
          else .conditions[$o.id]=$c end
        elif $o.severity=="ok" then
          ($c+{bad:0,good:($c.good+1),coolSince:(if $c.good==0 then $now else ($p.coolSince//$now) end),evidenceAt:($o.evidenceAt//$p.evidenceAt)}) as $c |
          .conditions[$o.id]=(if $wasActive and $c.good>=2 and ($o.thermalPolicy!=1 or ($c.good>=4 and $now-$c.coolSince>=900)) then $c+{active:false,pending:(if $o.thermalPolicy!=1 or (($p.notifiedAt//0)>0 and ($p.notifiedAt//0)>=($p.incidentStartedAt//$p.hotSince//0)) then "RECOVERED" else "" end),recoveredAt:$now} else $c end)
        else .conditions[$o.id]=($c+{bad:0,good:0,coolSince:0,hotSince:0}) end) |
      # Removed hardware is retired, never described as a proven recovery.
      .conditions |= with_entries(select(.value.active==true or (.value.pending//"")!="" or .value.lastSeen >= $now-604800)) |
      .baselines.network |= with_entries(select(.value.at >= $now-604800)) |
      . as $state |
      (if (.hardware.replaced|type)=="object" then
         .hardware.replaced |= with_entries(select(($state.conditions["replacement:"+.key].good//0)<2))
       else . end) |
      .lastSampleAt=$now' <<< "$HH_STATE") || return 1
    HH_PENDING_BODY=$(jq -r '
      [.conditions|to_entries[]|select((.value.pending//"")!="")]|sort_by(if .value.severity=="critical" then 0 else 1 end,.key)|.[0:24] as $events | if ($events|length)==0 then empty else
      "Needs attention: "+([$events[]|select(.value.active==true)]|length|tostring)+" | Recovered: "+([$events[]|select(.value.pending=="RECOVERED")]|length|tostring)+"\n\n"+
      ($events|group_by(.value.title)|sort_by([if any(.[];.value.active==true and .value.severity=="critical") then 0 elif any(.[];.value.active==true) then 1 else 2 end,.[0].value.title])|
       map("- "+.[0].value.title+(if any(.[];.value.active==true) then " — NEEDS ATTENTION" else " — RECOVERED" end)+
         "\n  Finding: "+([.[]|.value|.detail+(if .thermalPolicy==1 then " Peak="+(.peakTemperature|tostring)+"C; elapsed="+(((.lastSeen-(.hotSince//.lastSeen))/60|floor)|tostring)+" min."+(if (.moverFinishedObservedAt//0)>0 then " Mover finish observed "+(((.lastSeen-.moverFinishedObservedAt)/60|floor)|tostring)+" min ago." else "" end) else "" end)|if length>600 then .[:600]+"…" else . end]|unique|join("; "))+
         "\n  Action taken: "+(if all(.[];.value.pending=="RECOVERED") then (if any(.[];.value.thermalPolicy==1) then "Sustained cooling confirmed; routine monitoring continues." else "Recovery confirmed on two fresh observations." end) else "Condition checked and recorded; notification delivery tracked." end)+
         (if any(.[];.value.active==true) then "\n  Next step: "+([.[]|select(.value.active==true)|.value.action // "Review the reported device or service"|split(". No ")[0]|split("; no ")[0]]|unique|join("; ")) else "" end))|join("\n\n")) end' <<< "$HH_STATE")

    HH_PENDING_IMPORTANCE=$(jq -r 'if any(.conditions[];(.pending//"")!="" and .active==true and .severity=="critical") then "alert" elif any(.conditions[];(.pending//"")!="" and .active==true) then "warning" else "normal" end' <<< "$HH_STATE")
    local hardware_notice
    hardware_notice=$(jq -r '.hardware.pending[]?' <<< "$HH_STATE") || return 1
    if [[ -n "$hardware_notice" ]]; then
        HH_PENDING_BODY+=${HH_PENDING_BODY:+$'\n\n'}"HARDWARE INVENTORY CHANGED"$'\n'"$hardware_notice"
    fi
}
hh_save() {
    local receipt info mirror_at combined
    combined=$(hc_combined_health "$HH_OBSERVATIONS" "$HH_STATE" "$HH_NOW") || return 1
    hh_atomic "$HH_RAM_ROOT/host-health-state.json" "$HH_STATE" || return 1
    receipt=$(jq -nc --arg boot "$HH_BOOT" --argjson now "$HH_NOW" --argjson observations "$HH_OBSERVATIONS" --argjson state "$HH_STATE" --argjson combined "$combined" '{health:$combined,schema:1,bootId:$boot,observedAt:$now,status:"COMPLETE",activeConditions:([$state.conditions[]|select(.active)]|length),observations:$observations}')
    hh_atomic "$HH_RAM_ROOT/host-health-receipt.json" "$receipt" || return 1
    info=$(hh_mount_info /mnt/vault)
    if jq -e '.mounted and (.readOnly|not)' <<< "$info" >/dev/null;then
        mirror_at=$(jq -r '.lastSampleAt//0' "$HH_MIRROR" 2>/dev/null) || mirror_at=0
        if [[ "$mirror_at" =~ ^[0-9]+$ ]] && { ((HH_NOW-mirror_at>=3600)) || [[ -n "$HH_PENDING_BODY" || "${HH_DIRTY:-0}" == 1 ]]; };then
            [[ -d "${HH_MIRROR%/*}" && ! -L "${HH_MIRROR%/*}" ]] || mkdir -p -- "${HH_MIRROR%/*}" || return 1
            hh_atomic "$HH_MIRROR" "$HH_STATE" || return 1
        fi
    fi
}
hh_prepare() {
    HH_NOW=${HH_NOW:-$(date +%s)};HH_BOOT=${HH_BOOT:-$(cat "$HH_PROC_ROOT/sys/kernel/random/boot_id")};HH_STATE='{}'
    local source
    for source in "$HH_RAM_ROOT/host-health-state.json" "$HH_MIRROR";do
        [[ -f "$source" && ! -L "$source" && $(stat -c %u "$source") == "$EUID" ]] || continue
        if jq -e '.schema==1 and (.conditions|type)=="object" and (.baselines.network|type)=="object"' "$source" >/dev/null 2>&1;then HH_STATE=$(cat "$source");break;fi
    done
    HH_STATE=$(jq -c --arg boot "$HH_BOOT" '.conditions //= {} | .baselines.network //= {} | if .bootId!=$boot then .baselines={network:{}}|.conditions|=with_entries(.value.bad=0|.value.good=0) else . end | .schema=1 | .bootId=$boot | .baselines.network //= {}' <<< "$HH_STATE") || return 1
    hh_collect && hh_lifecycle && hh_save || return 1
    HH_PREPARED=1
}
# Console presentation only: consume this scan's saved observations, never
# re-probe hardware, change confirmation state or enqueue an email here.
hh_log_observations() {
    local category level message id observed title detail active bad good pending required summary
    while IFS=$'\t' read -r id observed title detail active bad good pending required;do
        [[ -n "$id" ]] || continue
        category=HOST
        case "$id" in
          mount:*|monitor:mount-inventory) category=MOUNTS;;
          space:*) category=CAPACITY;; inodes:*) category=INODES;;
          disk-temperature:*|monitor:disk-temperatures) category=TEMPERATURE;;
          memory) category=MEMORY;; cpu:*) category=CPU;; gpu:*) category=GPU;; network:*) category=LAN;;
          btrfs:*) category=BTRFS;; monitor:external-observer) category=OBSERVER;;
          monitor:disk-state) category=DISK_STATE;;
        esac
        case "$observed" in
          ok) level=INFO;; warning) level=WARNING;; critical) level=CRITICAL;;
          unknown) level=WARNING;; *) level=INFO;;
        esac
        message="$title: observed=${observed^^}; $detail"
        if [[ "$active" == true ]];then
            message+=" Active incident retained"
            [[ "$observed" != ok ]] || message+="; recovery confirmation $good/2"
            message+="."
        elif [[ "$observed" == warning || "$observed" == critical ]];then
            message+=" Confirmation pending $bad/$required; no confirmed incident yet."
        fi
        [[ "$pending" == none ]] || message+=" Lifecycle event=$pending."
        log "$category" "$level" "$message"
    done < <(jq -r --argjson state "$HH_STATE" '.[] | . as $o | ($state.conditions[$o.id] // {}) as $c |
      [$o.id,$o.severity,$o.title,$o.detail,($c.active // false),($c.bad // 0),($c.good // 0),($c.pending // "" | if .=="" then "none" else . end),
       (if $o.severity=="critical" then $o.confirmations else 3 end)] |
      map(tostring|gsub("[\\t\\r\\n]";" ")) | @tsv' <<< "$HH_OBSERVATIONS")
    if ! jq -e 'any(.[]; .id|startswith("network:"))' <<< "$HH_OBSERVATIONS" >/dev/null;then
        log LAN INFO 'LAN coverage: not collected; no eligible active physical default-route interface was observed. No healthy link result inferred.'
    fi
    if ! jq -e 'any(.[]; .id|startswith("btrfs:"))' <<< "$HH_OBSERVATIONS" >/dev/null;then
        log BTRFS INFO 'Btrfs pressure coverage: not collected; only mounted, verified all-SSD Btrfs pools are eligible. Rotating array disks remain excluded.'
    fi
    summary=$(jq -nr --argjson observations "$HH_OBSERVATIONS" --argjson state "$HH_STATE" '
      "Host probes completed: observations=\($observations|length); OK=\([$observations[]|select(.severity=="ok")]|length); warning=\([$observations[]|select(.severity=="warning")]|length); critical=\([$observations[]|select(.severity=="critical")]|length); unverified=\([$observations[]|select(.severity=="unknown")]|length); deferred=\([$observations[]|select(.severity=="deferred")]|length); unsupported=\([$observations[]|select(.severity=="unsupported")]|length); active incidents=\([$state.conditions[]|select(.active==true)]|length). RAM receipt saved; notifications follow the existing lifecycle policy."') || return 1
    log HOST INFO "$summary"
    log HOST INFO "Coordinated health=$(jq -r .health.healthStatus "$HH_RAM_ROOT/host-health-receipt.json"); daily freshness=$(jq -r .freshness <<< "$HC_DAILY_SNAPSHOT"). Scan completion and condition health are separate."
}
hh_delivered() {
    HH_STATE=$(jq -c --argjson now "$HH_NOW" '([.conditions|to_entries[]|select((.value.pending//"")!="")]|sort_by(if .value.severity=="critical" then 0 else 1 end,.key)|.[0:24]|map(.key)) as $ids | reduce $ids[] as $id (. ; .conditions[$id].pending=""|.conditions[$id].notifiedAt=$now)' <<< "$HH_STATE") || return 1
    HH_STATE=$(jq -c 'if has("hardware") then .hardware.pending=[] else . end' <<< "$HH_STATE") || return 1
    HH_PENDING_BODY='';HH_DIRTY=1;hh_save
}
hh_flush() {
    [[ "$HH_PREPARED" == 1 && -n "$HH_PENDING_BODY" ]] || return 0
    notify_unraid "$HH_PENDING_IMPORTANCE" 'Host health conditions changed' ''
}
# END HOST HEALTH PROBES


# Restricted SSH endpoint for the Pi. Reads only RAM/native status; does not
# initialize state, take the producer lock, acknowledge incidents or notify.
# SECTION: External status interface
# Return bounded saved health evidence for the independent Raspberry Pi monitor.
host_external_status() {
    local now boot uptime receipt='{}' file="${HH_FAST_RECEIPT:-/run/host-health-receipt.json}"
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id);uptime=$(cut -d. -f1 /proc/uptime)
    if [[ -f "$file" && ! -L "$file" && $(stat -c %u "$file") == "$EUID" && $(stat -c %h "$file") == 1 ]] &&
       jq -e '.schema==1 and (.observedAt|type)=="number"' "$file" >/dev/null 2>&1;then
        receipt=$(jq -c '{bootId,observedAt,status,activeConditions}' "$file") || receipt='{}'
    fi
    jq -nc --arg name "$(hostname)" --arg boot "$boot" --arg array "$(hh_array_state)" \
        --arg version "$SCRIPT_VERSION" --argjson epoch "$now" --argjson uptime "$uptime" --argjson receipt "$receipt" \
        '{schema:1,name:$name,bootId:$boot,epoch:$epoch,uptimeSeconds:$uptime,arrayState:$array,probeVersion:$version,fastWatchdog:$receipt}'
}

# BEGIN HOST HEALTH COORDINATION
# shellcheck shell=bash
# Coordinated health evidence; each producer retains incident ownership.
hc_owned_json() {
    local file="$1"
    [[ -f "$file" && ! -L "$file" && $(stat -c %u "$file" 2>/dev/null) == "$EUID" && $(stat -c %h "$file" 2>/dev/null) == 1 ]] || return 1
    (( $(stat -c %s "$file" 2>/dev/null || echo 9999999) <= 2097152 )) || return 1
    jq -e 'type=="object"' "$file" >/dev/null 2>&1
}

hc_device_identity() {
    local device="$1" base slot='' native='' model='' serial='' suffix='' label row
    base=${device#/dev/}
    if [[ "$device" =~ ^/dev/(sd[a-z]+|nvme[0-9]+n[0-9]+)$ ]];then
        row=$(awk -F= -v wanted="$base" '
          function emit(){if(dev==wanted && slot!="flash"){matches++;result=slot "|" identity}}
          /^\[/{emit();slot=$0;gsub(/[\[\]"\r]/,"",slot);dev=identity="";next}
          {v=substr($0,index($0,"=")+1);gsub(/["\r]/,"",v)}
          $1=="device"{dev=v} $1=="id"{identity=v} END{emit();if(matches==1)print result}
        ' "${HH_DISKS_INI:-/var/local/emhttp/disks.ini}" 2>/dev/null) || row=''
        IFS='|' read -r slot native <<< "$row"
        [[ "$slot" =~ ^[A-Za-z0-9_.-]+$ ]] || slot=''
        if [[ -n "$native" && "$native" == *_* ]];then model=${native%_*};serial=${native##*_};fi
        if [[ -z "$model" && -r "${HH_SYS_ROOT:-/sys}/class/block/$base/device/model" ]];then
            model=$(head -c 256 "${HH_SYS_ROOT:-/sys}/class/block/$base/device/model" 2>/dev/null) || model=''
        fi
        model=$(printf '%s' "$model" | LC_ALL=C tr -cd '[:print:]' | sed -E 's/_/ /g;s/[[:space:]]+/ /g;s/^[[:space:]]+//;s/[[:space:]]+$//');model=${model:0:96}
        serial=$(printf '%s' "$serial" | LC_ALL=C tr -cd '[:alnum:]-');suffix=${serial: -6}
    fi
    label="$device"
    if [[ -n "$slot" || -n "$model" || -n "$suffix" ]];then
        label="${slot:-slot unverified} | ${model:-model unavailable} | serial ${suffix:+...}${suffix:-unavailable} ($device)"
    fi
    jq -nc --arg device "$device" --arg slot "$slot" --arg model "$model" --arg serial "$suffix" --arg label "$label" \
      '{device:$device,slot:$slot,model:$model,serialSuffix:$serial,label:$label}'
}

hc_device_label() {
    hc_device_identity "$1" | jq -r .label
}

hc_daily_snapshot() {
    local now="$1" file="${HC_DAILY_RECEIPT:-/mnt/vault/cloud/logs/script/host_health_monitor/receipts/monitor_receipt.json}" schedule="${HC_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}"
    local old='{}' evidence='{}' plan=unknown cron='' due='{"valid":false}' boot
    boot=$(cat "${HH_PROC_ROOT:-/proc}/sys/kernel/random/boot_id") || return 1
    if hc_owned_json "$schedule";then
        plan=$(jq -r '[to_entries[]|select(.key|endswith("/host_health_monitor/script"))][0].value.frequency // "absent"' "$schedule")
        if [[ "$plan" == custom ]];then
            cron=$(jq -r '[to_entries[]|select(.key|endswith("/host_health_monitor/script"))][0].value.custom // ""' "$schedule")
            due=$(hh_cron_last_due "$cron" "$now") || due='{"valid":false}'
            plan=enabled
        elif [[ "$plan" == absent || "$plan" == never || "$plan" == disabled || "$plan" == manual ]];then plan=disabled
        else plan=unknown;fi
    fi
    if hc_owned_json "$file";then
        old=$(cat "$file")
        if jq -e --argjson now "$now" '.healthEvidence.schema==1 and (.healthEvidence.observedAt|type)=="number" and .healthEvidence.observedAt>0 and .healthEvidence.observedAt<=$now+60 and (.healthEvidence.bootId|type)=="string" and (.healthEvidence.findings|type)=="array" and (.healthEvidence.findings|length)<=256 and all(.healthEvidence.findings[];(.id|type)=="string" and (.severity|IN("warning","critical")) and (.title|type)=="string" and (.detail|type)=="string" and (.action|type)=="string")' <<< "$old" >/dev/null;then
            evidence=$(jq -c .healthEvidence <<< "$old")
        fi
    fi
    jq -nc --argjson evidence "$evidence" --argjson producer "$old" --argjson due "$due" --arg plan "$plan" --arg boot "$boot" --argjson now "$now" '
      ($evidence.observedAt//0) as $at | ($due.dueEpoch//0) as $deadline |
      (if $plan=="disabled" then "NOT_SCHEDULED"
       elif $plan!="enabled" or ($due.valid//false)!=true then "UNVERIFIED"
       elif ($at>0 and $evidence.bootId==$boot and $at >= $deadline and $now-$at<=129600) then "CURRENT"
       elif $now<=$deadline+7200 then "AWAITING_SCHEDULED_COMPLETION" else "STALE" end) as $freshness |
      ($producer.maintenance.lastOperationalCompleteEpoch//0) as $operational |
      (if $plan=="disabled" then "NOT_SCHEDULED"
       elif $plan!="enabled" or ($due.valid//false)!=true then "UNVERIFIED"
       elif $operational>0 and $operational<=$now+60 and $operational>=$deadline and $evidence.bootId==$boot then "CURRENT"
       elif $now<=$deadline+7200 then "AWAITING_SCHEDULED_COMPLETION"
       elif ($producer|has("maintenance")) then (if $operational==0 and ($producer.maintenance.lastAttemptEpoch//0)==0 then "UNVERIFIED" else "STALE" end) else "UNCLASSIFIED_LEGACY" end) as $maintenanceFreshness |
      {freshness:$freshness,schedule:$plan,dueEpoch:$deadline,observedAt:$at,runPurpose:($producer.runPurpose//"unclassified legacy"),
       maintenance:{freshness:$maintenanceFreshness,lastAttemptEpoch:($producer.maintenance.lastAttemptEpoch//0),lastOperationalCompleteEpoch:$operational,status:($producer.maintenance.status//"unverified"),verifiedScrubResults:($producer.maintenance.verifiedScrubResults//[])},executionStatus:($producer.status//"unknown"),
       findings:(if $freshness=="NOT_SCHEDULED" then [] else ($evidence.findings//[]) end),coverage:($evidence.coverage//null),thresholds:($evidence.thresholds//{}),
       delivery:($producer.notification//"unknown")}'
}

hc_probe_action() {
    case "$1" in
      cpu:*|disk-temperature:*) printf 'Inspect cooling and airflow; reduce load if overheating persists. No cooling or hardware settings were changed.';;
      mount:*) printf 'Check native Unraid device and mount status. No remount or repair was attempted.';;
      btrfs:*) printf 'Check pool capacity, member availability and filesystem errors. No balance or repair was attempted.';;
      space:*|inodes:*) printf 'Review the affected filesystem and free space deliberately. No files were deleted.';;
      memory) printf 'Identify sustained memory consumers and check recent OOM events. No application was restarted.';;
      gpu:*) printf 'Inspect the GPU driver, device mapping and recent kernel faults; no reset or driver reload was attempted.';;
      network:*) printf 'Check the LAN interface, cable and switch. No network settings were changed.';;
      monitor:daily-health) printf 'Check the daily User Script execution and retained completion evidence. No disk test or backup was forced.';;
      *) printf 'Review the reported evidence and restore the affected collector or service. No automatic repair was attempted.';;
    esac
}

hc_daily_probe() {
    HC_DAILY_SNAPSHOT=$(hc_daily_snapshot "$HH_NOW") || HC_DAILY_SNAPSHOT='{"freshness":"UNVERIFIED","executionStatus":"unverified","findings":[],"thresholds":{}}'
    local freshness severity=ok detail
    freshness=$(jq -r .freshness <<< "$HC_DAILY_SNAPSHOT")
    case "$freshness" in
      STALE|UNVERIFIED) severity=warning;;
      AWAITING_SCHEDULED_COMPLETION) severity=unknown;;
      NOT_SCHEDULED) severity=deferred;;
    esac
    if [[ "$freshness" == CURRENT ]] && jq -e '.executionStatus=="incomplete"' <<< "$HC_DAILY_SNAPSHOT" >/dev/null;then severity=warning;fi
    if [[ "$severity" == ok ]] && jq -e '.maintenance.freshness=="UNVERIFIED"' <<< "$HC_DAILY_SNAPSHOT" >/dev/null;then severity=unknown;fi
    if jq -e '.maintenance.freshness=="STALE" or .maintenance.status=="incomplete"' <<< "$HC_DAILY_SNAPSHOT" >/dev/null;then severity=warning;fi
    detail=$(jq -r '"Daily collector freshness=\(.freshness); latest execution=\(.executionStatus); retained disk findings=\(.findings|length). Last completed collection="+(.observedAt|tostring)+"; maintenance assessment="+(.maintenance.freshness//"unverified")+". Findings remain owned by the daily monitor; schedule grace=2h."' <<< "$HC_DAILY_SNAPSHOT")
    hh_observe monitor:daily-health "$severity" 'Daily disk monitoring' "$detail" 2
}

hc_disk_temperatures() {
    local file="${HH_DISKS_INI:-/var/local/emhttp/disks.ini}" stamp slot dev native_id temp rota kind warn crit severity id label count=0
    stamp=$(stat -c %Y "$file" 2>/dev/null) || stamp=0
    if [[ ! "$stamp" =~ ^[0-9]+$ ]] || ((stamp>HH_NOW+60 || HH_NOW-stamp>900));then
        hh_observe monitor:disk-temperatures warning 'Native disk temperatures unavailable' 'Unraid disk metadata is missing or older than 15 minutes; no SMART read or disk wake was performed.' 3
        return
    fi
    local limits='{}' mover=inactive
    if pgrep -f '^/bin/bash /usr/local/sbin/mover|^/usr/local/sbin/mover' >/dev/null 2>&1;then mover=active;fi
    if [[ ${HC_DAILY_SNAPSHOT:-} != '' ]];then limits=$(jq -c '.thresholds//{}' <<< "$HC_DAILY_SNAPSHOT");fi
    while IFS=$'\t' read -r slot dev native_id temp;do
        [[ "$dev" =~ ^(sd[a-z]+|nvme[0-9]+n[0-9]+)$ && -n "$native_id" && "$native_id" != none ]] || continue
        label=$(hc_device_label "/dev/$dev")
        id="disk-temperature:$(printf '%s' "$native_id"|sha256sum|cut -c1-24)";count=$((count+1))
        if [[ "$dev" == nvme* ]];then kind=nvme;warn=70;crit=80
        else
            rota=$(cat "${HH_SYS_ROOT:-/sys}/class/block/$dev/queue/rotational" 2>/dev/null) || rota=''
            case "$rota" in 0) kind=ssd;warn=65;crit=70;;1) kind=hdd;warn=55;crit=60;;*) hh_observe "$id" unknown "Disk temperature $label" 'Device type could not be verified; no threshold guessed.';continue;;esac
        fi
        local w c
        w=$(jq -r --arg kind "$kind" '.[$kind].warning//empty' <<< "$limits");c=$(jq -r --arg kind "$kind" '.[$kind].critical//empty' <<< "$limits")
        if [[ "$w" =~ ^[0-9]+$ && "$c" =~ ^[0-9]+$ ]] && ((w>=20 && c>=w && c<=120));then warn=$w;crit=$c;fi
        if [[ ! "$temp" =~ ^[0-9]+$ ]] || ((temp<=0 || temp>=150));then
            hh_observe "$id" deferred "Disk temperature $label" 'No current native temperature, commonly because the disk is sleeping. No healthy sample inferred and no disk woken.'
            continue
        fi
        severity=ok;((temp>=warn)) && severity=warning;((temp>=crit)) && severity=critical
        # Early warmth is visible in console/state only. Active incidents need
        # fresh readings at least 5 C below warning for a sustained cooldown.
        if [[ "$severity" == ok ]] && jq -e --arg id "$id" '.conditions[$id].active==true and .conditions[$id].thermalPolicy==1' <<< "$HH_STATE" >/dev/null && ((temp>warn-5));then severity=warning;fi
        local advisory=''
        ((temp>=warn-5 && temp<warn)) && advisory=' Early heat advisory (log only unless an overheating incident is still cooling).'
        hh_observe "$id" "$severity" "Disk temperature $label" "$slot ($dev): ${temp}C; warning=${warn}C, critical=${crit}C; Mover=$mover.$advisory No SMART polling or disk wake." 1 "$stamp"
        HH_OBSERVATIONS=$(jq -c --arg id "$id" --arg device "/dev/$dev" --arg mover "$mover" --argjson temp "$temp" --argjson warn "$warn" --argjson crit "$crit" 'map(if .id==$id then .+{device:$device,thermalPolicy:1,temperature:$temp,warningTemperature:$warn,criticalTemperature:$crit,mover:$mover} else . end)' <<< "$HH_OBSERVATIONS")
        # A daily fallback incident keeps its recovery ownership until confirmed.
        if [[ ${HC_DAILY_SNAPSHOT:-} != '' ]] && jq -e --arg device "/dev/$dev" '.freshness=="CURRENT" and any(.findings[]?;.device==$device and (.id|endswith("|temp")))' <<< "$HC_DAILY_SNAPSHOT" >/dev/null;then
            HH_OBSERVATIONS=$(jq -c --arg id "$id" 'map(if .id==$id then .+{delegated:true} else . end)' <<< "$HH_OBSERVATIONS")
        fi
    done < <(awk -F= '
      function emit(){if(dev!="" && slot!="flash")print slot"\t"dev"\t"(id==""?"none":id)"\t"(temp==""?"*":temp)}
      /^\[/{emit();slot=$0;gsub(/[\[\]"]/,"",slot);dev=id=temp="";next}
      {v=substr($0,index($0,"=")+1);gsub(/^"|"$/,"",v)} $1=="device"{dev=v}$1=="id"{id=v}$1=="temp"{temp=v} END{emit()}' "$file")
    if ((count==0));then hh_observe monitor:disk-temperatures unknown 'Native disk temperature coverage' 'No eligible device identities found in current Unraid metadata.'
    else hh_observe monitor:disk-temperatures ok 'Native disk temperature coverage' "$count device(s) inventoried; sleeping/unverified readings are deferred explicitly.";fi
}

hc_combined_health() {
    local observations="$1" state="$2" now="$3" daily active storage
    daily=${HC_DAILY_SNAPSHOT:-};[[ -n "$daily" ]] || daily=$(hc_daily_snapshot "$now") || daily='{"freshness":"UNVERIFIED","executionStatus":"unverified","findings":[]}'
    active=$(jq -c '[.conditions|to_entries[]|select(.value.active)|{id:.key,severity:.value.severity,title:.value.title,detail:.value.detail,pending:(.value.pending//""),source:"host_health_watchdog"}]' <<< "$state") || return 1
    local previous="${HC_FAST_RECEIPT:-${HH_RAM_ROOT:-/run}/host-health-receipt.json}" cached='[]'
    if jq -e '.freshness|IN("UNVERIFIED","STALE")' <<< "$daily" >/dev/null && hc_owned_json "$previous";then
        cached=$(jq -c --arg boot "$(cat /proc/sys/kernel/random/boot_id)" 'if .bootId==$boot then (.health.daily.findings//[]) else [] end' "$previous") || cached='[]'
        daily=$(jq -c --argjson cached "$cached" 'if (.findings|length)==0 and ($cached|type)=="array" then .findings=$cached|.cachedUnverified=true else . end' <<< "$daily") || return 1
    fi
    storage=$(hc_storage_snapshot "$now") || return 1
    jq -nc --argjson storage "$storage" --argjson daily "$daily" --argjson active "$active" --argjson observations "$observations" --argjson now "$now" '
      {schema:1,observedAt:$now,daily:$daily,fastFindings:$active,storage:$storage,
       healthStatus:(if any($active[];.severity=="critical") or any($daily.findings[];.severity=="critical") then "CRITICAL"
        elif ($active|length)>0 or ($daily.findings|length)>0 or ($storage.openXfsSources|length)>0 then "ATTENTION"
        elif ($storage.evidenceVerified|not) or $storage.executionStatus=="FAILED" or ($storage.fresh|not) or ($daily.freshness|IN("STALE","UNVERIFIED")) or any($observations[];.severity=="unknown") then "UNVERIFIED" elif any($observations[];(.severity|IN("warning","critical")) and (.delegated//false|not)) then "CONFIRMING" else "OK" end),
       coverage:{partial:(any($observations[];.severity|IN("unknown","deferred","unsupported")) or (($daily.coverage.smart.deferred//0)>0) or (($daily.coverage.smart.unverified//0)>0) or (($daily.coverage.smart.neverSampled//0)>0)),observations:($observations|length),unverified:([$observations[]|select(.severity=="unknown")]|length),deferred:([$observations[]|select(.severity=="deferred")]|length),unsupported:([$observations[]|select(.severity=="unsupported")]|length)}}'
}

hc_notification_context() {
    local now="$1" daily="${HC_DAILY_SNAPSHOT:-}"
    [[ -n "$daily" ]] || daily=$(hc_daily_snapshot "$now") || daily='{"freshness":"UNVERIFIED","findings":[]}'
    jq -r 'if .freshness=="NOT_SCHEDULED" then empty elif (.freshness // "UNVERIFIED")!="CURRENT" then
      "Coverage: daily disk evidence "+(.freshness // "UNVERIFIED")+"; check its schedule and last completion."
      elif (.findings|length)>0 then "Related disk findings: "+(.findings|length|tostring)+"; the daily monitor owns their alerts and recovery."
      else empty end' <<<"$daily"
}

hc_storage_snapshot() {
    local allowance=1200
    if declare -F sd_freshness >/dev/null;then allowance=$(sd_freshness host_health_watchdog 1200 120 1200);fi
    local now="$1" file="${SYSLOG_INCIDENT_ROOT:-/mnt/vault/cloud/logs/script/host_health_watchdog}/state/incidents.json" events='[]' xfs='[]' heartbeat=0
    local ledger="${XFS_INCIDENT_FILE:-/boot/config/plugins/user.scripts/scripts/host_health_watchdog/xfs_faults.tsv}" verified=true
    if hc_owned_json "$file";then
        events=$(jq -ce --argjson now "$now" '[.incidents|to_entries[]?|select(.value.severity=="CRITICAL" and .value.lastSeen>=$now-86400 and .value.lastSeen<=$now+60)|{id:.key,observedAt:.value.lastSeen,evidence:.value.example,kind:"historical_event_not_proof_of_current_fault"}]|sort_by(.observedAt)|reverse|.[0:24]' "$file") || { events='[]';verified=false; }
    elif [[ -e "$file" ]];then verified=false
    fi
    if [[ -f "$ledger" && ! -L "$ledger" && -O "$ledger" ]];then
        xfs=$(jq -Rn '[inputs|split("\t")|select((.[0]|test("^[A-Za-z0-9_.-]+$")) and (.[1]|test("^[0-9]+$")))|{source:.[0],firstObserved:(.[1]|tonumber),action:"Review XFS shutdown/corruption evidence; --ack-xfs clears a reviewed marker and does not repair the filesystem."}]' "$ledger") || { xfs='[]';verified=false; }
    fi
    file="${HC_SYSLOG_HEARTBEAT:-${STATE_DIR:-/tmp/host_health_watchdog_state}/storage-watch.epoch}"
    if [[ -f "$file" && ! -L "$file" && -O "$file" ]];then read -r heartbeat < "$file" || heartbeat=0;fi
    [[ "$heartbeat" =~ ^[0-9]+$ ]] || heartbeat=0
    jq -nc --argjson verified "$verified" --argjson events "$events" --argjson xfs "$xfs" --argjson allowance "$allowance" --argjson heartbeat "$heartbeat" --argjson now "$now" --arg execution "${HC_SYSLOG_RUN_STATUS:-NOT_COLLECTED_THIS_INVOCATION}" '{evidenceVerified:$verified,executionStatus:$execution,lastSuccessfulScanEpoch:$heartbeat,fresh:($heartbeat>0 and $heartbeat<=$now+60 and $heartbeat>=$now-$allowance),recentCriticalEvents:$events,openXfsSources:$xfs}'
}

hc_time_label() {
    local epoch="${1:-0}"
    if [[ "$epoch" =~ ^[1-9][0-9]*$ ]];then date -d "@$epoch" '+%Y-%m-%d %H:%M:%S %Z' 2>/dev/null || printf 'unverified';else printf 'not recorded';fi
}

hc_print_status() {
    local file="${HC_FAST_RECEIPT:-/run/host-health-receipt.json}" now boot fast_time disk_time maintenance_time oldest_time
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id)
    if ! hc_owned_json "$file" || ! jq -e --arg boot "$boot" --argjson now "$now" '.bootId==$boot and .observedAt<=$now+60 and .observedAt>=$now-900 and .health.schema==1' "$file" >/dev/null;then
        printf 'Host health: UNVERIFIED\nNo current same-boot coordinated receipt. No probes, state changes or notifications performed.\n';return 0
    fi
    fast_time=$(hc_time_label "$(jq -r '.observedAt' "$file")")
    disk_time=$(hc_time_label "$(jq -r '.health.daily.observedAt//0' "$file")")
    maintenance_time=$(hc_time_label "$(jq -r '.health.daily.maintenance.lastOperationalCompleteEpoch//0' "$file")")
    oldest_time=$(hc_time_label "$(jq -r '.health.daily.coverage.smart.oldestFreshEpoch//0' "$file")")
    jq -r --arg fast "$fast_time" --arg disk "$disk_time" --arg maintenance "$maintenance_time" --arg oldest "$oldest_time" '
      def partial: (.health.coverage.partial//false) or (.health.coverage.deferred//0)>0 or (.health.daily.coverage.smart.deferred//0)>0 or (.health.daily.coverage.smart.neverSampled//0)>0;
      "Host health: \(.health.healthStatus)"+(if .health.healthStatus=="OK" then "; no detected faults" else "" end)+(if partial then "; coverage partial" else "" end),
      "Fast probes observed: \($fast)",
      "Daily disk collection: \(.health.daily.freshness); observed \($disk); mode=\(.health.daily.runPurpose//"unclassified legacy")",
      "Maintenance assessment: \(.health.daily.maintenance.freshness//"UNCLASSIFIED_LEGACY"); latest execution=\(.health.daily.maintenance.status//"unverified"); last completed operational assessment: \($maintenance)",
      "An assessment completion is not proof that a native test or scrub completed.",
      "Fast active incidents: \(.health.fastFindings|length); disk findings: \(.health.daily.findings|length)",
      ([.observations[]?|select(.id|startswith("gpu:"))]|.[0:8][]|"GPU: \(.title) — \(.severity|ascii_upcase); \(.detail)"),
      "Fast coverage: unverified=\(.health.coverage.unverified), deferred=\(.health.coverage.deferred), unsupported=\(.health.coverage.unsupported//0)",
      "Disk coverage: \(.health.daily.coverage.inventory//0) inventoried; SMART read this collection=\(.health.daily.coverage.smart.fresh//0); deferred=\(.health.daily.coverage.smart.deferred//0); unverified=\(.health.daily.coverage.smart.unverified//0); never sampled=\(.health.daily.coverage.smart.neverSampled//0)",
      "Oldest retained SMART sample: \($oldest)",
      "Native tests: pending=\(.health.daily.coverage.tests.pending//0); overdue=\(.health.daily.coverage.tests.overdue//0); deferred=\(.health.daily.coverage.tests.deferrals//[]|length)",
      (.health.daily.coverage.devices[]?|select(.status!="observed")|"- \(.label//.device): \(.status); last successful read: \(if .lastSuccessfulReadEpoch>0 then (.ageSeconds/86400|floor|tostring)+" day(s) ago" else "never sampled" end). \(.reason) Next: \(.nextEligibleAttempt)"),
      "Syslog scan: \(.health.storage.executionStatus); freshness=\(.health.storage.fresh)",
      "Open XFS review markers: \(.health.storage.openXfsSources|length)",
      (.health.fastFindings[]?|"- [\(.severity|ascii_upcase)] \(.title): \(.detail)"),
      (.health.daily.findings[]?|"- [\(.severity|ascii_upcase)] \(if (.displayLabel//"")!="" then .displayLabel+": " else "" end)\(.title): \(.detail)\n  Action: \(.action)")' "$file"
}
# END HOST HEALTH COORDINATION

# SECTION: Run orchestration
# Dispatch status modes or collect incremental syslog and frequent host probes.
main() {
    local final_exit=0
    case "${1:-}" in
      --startup-observations)
        [[ $# == 1 ]] || return 2
        HH_NOW=$(date +%s);HH_BOOT=$(cat /proc/sys/kernel/random/boot_id);HH_STATE='{"conditions":{}}'
        HC_DAILY_SNAPSHOT=$(hc_daily_snapshot "$HH_NOW") || HC_DAILY_SNAPSHOT='{}'
        hh_collect startup || return 1
        jq -nc --arg boot "$HH_BOOT" --argjson now "$HH_NOW" --argjson observations "$HH_OBSERVATIONS" \
          '{schema:1,status:"COMPLETE",bootId:$boot,observedAt:$now,source:"direct-read-only",observations:$observations}'
        return;;
      --version) printf 'host_health_watchdog.sh %s\n' "$SCRIPT_VERSION"; return 0 ;;
      --help|-h) printf '%s\n' 'Usage: /bin/bash SCRIPT [--version|--help|--health-status|--external-status|--open-xfs|--ack-xfs SOURCE]' \
        'No arguments: collect host probes, print each observation and scan summary, process new syslog and log capacity, then deliver existing lifecycle notifications when due.' \
        '--startup-observations: bounded caller-owned read-only host collection; no daily maintenance, external SSH, syslog scan, state publication or notification.' \
        '--health-status reads the current coordinated health receipt; no scan, state change or notification.' \
        '--external-status reads native/RAM freshness for the external observer; no scan, state update or notification.' \
        '--open-xfs lists retained XFS incidents. --ack-xfs SOURCE removes one reviewed incident marker; it does not repair a filesystem.' \
        'Console output includes healthy, unverified and unsupported probes without changing email policy. See docs/user-scripts-cli.md in GitHub for all 18 scripts.';return 0;;
      --health-status) [[ $# == 1 ]] || return 2;hc_print_status;return;;
      --external-status) [[ $# == 1 ]] || return 2; host_external_status;return ;;
      ''|--open-xfs|--ack-xfs) ;;
      *) return 2 ;;
    esac
    local budget_scale
    budget_scale=$(sd_pressure_workers 2)
    if ((budget_scale==1));then
        SYSLOG_BATCH_MAX_LINES=$((SYSLOG_BATCH_MAX_LINES/2));((SYSLOG_BATCH_MAX_LINES>=100)) || SYSLOG_BATCH_MAX_LINES=100
        SYSLOG_FILTER_BUDGET_SECONDS=$((SYSLOG_FILTER_BUDGET_SECONDS/2));((SYSLOG_FILTER_BUDGET_SECONDS>=5)) || SYSLOG_FILTER_BUDGET_SECONDS=5
    fi
    exec 9>"$LOCK_FILE" || return 1
    flock -n 9 || { printf 'Another host health watchdog run is active; scan deferred.\n'; return 0; }

    # -----------------------------------------------------------------------
    # State initialization
    # -----------------------------------------------------------------------

    if ! ensure_dir "$STATE_DIR"; then
        printf '%s ERROR: Unable to create state directory: %s\n' \
            "$(date '+%Y-%m-%d %H:%M:%S')" \
            "$STATE_DIR"

        return 1
    fi

    trap 'rc=$?; if ! hh_flush;then rc=1;fi; cleanup_temp_files; exit "$rc"' EXIT
    case "${1:-}" in
        --open-xfs) xfs_incident_state list; return ;;
        --ack-xfs) [[ $# == 2 ]] || return 2; xfs_incident_state ack "$2"; return ;;
    esac


    if [[ -f /boot/config/plugins/user.scripts/scripts/host_startup_audit/script ]];then
      timeout --kill-after=2 35 bash /boot/config/plugins/user.scripts/scripts/host_startup_audit/script --retry-notification >/dev/null 2>&1 ||
        log HOST WARNING 'Startup audit notification retry remains pending; startup checks were not repeated'
    fi
    if ! hh_prepare;then
        log HOST ERROR 'Fast host checks or their RAM receipt failed; scan freshness will not advance'
        return 1
    fi
    hh_log_observations || return 1

    # -----------------------------------------------------------------------
    # Syslog validation
    # -----------------------------------------------------------------------

    if [ ! -f "$SYSLOG_FILE" ]; then
        log "PREFLIGHT" "ERROR" \
            "Syslog file does not exist: $SYSLOG_FILE"

        return 1
    fi

    if [ ! -r "$SYSLOG_FILE" ]; then
        log "PREFLIGHT" "ERROR" \
            "Syslog file is not readable: $SYSLOG_FILE"

        return 1
    fi

    if ! capture_current_syslog_state; then
        log "PREFLIGHT" "ERROR" \
            "Unable to capture syslog file state"

        return 1
    fi


    # -----------------------------------------------------------------------
    # New syslog errors
    # -----------------------------------------------------------------------

    if check_syslog_errors; then
        local heartbeat
        heartbeat=$(mktemp "$STATE_DIR/.storage-watch.XXXXXX") || return 1
        TEMP_FILES+=("$heartbeat")
        if ! date +%s >"$heartbeat" || ! mv -f -- "$heartbeat" "$STATE_DIR/storage-watch.epoch"; then
            final_exit=1
        fi
    else
        final_exit=1
    fi


    # -----------------------------------------------------------------------
    # /var/log utilization
    #
    # This deliberately runs even if a syslog error notification was sent.
    # -----------------------------------------------------------------------

    if ! syslog_critical_tail;then final_exit=1;fi
    if ! check_log_usage; then
        final_exit=1
    fi


    # -----------------------------------------------------------------------
    # Exit status
    # -----------------------------------------------------------------------

    HC_SYSLOG_RUN_STATUS=COMPLETED;((final_exit==0)) || HC_SYSLOG_RUN_STATUS=FAILED
    hh_save || final_exit=1
    usr_ops_incident_publish
    usr_ops_incident_context
    if hh_flush;then usr_ops_incident_ack;else final_exit=1;fi
    usr_ops_incident_publish
    if ((final_exit==0)) && hh_mount_info /mnt/vault | jq -e '.mounted and (.readOnly|not)' >/dev/null;then
        local receipt_root="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}" receipt
        mkdir -p "$receipt_root" || return 1
        receipt=$(mktemp "$receipt_root/.syslog-watchdog.XXXXXX") || return 1
        jq -n --arg boot "$(cat /proc/sys/kernel/random/boot_id)" --argjson at "$(date +%s)" --argjson host "$(jq '[.conditions[]|select(.active)]|length' <<< "$HH_STATE")" --argjson health "$(hc_combined_health "$HH_OBSERVATIONS" "$HH_STATE" "$(date +%s)")" '{health:$health,schema:1,name:"host_health_watchdog",activeHostConditions:$host,bootId:$boot,lastSuccessfulScanAt:$at,epoch:$at,status:"OK",scope:"Syslog, log capacity and fast host conditions checked; condition state is separate from successful scan freshness"}' >"$receipt" && chmod 600 "$receipt" && mv "$receipt" "$receipt_root/host_health_watchdog.json" || return 1
    fi
    [[ "${SYSLOG_BACKLOG:-false}" != true ]] || log SYSLOG INFO 'Bounded scan completed with unread backlog; next scheduled pass resumes from the last consumed line'
    return "$final_exit"
}


###############################################################################
# ENTRY POINT
###############################################################################

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi

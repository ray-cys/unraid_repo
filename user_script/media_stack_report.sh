#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="3.13.0"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'media_stack_report.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN SHARED PATH DISCOVERY
pd_query() {
    php -d auto_prepend_file= -d auto_append_file= /dev/stdin "$@" <<'PATH_DISCOVERY_PHP'
<?php
function pdFail($m){throw new RuntimeException($m);}
function pdPath($p){
 if(!is_string($p)||$p===''||$p[0]!=='/'||preg_match('/[\x00-\x1f|;]/',$p))pdFail('Invalid absolute path');
 $out=[];foreach(explode('/',$p) as $v){if($v===''||$v==='.')continue;if($v==='..')pdFail('Parent traversal prohibited');$out[]=$v;}
 return '/'.implode('/',$out);
}
function pdBelow($p,$r){return $p===$r||$r==='/'||str_starts_with($p,$r.'/');}
function pdExec($args){
 $pipes=[];$p=proc_open(array_merge(['timeout','--kill-after=1','10'],$args),[0=>['pipe','r'],1=>['pipe','w'],2=>['file','/dev/null','a']],$pipes);
 if(!is_resource($p))pdFail('Docker inventory command unavailable');fclose($pipes[0]);$s=stream_get_contents($pipes[1],8388609);fclose($pipes[1]);$rc=proc_close($p);
 if($rc!==0||strlen($s)>8388608)pdFail('Docker inventory unavailable or oversized');return $s;
}
function pdInventory($all,$container){
 if($all){$ids=trim(pdExec(['docker','ps','-aq']));$list=$ids===''?[]:preg_split('/\s+/',$ids);}
 else $list=[$container];
 if(!$list)return [];
 // Filter before returning; credentials from Config.Env never leave this process.
 $raw=pdExec(array_merge(['docker','inspect'],$list));$objects=json_decode($raw,true,512,JSON_THROW_ON_ERROR);
 if(!is_array($objects)||count($objects)!==count($list))pdFail('Incomplete Docker inventory');
 if($all){$after=trim(pdExec(['docker','ps','-aq']));$next=$after===''?[]:preg_split('/\s+/',$after);sort($list);sort($next);if($list!==$next)pdFail('Docker inventory changed during discovery');}
 foreach($objects as $c)if(!is_array($c['Mounts']??null)||!is_string($c['Name']??null))pdFail('Invalid Docker mount inventory');
 return $objects;
}
function pdMounted($host){
 // Match Linux mount metadata directly: no stat/realpath of library media.
 if(!str_starts_with($host,'/mnt/'))return;
 $lines=@file('/proc/self/mountinfo',FILE_IGNORE_NEW_LINES);if($lines===false)pdFail('Host mount inventory unavailable');$best='';
 foreach($lines as $line){$fields=explode(' ',$line);if(count($fields)<6)continue;
  $mount=strtr($fields[4],['\\040'=>' ','\\134'=>'\\']);
  if(pdBelow($host,$mount)&&strlen($mount)>strlen($best))$best=$mount;
 }
 if(!str_starts_with($best,'/mnt/'))pdFail('Required host source mount unavailable: '.$host);
}
function pdMap($c,$native){
 $native=pdPath($native);$best=null;$length=-1;
 foreach($c['Mounts'] as $m){$d=pdPath($m['Destination']);if(!pdBelow($native,$d))continue;
  if(strlen($d)===$length)pdFail('Ambiguous Docker mount at '.$d);
  if(strlen($d)>$length){$best=$m;$length=strlen($d);}}
 if($best===null||($best['Type']??'')!=='bind')pdFail('No verified host bind mapping for '.$native);
 $host=pdPath(rtrim($best['Source'],'/').'/'.ltrim(substr($native,$length),'/'));pdMounted($host);return $host;
}
function pdIni($file){
 if(!is_file($file)||!is_readable($file)||is_link($file)||filesize($file)>8388608)pdFail('Native configuration missing/unreadable: '.$file);
 $lines=file($file,FILE_IGNORE_NEW_LINES);if($lines===false)pdFail('Native configuration cannot be read');$section='';$sub='';$data=[];
 foreach($lines as $line){$s=trim($line);if($s===''||$s[0]==='#'||$s[0]===';')continue;
  if(preg_match('/^\[\[([^\]]+)\]\]$/D',$s,$m)){$sub=$m[1];continue;}
  if(preg_match('/^\[([^\]]+)\]$/D',$s,$m)){$section=$m[1];$sub='';continue;}
  if(!str_contains($s,'='))continue;[$k,$v]=explode('=',$s,2);$k=trim($k);$v=trim($v);
  if(strlen($v)>=2&&(($v[0]==='"'&&str_ends_with($v,'"'))||($v[0]==="'"&&str_ends_with($v,"'"))))$v=substr($v,1,-1);
  if($sub==='')$data[$section][$k]=$v;else $data[$section][$sub][$k]=$v;
 }
 return $data;
}
function pdConfig($c,$names){foreach($names as $name){$p=pdMap($c,$name);if(is_file($p))return [$p,pdIni($p)];}pdFail('Native configuration file not found for '.ltrim($c['Name'],'/'));}
function pdCommon($paths){if(!$paths)pdFail('No native library roots');$base=$paths[0];foreach($paths as $p)while(!pdBelow($p,$base)){$base=dirname($base);if($base==='/')pdFail('Library roots have no safe common root');}return $base;}
try{
 $mode=$argv[1]??'';$name=$argv[2]??'';$arg=$argv[3]??'';
 if($mode==='ram'){
  $root=pdPath($name);$bindings=[];
  foreach(pdInventory(true,'') as $c)foreach($c['Mounts'] as $m){if(($m['Type']??'')!=='bind')continue;$s=pdPath($m['Source']);if($s===$root||!pdBelow($s,$root))continue;
   $relative=substr($s,strlen($root)+1);$app=explode('/',$relative)[0];if(!preg_match('/^[A-Za-z0-9][A-Za-z0-9._-]*$/D',$app))pdFail('Invalid RAM-log application directory');
   $bindings[]=['container'=>ltrim($c['Name'],'/'),'hostPath'=>$s,'directory'=>$app,'containerPath'=>pdPath($m['Destination'])];}
  usort($bindings,fn($a,$b)=>strcmp($a['hostPath'].'|'.$a['container'],$b['hostPath'].'|'.$b['container']));
  $result=['schema'=>1,'complete'=>true,'observedAt'=>time(),'root'=>$root,'bindings'=>$bindings];
 }else{
  $c=pdInventory(false,$name)[0];$maps=[];foreach($c['Mounts'] as $m)$maps[]=['type'=>$m['Type'],'host'=>($m['Type']==='bind'?pdPath($m['Source']):null),'native'=>pdPath($m['Destination'])];
  $result=['schema'=>1,'observedAt'=>time(),'container'=>ltrim($c['Name'],'/'),'mappings'=>$maps];
  if($mode==='map'){$result['hostPath']=pdMap($c,$arg);$result['nativePath']=pdPath($arg);}
  elseif($mode==='reverse'){
   $host=pdPath($arg);pdMounted($host);$candidates=[];$longest=-1;
   foreach($maps as $m){if($m['type']!=='bind'||!pdBelow($host,$m['host']))continue;$n=strlen($m['host']);if($n>$longest){$candidates=[];$longest=$n;}if($n===$longest)$candidates[]=pdPath(rtrim($m['native'],'/').'/'.ltrim(substr($host,$n),'/'));}
   $candidates=array_values(array_unique($candidates));if(count($candidates)!==1)pdFail('Host path has no unique native container mapping');$result['nativePath']=$candidates[0];
  }
  elseif($mode==='sab'){
   [$file,$ini]=pdConfig($c,['/config/sabnzbd.ini','/config/sabnzbd/sabnzbd.ini']);$misc=$ini['misc']??[];$paths=[];
   foreach(['download_dir','complete_dir','backup_dir','nzb_backup_dir'] as $key){$v=trim($misc[$key]??'');if($v===''||$v[0]!=='/')pdFail('SAB native '.$key.' is not an explicit absolute path; no relative-path guessing');$paths[$key]=['native'=>pdPath($v),'host'=>pdMap($c,$v)];}
   $categories=[];foreach($ini['categories']??[] as $cat=>$data){if(!is_array($data))continue;$v=trim($data['dir']??'');$base=$paths['complete_dir']['native'];
    // SAB's trailing * changes its per-job layout. Keep that suffix out of
    // directory translation; cleanup still proves exact native job ownership.
    $star=str_ends_with($v,'*');if($star)$v=rtrim(substr($v,0,-1),'/');
    $native=$v===''?$base:($v[0]==='/'?$v:$base.'/'.$v);$native=pdPath($native);
    $categories[$cat]=['native'=>$native,'host'=>pdMap($c,$native),'appendJobName'=>!$star];}
   $result+=['configFile'=>$file,'paths'=>$paths,'categories'=>$categories];
  }elseif($mode==='qbittorrent'){
   [$file,$ini]=pdConfig($c,['/config/config/qBittorrent.conf','/config/qBittorrent/qBittorrent.conf','/config/qBittorrent/config/qBittorrent.conf']);$paths=[];
   $keys=['save'=>[['BitTorrent','Session\\DefaultSavePath'],['Preferences','Downloads\\SavePath']], 'incomplete'=>[['BitTorrent','Session\\TempPath'],['Preferences','Downloads\\TempPath']], 'webui'=>[['WebUI','RootFolder'],['Preferences','WebUI\\RootFolder']]];
   foreach($keys as $label=>$choices){$v='';foreach($choices as [$section,$key]){foreach([$key,str_replace('\\','\\\\',$key)] as $candidate){if(!empty($ini[$section][$candidate])){$v=$ini[$section][$candidate];break 2;}}}
    if($v!==''){
     $v=pdPath($v);
     try{$host=pdMap($c,$v);}catch(RuntimeException $e){
      if($label!=='webui')throw $e;
      try{$resolved=pdPath(trim(pdExec(['docker','exec',$name,'readlink','-f',$v])));$host=pdMap($c,$resolved);$v=$resolved;}
      catch(Throwable $ignored){$result['webuiUnsupported']='Configured frontend has no verified persistent host mapping';continue;}
     }
     $paths[$label]=['native'=>$v,'host'=>$host];
    }}
   if(!isset($paths['save'],$paths['incomplete']))pdFail('qBittorrent native completed/incomplete paths unavailable');
   $categoryFile=dirname($file).'/categories.json';$categoryParents=[];
   if(is_file($categoryFile)){
    if(is_link($categoryFile)||filesize($categoryFile)>2097152)pdFail('Invalid qBittorrent category inventory');
    $categories=json_decode(file_get_contents($categoryFile),true,512,JSON_THROW_ON_ERROR);
    foreach($categories as $category){$save=$category['save_path']??'';if($save!=='')$categoryParents[]=dirname(pdPath($save));}
   }
   $complete=$categoryParents?pdCommon($categoryParents):$paths['save']['native'];
   if(!pdBelow($paths['save']['native'],$complete))pdFail('qBittorrent categories/default save path do not establish one completed tree');
   $paths['complete_root']=['native'=>$complete,'host'=>pdMap($c,$complete)];
   $mount=null;$len=-1;foreach($maps as $m)if($m['type']==='bind'&&pdBelow($complete,$m['native'])&&pdBelow($paths['incomplete']['native'],$m['native'])&&strlen($m['native'])>$len){$mount=$m;$len=strlen($m['native']);}
   if($mount===null||$complete===$mount['native'])pdFail('No safe shared data mount/completed tree');
   $paths['data_root']=['native'=>$mount['native'],'host'=>$mount['host']];
   $result+=['configFile'=>$file,'configRoot'=>pdMap($c,'/config'),'paths'=>$paths];
  }elseif($mode==='arr'){
   $folders=json_decode($arg,true,512,JSON_THROW_ON_ERROR);if(!is_array($folders)||!array_is_list($folders)||count($folders)===0)pdFail('No complete native Arr library roots');$roots=[];
   foreach($folders as $row){$native=pdPath($row['path']??'');$host=pdMap($c,$native);if(in_array($host,['/','/mnt','/mnt/user','/mnt/cache','/mnt/vault','/boot'],true))pdFail('Native library root is too broad');$roots[]=['native'=>$native,'host'=>$host];}
   usort($roots,fn($a,$b)=>strcmp($a['native'],$b['native']));$result+=['roots'=>$roots,'commonHostRoot'=>pdCommon(array_column($roots,'host')),'commonNativeRoot'=>pdCommon(array_column($roots,'native'))];
  }else pdFail('Unknown discovery operation');
 }
 echo json_encode($result,JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR)."\n";
}catch(Throwable $e){$message=$e instanceof RuntimeException?$e->getMessage():'Native path discovery input invalid';echo json_encode(['schema'=>1,'error'=>$message],JSON_UNESCAPED_SLASHES)."\n";exit(1);}
PATH_DISCOVERY_PHP
}

pd_record() {
    local file="$1" kind="$2" json="$3" next old='' current
    [[ -d "${file%/*}" && ! -L "$file" ]] || return 1
    jq -e '.schema==1 and (.error|not)' <<<"$json" >/dev/null || return 1
    if [[ -f "$file" ]];then jq -e '.schema==1 and (.sources|type)=="object"' "$file" >/dev/null || return 1;old=$(jq -cS --arg kind "$kind" '.sources[$kind] // {}|del(.observedAt)' "$file");fi
    current=$(jq -cS 'del(.observedAt)' <<<"$json") || return 1
    [[ "$old" != "$current" ]] || return 0
    next=$(mktemp "${file%/*}/.path-discovery.XXXXXX") || return 1
    if [[ -f "$file" ]];then cp "$file" "$next";else printf '{"schema":1,"sources":{}}' >"$next";fi
    if ! jq --arg kind "$kind" --argjson record "$json" '.sources[$kind]=$record' "$next" >"$next.new" || ! chmod 600 "$next.new" || ! mv "$next.new" "$file";then rm -f "$next" "$next.new";return 1;fi
    rm -f "$next"
    if [[ "$old" != "$current" ]];then pd_notice "Verified path mappings changed: $kind; current native settings/Docker mounts recorded";fi
}

pd_notice(){ if declare -F usr_ops_log_line >/dev/null;then usr_ops_log_line INFO discovery "$*";else printf 'INFO: %s\n' "$*";fi; }
# END SHARED PATH DISCOVERY
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Review media application findings, health, integrity, cleanup, Plex database
#   maintenance, backup/restore protection and media-container updates in one weekly report.
# WORKFLOW: Read bounded native findings, watchdog catalogues, health state and maintenance,
#   backup, restore and update receipts. Group similar reasons with counts, examples and next
#   steps. Keep observed cleanup totals and two reports; render through Kometa or ImageMaid.
#   Discover the MetaFusion export through its installed bind mount; unknown paths remain
#   unverified.
# COORDINATION: Producers retain urgent alerts and corrective actions. The report consumes local
#   completion/verification evidence without waking ISS, scanning media or running updates;
#   backup/update coordination protects only active reporting and its renderer.
# LIMITS: Stale and unsupported evidence stays unverified. Backup execution, verified copy and
#   sampled restore are separate results. Only completed coordinator-verified installations
#   count as updated; candidate age does not prove a continuous lock.
# REPORTING: Send one bounded weekly grouped review; reserve space for each owner and rotate
#   overflow details. Report actual actions, unresolved outcomes and coverage limits; healthy
#   unchanged evidence remains quiet.
# Commands and side effects: docs/user-scripts-cli.md in ray-cys/unraid_repo.
# END CURRENT OPERATIONAL PURPOSE

stack_discover_findings() {
    local paths
    METAFUSION_PATH_DISCOVERY_ERROR=""
    [[ -z "$METAFUSION_FINDINGS_FILE" ]] || return 0
    if paths=$(pd_query map "$METAFUSION_CONTAINER" "$METAFUSION_FINDINGS_NATIVE_PATH");then
        METAFUSION_FINDINGS_FILE=$(jq -er .hostPath <<<"$paths") || return 1
        [[ "${1:-false}" == true ]] || pd_record "$STATE_DIR/path-discovery.json" metafusion "$paths" || return 1
    else
        METAFUSION_PATH_DISCOVERY_ERROR=$(jq -r '.error // "MetaFusion path unverified"' <<<"$paths")
        METAFUSION_FINDINGS_FILE=""
    fi
}

# shellcheck disable=SC2034
clearLog=true
arrayStarted=true
# Media application, maintenance, protection and update reporting.
# Existing User Scripts schedule is authoritative. Reads native findings and
# watchdog catalogues; producer applications own metadata/artwork maintenance.
# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="media_stack_report"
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

# BEGIN MEDIA NOTIFICATION PRESENTATION
# Presentation only. Delivery, severity, journals and automation remain producer-owned.
media_ops_notify() {
    local -a media_args=("$@")
    local i media_index=-1 media_importance=normal media_summary='' media_message='' media_rendered
    for ((i=0;i<${#media_args[@]};i++));do
      case "${media_args[$i]}" in
        -i) media_importance="${media_args[$((i+1))]:-normal}";;
        -d) media_summary="${media_args[$((i+1))]:-}";;
        -m) media_index=$((i+1));media_message="${media_args[$media_index]:-}";;
      esac
    done
    # Modern issue pages and intentionally complete weekly chunks already have
    # their own semantic renderer. Never truncate or reinterpret those bodies.
    if [[ "$media_message" != *'Finding:'* || "$media_message" != *'Recommended next step:'* ]] &&
       [[ "$media_message" != *$'\n  Findings:'* || "$media_message" != *$'\n  Next step:'* ]] &&
       [[ "$media_message" != 'Updates in this email:'* && "$media_message" != 'MEDIA STACK WEEKLY REVIEW'* ]];then
      media_rendered=$(jq -nr --arg profile "${OPS_SCRIPT_ID:-media}" --arg importance "$media_importance" --arg summary "$media_summary" --arg raw "$media_message" '
        def short($n): if length>$n then .[0:$n]+"…" else . end;
        ($raw|split("\n")|map(select(length>0))) as $lines |
        ($lines|map(select(test("^(Action:|Recovery:|No .* (started|performed|changed)|.* (preserved|retained|restored|skipped|not attempted))";"i")))|.[0:3]|join(" ")) as $actions |
        "Finding: "+($summary|short(220))+"\n"+($raw|short(1000))+
        "\nAction taken: "+(if $actions!="" then ($actions|short(500)) else "No additional corrective action is asserted by this notice." end)+
        "\nRecommended next step: "+(if $importance=="normal" then "No intervention indicated unless a pending condition is listed above."
          elif $profile=="media_cleanup" then "Review the stated blocker; the next daily run retries eligible work."
          elif $profile=="media_integrity_audit" then "Review the verifier/storage evidence; an unverified check alone does not authorize replacement."
          elif $profile=="media_plex_dbrepair" then "Review the database result and final Plex/container state before another maintenance attempt."
          else "Review the affected application or workflow and its stated blocker." end)') || media_rendered="$media_message"
      if ((media_index>=0));then media_args[$media_index]="$media_rendered";else media_args+=(-m "$media_rendered");fi
    fi
    usr_ops_notify "${media_args[@]}"
}

# END MEDIA NOTIFICATION PRESENTATION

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

usr_ops_append_log() {
    local file="$1" line="$2" max="${3:-2097152}" i
    [[ -d "${file%/*}" && ! -L "$file" ]] || return 1
    for i in 1 2;do [[ ! -L "$file.$i" ]] || return 1;done
    find "${file%/*}" -maxdepth 1 -type f \( -name "${file##*/}.1" -o -name "${file##*/}.2" \) -mtime +29 -delete || return 1
    if [[ -f "$file" ]] && (( $(stat -c %s "$file")+${#line}+1>max ));then
        rm -f "$file.2";[[ ! -f "$file.1" ]] || mv "$file.1" "$file.2";mv "$file" "$file.1" || return 1
    fi
    printf '%s\n' "$line" >>"$file"
}

usr_ops_execution_record() (
    local phase="$1" started="$2" pid="$3" rc="${4:-0}" process_start root="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}" file tmp now boot old='{}' status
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
    jq -n --argjson old "$old" --arg processStart "$process_start" --arg name "$OPS_SCRIPT_ID" --arg boot "$boot" --arg status "$status" --argjson started "$started" --argjson at "$now" --argjson pid "$pid" --argjson rc "$rc" \
      '$old+{schema:1,name:$name,boot:$boot,executionStatus:$status,startedAt:$started,observedAt:$at,pid:$pid,processStart:$processStart,lastExitCode:$rc} |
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
# BEGIN SCHEDULED EXECUTION SUPERVISOR
if [[ "${BASH_SOURCE[0]}" == "$0" && $# == 0 && "${USR_OPS_SUPERVISED:-}" != "$OPS_SCRIPT_ID" ]];then
    usr_ops_supervise "$0";exit $?
fi
# END SCHEDULED EXECUTION SUPERVISOR
set -uo pipefail
STATE_DIR="${STATE_DIR:-/mnt/vault/cloud/logs/script/media_stack_report}"
STATUS_DIR="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}"
NOTIFY_BIN="${NOTIFY_BIN:-/usr/local/emhttp/webGui/scripts/notify}"
# Weekly reporting is read-only; native applications own metadata/artwork work.
# No extra schedule: Sunday 11:55 Singapore time matches an existing invocation.
# Watchdog retains Kometa scope history and bounded 14-day scheduled-job reviews; native logs are not
# copied/reparsed here. Never infer a fix from a skipped collection or one clean run.
KOMETA_CONTAINER="${KOMETA_CONTAINER:-kometa}"
REPORT_FALLBACK_CONTAINER="${REPORT_FALLBACK_CONTAINER:-imagemaid}"
STACK_REPORT_RENDERER_LOCK_DIR="${STACK_REPORT_RENDERER_LOCK_DIR:-/run/media-stack-report-renderers}"
STACK_REPORT_RENDERER='not_selected'
WATCHDOG_STATE_FILE="${WATCHDOG_STATE_FILE:-/mnt/vault/cloud/logs/script/docker_service_watchdog/state.json}"
WEEKLY_REPORT_TIMEZONE="${WEEKLY_REPORT_TIMEZONE:-Asia/Singapore}"
WEEKLY_REPORT_WEEKDAY="${WEEKLY_REPORT_WEEKDAY:-7}" # Monday=1, Sunday=7.
WEEKLY_REPORT_HOUR="${WEEKLY_REPORT_HOUR:-11}"
WEEKLY_REPORT_MINUTE="${WEEKLY_REPORT_MINUTE:-55}"
WEEKLY_REPORT_MAX_ITEMS=20
METAFUSION_FINDINGS_FILE="${METAFUSION_FINDINGS_FILE:-}"
METAFUSION_CONTAINER="${METAFUSION_CONTAINER:-metafusion}"
METAFUSION_FINDINGS_NATIVE_PATH="${METAFUSION_FINDINGS_NATIVE_PATH:-/config/reports/findings-latest.json}"
METAFUSION_FINDINGS_MAX_BYTES=$((32*1024*1024))
# Read published JSON only; no Arr/SAB APIs or physical media inspection.
MEDIA_HEALTH_STATE_FILE="${MEDIA_HEALTH_STATE_FILE:-/mnt/vault/cloud/logs/script/media_health_monitor/state.json}"
MEDIA_INTEGRITY_RECEIPT_FILE="${MEDIA_INTEGRITY_RECEIPT_FILE:-$STATUS_DIR/media_integrity_audit.json}"
MEDIA_CLEANUP_RECEIPT_FILE="${MEDIA_CLEANUP_RECEIPT_FILE:-/mnt/vault/cloud/logs/script/media_cleanup/latest-full-run.json}"
PLEX_MAINTENANCE_RECEIPT_FILE="${PLEX_MAINTENANCE_RECEIPT_FILE:-$STATUS_DIR/media_plex_dbrepair.json}"
MEDIA_BACKUP_RECEIPT_FILE="${MEDIA_BACKUP_RECEIPT_FILE:-$STATUS_DIR/backup_media_remote.json}"
MEDIA_BACKUP_SUCCESS_FILE="${MEDIA_BACKUP_SUCCESS_FILE:-$STATUS_DIR/backup_media_remote.last-success.json}"
VAULT_BACKUP_RECEIPT_FILE="${VAULT_BACKUP_RECEIPT_FILE:-$STATUS_DIR/backup_vault_remote.json}"
VAULT_BACKUP_ACK_FILE="${VAULT_BACKUP_ACK_FILE:-$STATUS_DIR/iss-backup-delivered.json}"
VAULT_BACKUP_REQUEST_FILE="${VAULT_BACKUP_REQUEST_FILE:-$STATUS_DIR/iss-backup-request.json}"
RESTORE_DRILL_RECEIPT_FILE="${RESTORE_DRILL_RECEIPT_FILE:-$STATUS_DIR/backup_restore_drill.json}"
MEDIA_UPDATE_STATE_FILE="${MEDIA_UPDATE_STATE_FILE:-/mnt/vault/cloud/logs/script/system_update_coordinator/state.json}"
# Freshness thresholds are reporting limits, not changes to producer schedules.
PLEX_MAINTENANCE_MAX_AGE_SECONDS="${PLEX_MAINTENANCE_MAX_AGE_SECONDS:-691200}"
MEDIA_BACKUP_MAX_AGE_SECONDS="${MEDIA_BACKUP_MAX_AGE_SECONDS:-691200}"
VAULT_BACKUP_MAX_AGE_SECONDS="${VAULT_BACKUP_MAX_AGE_SECONDS:-259200}"
RESTORE_DRILL_MAX_AGE_SECONDS="${RESTORE_DRILL_MAX_AGE_SECONDS:-3024000}"
MEDIA_UPDATE_PROLONGED_SECONDS="${MEDIA_UPDATE_PROLONGED_SECONDS:-172800}"

log() {
    local level="$1";shift;local line
    line=$(usr_ops_log_line "$level" "${STACK_REPORT_PHASE:-MAIN}" "$*")
    printf '%s\n' "$line"
    [[ ! -d "$STATE_DIR" ]] || usr_ops_append_log "$STATE_DIR/media-stack-report.log" "$line"
}

stack_report_notify() {
    local released=false rc=0
    if [[ -n "${STACK_REPORT_EXPORT_FD:-}" ]];then exec {STACK_REPORT_EXPORT_FD}>&-;released=true;fi
    media_ops_notify "$@" || rc=$?
    if [[ "$released" == true ]];then
        exec {STACK_REPORT_EXPORT_FD}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || { STACK_REPORT_EXPORT_LOST=true;return 75; }
        flock -s -w 20 "$STACK_REPORT_EXPORT_FD" || { exec {STACK_REPORT_EXPORT_FD}>&-;STACK_REPORT_EXPORT_LOST=true;return 75; }
    fi
    return "$rc"
}

stack_report_finish() {
    local rc="$1" temp outcome="${STACK_REPORT_STATUS:-FAILED}" summary="${STACK_REPORT_SUMMARY:-Audit did not complete}"
    trap - EXIT
    [[ "$outcome" != RUNNING ]] || { outcome=FAILED;summary='Audit ended before recording its final outcome'; }
    ((rc==0)) || { [[ "$outcome" == DEFERRED ]] || outcome=FAILED; }
    if [[ "${STACK_REPORT_WEEKLY_STATUS:-}" == FAILED && "$outcome" == OK ]];then outcome=WARNING;summary+='; weekly report delivery or evidence collection failed and remains pending';fi
    log "$(case "$outcome" in FAILED) printf ERROR;;WARNING|ATTENTION) printf WARNING;;*) printf INFO;;esac)" "$outcome: $summary" || true
    [[ "${STACK_REPORT_EXPORT_LOST:-false}" != true ]] || return 0
    temp=$(mktemp "$STATUS_DIR/.media-stack-receipt.XXXXXX") || return 0
    jq -n --arg status "$outcome" --arg summary "$summary" --arg weekly "${STACK_REPORT_WEEKLY_STATUS:-NOT_CHECKED}" \
      --arg renderer "$STACK_REPORT_RENDERER" --arg phase "${STACK_REPORT_PHASE:-startup}" --arg run "${STACK_REPORT_RUN_ID:-$$}" --arg version "$SCRIPT_VERSION" \
      --argjson started "${STACK_REPORT_STARTED:-0}" --argjson epoch "$(date +%s)" \
      '{schema:1,name:"media_stack_report",status:$status,summary:$summary,epoch:$epoch,startedAt:$started,runId:$run,phase:$phase,scriptVersion:$version,weeklyReportStatus:$weekly,renderer:$renderer}' >"$temp" && mv "$temp" "$STATUS_DIR/media_stack_report.json" || rm -f "$temp"
}

# Only the Python worker actually used by this report coordinates with updates.
# Native JSON producers remain independent; no scheduled preflight relationship.
stack_report_render() {
    local program="$1" epoch="$2" input="$3" result="$4" preview="$5" renderer attribution fd attempt rc seen='|'
    [[ ! -L "$STACK_REPORT_RENDERER_LOCK_DIR" && $(realpath -m "$STACK_REPORT_RENDERER_LOCK_DIR") == "$STACK_REPORT_RENDERER_LOCK_DIR" ]] || return 1
    mkdir -p "$STACK_REPORT_RENDERER_LOCK_DIR" || return 1
    for renderer in "$KOMETA_CONTAINER" "$REPORT_FALLBACK_CONTAINER";do
        [[ "$renderer" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && "$seen" != *"|$renderer|"* ]] || continue
        seen+="$renderer|"
        if app_update_requested "report-renderer:$renderer";then
            log INFO "Renderer $renderer has an active update handoff; trying the next configured worker"
            continue
        fi
        [[ ! -L "$STACK_REPORT_RENDERER_LOCK_DIR/$renderer.lock" ]] || return 1
        exec {fd}>"$STACK_REPORT_RENDERER_LOCK_DIR/$renderer.lock" || return 1
        if ! flock -x -n "$fd";then exec {fd}>&-;continue;fi
        attempt=$(mktemp "$STATE_DIR/.renderer-result.XXXXXX") || { exec {fd}>&-;return 1; }
        attribution=false;[[ "$renderer" != "$KOMETA_CONTAINER" ]] || attribution=true
        rc=0
        timeout --kill-after=3 25 docker exec -i "$renderer" python3 -c "$program" "$epoch" \
          "$WEEKLY_REPORT_TIMEZONE" "$WEEKLY_REPORT_WEEKDAY" "$WEEKLY_REPORT_HOUR" "$WEEKLY_REPORT_MINUTE" \
          "$WEEKLY_REPORT_MAX_ITEMS" "$preview" "$attribution" "$renderer" <"$input" >"$attempt" 2>"$attempt.err" || rc=$?
        if ((rc==0)) && jq -e '.state.schema==1 and (.body|type=="string")' "$attempt" >/dev/null 2>&1;then
            mv "$attempt" "$result" || { rm -f "$attempt" "$attempt.err";exec {fd}>&-;return 1; }
            rm -f "$attempt.err";exec {fd}>&-
            STACK_REPORT_RENDERER="$renderer"
            [[ "$renderer" == "$KOMETA_CONTAINER" ]] || log INFO "Weekly report rendered by $renderer; Kometa configuration attribution omitted"
            return 0
        fi
        rm -f "$attempt" "$attempt.err";exec {fd}>&-
        log WARNING "Renderer $renderer unavailable or returned invalid report evidence; trying the next configured worker"
    done
    return 1
}

# Stable, bounded producer snapshot. Invalid evidence is represented, never silently clean.
stack_report_read_producer() {
    local file="$1" filter="$2" output="$3" temporary
    if [[ -L "$file" || -L "${file%/*}" ]];then printf '{"status":"symlink rejected"}' >"$output";return;fi
    if [[ ! -f "$file" ]];then printf '{"status":"producer evidence missing"}' >"$output";return;fi
    if (( $(stat -c %s "$file" 2>/dev/null || printf 999999999)>32*1024*1024 ));then printf '{"status":"producer evidence exceeds 32 MiB limit"}' >"$output";return;fi
    temporary=$(mktemp "$STATE_DIR/.producer.XXXXXX") || return 1
    if ! timeout --kill-after=2 10 jq -ce "$filter"' | {status:"available",snapshot:.}' "$file" >"$temporary" 2>/dev/null;then
        printf '{"status":"producer evidence unreadable, invalid or unsupported"}' >"$temporary"
    fi
    mv "$temporary" "$output"
}

weekly_media_report() {
    local preview="${1:-false}" epoch input result saved mf watchdog report_state="$STATE_DIR/weekly-report-state.json" rc=0
    epoch=$(date +%s)
    mkdir -p "$STATE_DIR" || return 1
    stack_discover_findings "$preview" || return 1
    [[ ! -L "$report_state" && ! -L "$STATE_DIR/weekly-report.txt" && ! -L "$WATCHDOG_STATE_FILE" ]] || return 1
    input=$(mktemp "$STATE_DIR/.weekly-input.XXXXXX") || return 1
    result=$(mktemp "$STATE_DIR/.weekly-result.XXXXXX") || { rm -f "$input"; return 1; }
    saved=$(mktemp "$STATE_DIR/.weekly-state.XXXXXX") || { rm -f "$input" "$result"; return 1; }
    chmod 600 "$input" "$result" "$saved"
    if [[ -f "$report_state" ]]; then
        jq -e '.schema==1 and (.nextDue|type=="number") and (.lastCheckedAt|type=="number")' "$report_state" >/dev/null && cp "$report_state" "$saved" || { rm -f "$input" "$result" "$saved"; return 1; }
    else printf '{}\n' >"$saved"; fi
    mf=$(mktemp "$STATE_DIR/.metafusion-input.XXXXXX") || return 1
    watchdog=$(mktemp "$STATE_DIR/.watchdog-input.XXXXXX") || { rm -f "$mf"; return 1; }
    chmod 600 "$mf" "$watchdog"
    if [[ -n "${METAFUSION_PATH_DISCOVERY_ERROR:-}" ]];then
        jq -n --arg reason "$METAFUSION_PATH_DISCOVERY_ERROR" '{status:("path discovery unavailable: "+$reason)}' >"$mf"
    elif [[ -L "$METAFUSION_FINDINGS_FILE" ]]; then
        printf '{"status":"symlink rejected"}' >"$mf"
    elif [[ ! -f "$METAFUSION_FINDINGS_FILE" ]]; then
        printf '{"status":"missing; awaiting first producer export"}' >"$mf"
    elif (( $(stat -c %s "$METAFUSION_FINDINGS_FILE" 2>/dev/null || printf 999999999) > METAFUSION_FINDINGS_MAX_BYTES )); then
        printf '{"status":"exceeds 32 MiB consumer limit"}' >"$mf"
    elif ! jq -c '{status:"available",snapshot:.}' "$METAFUSION_FINDINGS_FILE" >"$mf" 2>/dev/null; then
        printf '{"status":"unreadable or malformed JSON"}' >"$mf"
    fi
    if ! jq -c 'select(type=="object")' "$WATCHDOG_STATE_FILE" >"$watchdog" 2>/dev/null || [[ ! -s "$watchdog" ]]; then
        printf '{}' >"$watchdog"
    fi
    if ! jq --slurpfile saved "$saved" --slurpfile mf "$mf" --arg name "$KOMETA_CONTAINER" \
        '{saved:$saved[0],metafusion:$mf[0],catalogue:(.jobs[$name].runLog.maintenance // null),
          gap:(.jobs[$name].runLog.gap // false),backlog:(.jobs[$name].runLog.backlog // false),
          jobProducers:(. as $root | [(.jobs // {}|to_entries[]) | select((.value.weeklyReview.profile // .key)|IN("recyclarr","imagemaid")) |
            {name:.key,profile:(.value.weeklyReview.profile // .key),catalogue:.value.weeklyReview,result:.value.result,started:.value.started,finished:.value.finished,
             error:(.value.weeklyReviewError // 0),retired:(($root.inventory[.key].retiredAt // 0)>0)}])}' "$watchdog" >"$input"; then
        rm -f "$input" "$result" "$saved" "$mf" "$watchdog"; return 1
    fi
    rm -f "$mf" "$watchdog"
    local producer_dir
    producer_dir=$(mktemp -d "$STATE_DIR/.producers.XXXXXX") || { rm -f "$input" "$result" "$saved";return 1; }
    if ! stack_report_read_producer "$MEDIA_HEALTH_STATE_FILE" '
      select(type=="object" and .version==17 and (.issues|type)=="object" and (.monitor|type)=="object") |
      . as $state | {version,epoch:.monitor.lastCompletedAt,status:.monitor.lastStatus,collectionCoverage:.monitor.collectionCoverage,
       issues:[.issues|to_entries[]|.key as $key|.value|. as $issue|
        ($key|split(":")|last|ascii_downcase) as $download|
        ([$state.downloadLedger[$download].targets[]?|.seriesId // .movieId|select(type=="number" and .>0)]|unique) as $ids|
        {entity:(if ($ids|length)==1 then {app:($state.downloadLedger[$download].app // $issue.app),id:$ids[0]} else null end),app,title,classification,severity,stage,message,firstSeen,lastSeen,active,resolvedAt,resolutionKind,resolutionReason,ackId,
         acknowledged:((.acknowledgedSignature // "")!="" and .acknowledgedSignature==.signature)}]}' "$producer_dir/health" ||
       ! stack_report_read_producer "$MEDIA_INTEGRITY_RECEIPT_FILE" 'select(type=="object" and .schema==1 and .evidenceSchema==2) |
      {schema,evidenceSchema,epoch,status,mode,coverage,stats,progress,recoveryEnabled,actionableFindings,replacementCandidates,recoveries,recoveryAttention,lastRealScanAt,lastDecodeProgressAt,body}' "$producer_dir/integrity" ||
       ! stack_report_read_producer "$MEDIA_CLEANUP_RECEIPT_FILE" 'select(type=="object" and .schema==1)|{schema,epoch,status,mode,dryRun,runId,modules}' "$producer_dir/cleanup" ||
       ! jq --slurpfile health "$producer_dir/health" --slurpfile integrity "$producer_dir/integrity" --slurpfile cleanup "$producer_dir/cleanup" \
         '.mediaProducers={health:$health[0],integrity:$integrity[0],cleanup:$cleanup[0]}' "$input" >"$producer_dir/input";then
        rm -rf "$producer_dir";rm -f "$input" "$result" "$saved";return 1
    fi
    local key file
    for key in plex mediaBackup mediaSuccess vaultBackup vaultAck vaultRequest restore updates;do
        case "$key" in
          plex) file="$PLEX_MAINTENANCE_RECEIPT_FILE";;
          mediaBackup) file="$MEDIA_BACKUP_RECEIPT_FILE";;
          mediaSuccess) file="$MEDIA_BACKUP_SUCCESS_FILE";;
          vaultBackup) file="$VAULT_BACKUP_RECEIPT_FILE";;
          vaultAck) file="$VAULT_BACKUP_ACK_FILE";;
          vaultRequest) file="$VAULT_BACKUP_REQUEST_FILE";;
          restore) file="$RESTORE_DRILL_RECEIPT_FILE";;
          updates) file="$MEDIA_UPDATE_STATE_FILE";;
        esac
        if [[ "$key" == updates ]];then
            stack_report_read_producer "$file" 'select(type=="object" and .schema==1 and (.items|type)=="object" and (.jobs|type)=="object") |
              {schema,epoch:.lastCompletedAt,items:[.items[]|{kind,name,identity,available,missingScans,checkStatus,checkedAt,candidateSeenAt,holds,scheduling}],
               jobs:[.jobs|to_entries[]|.value+{id:.key}|{id,kind,name,identity,status,reason,dispatchedAt,verifiedAt,verificationDetail}]}' "$producer_dir/$key" || { rm -rf "$producer_dir";rm -f "$input" "$result" "$saved";return 1; }
        else
            stack_report_read_producer "$file" 'select(type=="object") | {schema,name,status,summary,epoch,duration_seconds,phase,copy,verification,shutdown,mediaRestore,restoreDrill,restoreDrillEpoch,runId,policySha256,jobs,verifiedAt,requestId,source,generation,manifestSha256,completedAt}' "$producer_dir/$key" || { rm -rf "$producer_dir";rm -f "$input" "$result" "$saved";return 1; }
        fi
    done
    if ! jq --slurpfile plex "$producer_dir/plex" --slurpfile media "$producer_dir/mediaBackup" --slurpfile success "$producer_dir/mediaSuccess" \
        --slurpfile vault "$producer_dir/vaultBackup" --slurpfile ack "$producer_dir/vaultAck" --slurpfile request "$producer_dir/vaultRequest" \
        --slurpfile restore "$producer_dir/restore" --slurpfile updates "$producer_dir/updates" \
        --arg plexAge "$PLEX_MAINTENANCE_MAX_AGE_SECONDS" --arg mediaAge "$MEDIA_BACKUP_MAX_AGE_SECONDS" --arg vaultAge "$VAULT_BACKUP_MAX_AGE_SECONDS" \
        --arg restoreAge "$RESTORE_DRILL_MAX_AGE_SECONDS" --arg holdAge "$MEDIA_UPDATE_PROLONGED_SECONDS" '
          .protectionProducers={plex:$plex[0],mediaBackup:$media[0],mediaSuccess:$success[0],vaultBackup:$vault[0],vaultAck:$ack[0],vaultRequest:$request[0],restore:$restore[0],updates:$updates[0]} |
          .protectionLimits={plex:($plexAge|tonumber? // 691200),mediaBackup:($mediaAge|tonumber? // 691200),vaultBackup:($vaultAge|tonumber? // 259200),restore:($restoreAge|tonumber? // 3024000),updateHold:($holdAge|tonumber? // 172800)}' "$producer_dir/input" >"$input";then
        rm -rf "$producer_dir";rm -f "$input" "$result" "$saved";return 1
    fi
    rm -rf "$producer_dir"
    local program
    program="$(cat <<'PYWEEKLY'
import datetime, hashlib, json, re, sys
from zoneinfo import ZoneInfo
from pathlib import Path
# Optional read-only attribution using current local config. Never print its
# credentials or assign an ambiguous/shared source to one library.
library_files = {}
file_libraries = {}
def normal_path(value):
    value = str(value).replace("\\", "/")
    while value.startswith("./"):
        value = value[2:]
    return value.removeprefix("/config/").removeprefix("config/")
try:
    if len(sys.argv)>8 and sys.argv[8]!="true":
        raise ValueError("Kometa configuration attribution disabled for fallback renderer")
    import yaml
    config_path = Path("/config/config.yml")
    if config_path.is_file() and config_path.stat().st_size <= 4*1024*1024:
        config = yaml.safe_load(config_path.read_text())
        for library, settings in (config.get("libraries") or {}).items():
            library_files[library] = []
            for kind in ("collection_files", "overlay_files", "metadata_files", "playlist_files"):
                entries = settings.get(kind) or []
                if not isinstance(entries, list):
                    entries = [entries]
                for entry in entries:
                    path = entry.get("file") if isinstance(entry, dict) else None
                    if isinstance(path, str):
                        if path not in library_files[library]:
                            library_files[library].append(path)
                        file_libraries.setdefault(normal_path(path), set()).add(library)
except Exception:
    library_files, file_libraries = {}, {}
now, zone, weekday, hour, minute, maximum, preview = sys.argv[1:8]
now, weekday, hour, minute, maximum = map(int, (now, weekday, hour, minute, maximum))
if not 1 <= weekday <= 7 or not 0 <= hour <= 23 or not 0 <= minute <= 59 or not 1 <= maximum <= 50:
    raise ValueError("Invalid weekly report schedule/size")
zone = ZoneInfo(zone)
data = json.load(sys.stdin)
saved, catalogue = data["saved"], data["catalogue"]
kometa_problem=None
if (not isinstance(catalogue,dict) or catalogue.get("schema")!=1
        or not isinstance(catalogue.get("issues"),dict) or not isinstance(catalogue.get("runs"),list)
        or not all(isinstance(row,dict) and isinstance(row.get("message"),str)
                   and isinstance(row.get("firstSeen"),(int,float)) and isinstance(row.get("lastSeen"),(int,float))
                   and isinstance(row.get("context",{}),dict) for row in catalogue.get("issues",{}).values())):
    catalogue={"issues":{},"runs":[],"trackingSince":now}
    kometa_problem="Kometa catalogue unavailable; watchdog immediate reporting remains enabled."
scan=catalogue.get("lastScanAt",0)
if not isinstance(scan,(int,float)) or not 0<scan<=now+300 or scan<now-3600:
    scan=0
    kometa_problem="Kometa catalogue stale/unavailable; retained findings are historical. Watchdog immediate reporting remains enabled."
current = datetime.datetime.fromtimestamp(now, zone)
def next_review():
    candidate = current.replace(hour=hour, minute=minute, second=0, microsecond=0)
    candidate += datetime.timedelta(days=(weekday-current.isoweekday()) % 7)
    if candidate.timestamp() <= now:
        candidate += datetime.timedelta(days=7)
    return int(candidate.timestamp())
def stamp(epoch):
    return datetime.datetime.fromtimestamp(epoch, zone).strftime("%d %b %Y %H:%M") if epoch else "not recorded"
def safe(text, limit=900):
    text = str(text)
    text = re.sub(r"""(?is)(["']?(?:api[_-]?key|token|password|secret|authorization)["']?\s*[:=]\s*)(["'])(.*?)\2""", r'\1"[REDACTED]"', text)
    text = re.sub(r"(?i)([\"']?(?:api[_-]?key|token|password|secret|authorization)[\"']?\s*[:=]\s*)[\"']?[^\s,;|]+", r"\1[REDACTED]", text)
    text = re.sub(r"(https?://[^\s?#|]+)[?#][^\s|]*", r"\1?[REDACTED]", text)
    text = re.sub(r"(?i)(https?://)[^/@\s]+@", r"\1[REDACTED]@", text)
    return " ".join(text.split())[:limit]
def advice(message, context):
    lower = message.lower()
    if re.search(r"yaml|duplicate key|scannererror|parsererror|mapping values|indent", lower):
        category = "YAML syntax/configuration"
        action = "Open the indicated YAML; check the named key, indentation and any reported line/column. Validate the file before the next normal run."
    elif re.search(r"file.*(?:not found|does not exist)|no such file|path.*not found", lower):
        category = "Missing file/path"
        action = "Check the configured container-visible path and volume mapping. Confirm the referenced YAML/artwork file exists; a host path is not necessarily visible inside Kometa."
    elif re.search(r"401|403|unauthori|forbidden|invalid.*(?:token|api.key)", lower):
        category = "Authentication/permissions"
        action = "Verify the affected service credentials and access permissions. Keep tokens out of screenshots and shared logs."
    elif re.search(r"429|rate.limit|timeout|timed out|connection|502|503|504", lower):
        category = "Service/network failure"
        action = "Check which provider failed and whether later runs recovered. Review connectivity, rate limits and provider availability before changing YAML."
    elif re.search(r"poster|background|artwork|image|overlay|upload", lower) and not re.search(r"no items found|no matches found|empty collection", lower):
        category = "Artwork/overlay"
        action = "Check the named asset, supported format, size and container-visible path. For uploads, check the associated Plex/API error as well."
    elif re.search(r"no.*(?:items|results|matches)|empty|minimum", lower):
        category = "Empty/filtered result"
        action = "Check the builder, filters and minimum-item policy. An intentionally empty collection can be expected; do not remove a valid filter just to silence the warning."
        if "resolution" in lower and "no matches" in lower:
            action = "Check whether this library actually contains the requested resolution. An empty SD/480p/other resolution class can be expected; verify the intended overlay/filter and do not loosen a valid filter solely to silence the message."
    elif re.search(r"attribute|template|variable|builder|not supported|invalid", lower):
        category = "Configuration/schema"
        action = "Check the named attribute/template/variable against the installed Kometa version and confirm referenced templates and parameters exist."
    elif re.search(r"tmdb|tvdb|imdb|external.id|guid", lower):
        category = "Metadata/provider identity"
        action = "Check the named TMDb/TVDb/IMDb identity and Plex item match. Confirm provider availability and MetaFusion mapping/source data before changing generated metadata."
    elif "plex error" in lower:
        category = "Plex library/API"
        action = "Check the named library/item and Plex response. Confirm library access and supported search/filter behaviour; distinguish Plex data/API failures from YAML syntax problems."
    else:
        category = "Review required"
        action = "Inspect this message with the preceding library/file/collection headings in the native run log. Context not supplied by the log is left unknown."
    path = context.get("file", "")
    ownership = "Ownership not established from log context."
    if re.search(r"(?:^|/)metadata/(?:movie_metadata|tv_metadata|formula1_2026)\.ya?ml$", path):
        ownership = "Known MetaFusion output path; confirm current ownership and correct the generating source/configuration instead of applying an edit that may be overwritten."
    return category, action, ownership
cutoff = now - 7*86400
def iso_epoch(value, future=False):
    if not isinstance(value,str):
        raise ValueError("timestamp missing")
    parsed=datetime.datetime.fromisoformat(value.replace("Z","+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("timestamp has no timezone")
    result=int(parsed.timestamp())
    if result<=0 or (not future and result>now+300):
        raise ValueError("timestamp outside valid range")
    return result

# BEGIN METAFUSION READBACK REVIEW
"""Read-only weekly adapter for optional schema-1 MetaFusion Plex observations.

Embedded in media_stack_report's existing Python reporter. The enclosing
reporter supplies safe(), stamp(), iso_epoch(), now, cutoff and saved.
"""


def metafusion_event_key(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()


def metafusion_delivery_ledger(name):
    ledger = saved.get(name, {})
    if not isinstance(ledger, dict) or any(
        not isinstance(key, str) or not re.fullmatch("[a-f0-9]{64}", key)
        or type(at) is not int or not 0 < at <= now + 300 for key, at in ledger.items()
    ):
        raise ValueError("invalid MetaFusion delivery tracking; original state retained")
    return {key: at for key, at in ledger.items() if at >= now - 45 * 86400}


def metafusion_bound_ledger(ledger, updates, maximum):
    merged = {**ledger, **updates}
    kept = dict(sorted(merged.items(), key=lambda item: (item[1], item[0]), reverse=True)[:maximum])
    return kept, max(0, len(merged) - len(kept))


def metafusion_readback_identity(row):
    return tuple(str(row.get(k, "")) for k in (
        "server_id", "library_uuid", "plex_rating_key", "output_root",
        "output", "written_at", "checked_at",
    ))


def metafusion_readback_review(run, histories):
    since = max(cutoff, saved.get("lastReportAt", 0) + 1)
    ledger = metafusion_delivery_ledger("metafusionReadbackDelivered")
    updates = {}
    confirmed_keys = set()
    runs = {r["run_id"]: r for r in histories}
    runs[run["run_id"]] = run
    observations = {}
    invalid = 0
    available_runs = 0
    missing_runs = 0
    conflicts = set()
    for source in sorted(runs.values(), key=lambda value: value["finished_at"]):
        published = iso_epoch(source["finished_at"])
        if published < cutoff:
            continue
        if "plex_readback" not in source:
            missing_runs += int(published >= since)
            continue
        available_runs += 1
        rows = source["plex_readback"]
        if not isinstance(rows, list):
            invalid += 1
            continue
        for row in rows:
            try:
                if not isinstance(row, dict) or not all(
                    isinstance(row.get(k), str) and row[k]
                    for k in ("output", "observed", "written_at", "checked_at")
                ):
                    raise ValueError("invalid observation")
                written = iso_epoch(row["written_at"])
                checked = iso_epoch(row["checked_at"])
                if written > checked + 300 or checked > published + 300:
                    raise ValueError("inconsistent observation timestamps")
                if row.get("next_eligible_at") is not None:
                    iso_epoch(row["next_eligible_at"], future=True)
                for key in ("server_id", "library_uuid", "plex_rating_key", "output_root"):
                    if not isinstance(row.get(key), (str, int)) or isinstance(row[key], bool) or not str(row[key]).strip():
                        raise ValueError("invalid exact identity")
                sequence = row.get("sequence")
                if sequence is not None and (type(sequence) is not int or sequence <= 0):
                    raise ValueError("invalid native observation sequence")
                # A durable outbox can publish an OLD check in a NEW run. For
                # sequenced records delivery identity replaces the check-age filter.
                if sequence is None and checked < since:
                    continue
                identity = metafusion_readback_identity(row) + (sequence,)
                if identity in observations and observations[identity]["observed"] != row["observed"]:
                    conflicts.add(identity)
                observations[identity] = dict(row, checkedEpoch=checked, publishedEpoch=published)
            except (ValueError, TypeError, OverflowError):
                invalid += 1
    for identity in conflicts:
        observations[identity]["observed"] = "conflicting_observations"
    invalid += len(conflicts)
    counts = {"confirmed": 0, "different": 0, "unverifiable": 0, "unknown": 0}
    details = []
    historical = 0
    for identity, row in sorted(observations.items(), key=lambda item: (-item[1]["publishedEpoch"], -item[1]["checkedEpoch"], item[1]["output"])):
        outcome = row["observed"]
        event = metafusion_event_key([identity, outcome])
        if event in ledger:
            continue
        updates[event] = now
        if outcome == "confirmed":
            confirmed_keys.add(metafusion_event_key(metafusion_readback_identity(row)))
        historical += int(row["checkedEpoch"] < since)
        counts[outcome if outcome in counts else "unknown"] += 1
        interpretation = {
            "confirmed": "Plex readback matched this exact output at its recorded check time; this does not certify other outputs or imply an earlier incident.",
            "different": "Plex exposed a different value or artwork selection. MetaFusion retains this output for its native eligible retry.",
            "unverifiable": "The check did not establish whether this output reached Plex; it is not a confirmed mismatch.",
        }.get(outcome, "Unrecognized/conflicting readback outcome retained for review; no success or recovery inferred.")
        details.append([
            "", "[MetaFusion] PLEX READBACK | " + safe(outcome, 80),
            "Library: " + safe(row.get("library") or "unknown", 180) + "; item: " + safe(row.get("title") or "use exact Plex ID", 220),
            "Identity: server=" + safe(row.get("server_id") or "unknown", 120) + "; library UUID=" + safe(row.get("library_uuid") or "unknown", 120) + "; Plex=" + safe(row.get("plex_rating_key") or "unknown", 50) + "; season=" + safe(row.get("season_number"), 20),
            "Output: " + safe(row["output"], 1000) + "; output root: " + safe(row.get("output_root") or "not supplied", 500),
            "Written: " + stamp(iso_epoch(row["written_at"])) + "; checked: " + stamp(row["checkedEpoch"]) + "; published run: " + stamp(row["publishedEpoch"]) + "; native sequence: " + safe(row.get("sequence", "not supplied"), 40),
            "Next eligible native retry: " + (stamp(iso_epoch(row["next_eligible_at"], future=True)) if row.get("next_eligible_at") else "not scheduled by this observation"),
            interpretation,
        ])
        if row["checkedEpoch"] < since:
            details[-1].append("Historical check newly published from the durable outbox; this is not current Plex verification.")
    capability = "available" if "plex_readback" in run else "not exported by latest producer"
    if run.get("mode") == "plex":
        capability = "not applicable to native Plex mode; direct-write verification is reported separately"
    summary = [
        "MetaFusion Plex readback: " + capability + "; newly reviewed recorded checks=" + str(sum(counts.values())) +
        "; confirmed=" + str(counts["confirmed"]) + "; different=" + str(counts["different"]) +
        "; unverifiable=" + str(counts["unverifiable"]) + "; unknown=" + str(counts["unknown"]) + "; historical checks newly published=" + str(historical) + ".",
        "Readback coverage: " + str(available_runs) + " retained run(s) export observations; " + str(missing_runs) +
        " older run(s) have no readback field. Empty/missing observations do not prove every output reached Plex or that no first check is pending.",
        "Readback confirmations include first-time successes; only recently_resolved findings count as incident recoveries. Exact observation details are retained in the full weekly report.",
    ]
    warning = None
    if invalid or counts["unknown"]:
        warning = "Plex readback coverage unverified: invalid records/collections=" + str(invalid) + "; unknown outcomes=" + str(counts["unknown"]) + ". Other valid findings and observations were retained."
    stats = dict(counts, exported="plex_readback" in run, recordedChecks=sum(counts.values()), invalid=invalid,
                 historicalChecks=historical,runsWithObservationsField=available_runs, legacyRunsWithoutField=missing_runs)
    return details, summary, warning, stats, updates, confirmed_keys

# END METAFUSION READBACK REVIEW

# BEGIN METAFUSION EXTRACTION REVIEW
"""Present native output coverage without turning a sample into a full audit."""


def metafusion_extraction_review(run):
    if "extraction_coverage" not in run:
        return ["MetaFusion extraction coverage: not exported by this producer; no complete-output verification inferred."], None, {}
    coverage = run["extraction_coverage"]
    if not isinstance(coverage, dict):
        return [], "MetaFusion extraction coverage is invalid; other native findings retained.", {}
    if not coverage:
        return ["MetaFusion extraction coverage: no library coverage supplied in this run; targeted/skipped work is not a full inventory audit."], None, {}
    summary = []
    valid = {}
    invalid = 0
    for library, entry in sorted(coverage.items()):
        if not isinstance(library, str) or not isinstance(entry, dict):
            invalid += 1
            continue
        if not all(isinstance(entry.get(group), dict) and all(
            isinstance(key, str) and type(value) is int and value >= 0
            for key, value in entry[group].items()
        ) for group in ("fields", "posters")) or not all(
            type(entry.get(key)) is int and entry[key] >= 0
            for key in ("unknown_child_inventories", "managed_files_sampled")
        ):
            invalid += 1
            continue
        valid[library] = entry
        fields, posters = entry["fields"], entry["posters"]
        label = safe(library, 180)
        def states(values):
            labels = {"verified": "current native evidence", "previously_verified": "previously verified",
                      "source_missing": "provider value unavailable", "local_missing": "managed file missing/empty",
                      "deferred": "deferred", "policy_protected": "policy protected", "never_checked": "never checked"}
            return "; ".join(labels.get(key, "unrecognized native state " + safe(key, 80)) + "=" + str(value)
                             for key, value in sorted(values.items())) or "no output counts supplied"
        summary.append("MetaFusion " + label + " metadata-output coverage: " + states(fields) + ".")
        summary.append("MetaFusion " + label + " poster-output coverage: " + states(posters) +
                       "; managed files sampled=" + str(entry["managed_files_sampled"]) +
                       "; unknown child inventories=" + str(entry["unknown_child_inventories"]) + ".")
    if valid:
        summary += [
            "Coverage counts describe configured outputs, not unique titles. Previously verified outputs were not necessarily checked this run; policy-protected and deferred outputs are not processing failures.",
            "Managed-file coverage uses a rotating native sample, not a complete filesystem scan. Local file presence does not establish Plex image selection. In Kometa mode metadata-output evidence concerns generated output; Plex readback is reported separately.",
        ]
    warning = "MetaFusion extraction coverage has " + str(invalid) + " invalid library record(s); valid coverage and findings retained." if invalid else None
    return summary, warning, valid

# END METAFUSION EXTRACTION REVIEW

def metafusion_review():
    wrapper=data.get("metafusion") or {"status":"missing"}
    snapshot=wrapper.get("snapshot")
    problem=None
    mf_blocks=[]
    email_groups={}
    summaries=[]
    opened=[]; fixed=[]; open_total=0; details_available=True
    readback_blocks=[]; readback_stats={};delivery_updates={};resolution_updates={};coverage_stats={}
    try:
        if wrapper.get("status")!="available":
            raise ValueError(str(wrapper.get("status","missing")))
        if not isinstance(snapshot,dict):
            raise ValueError("invalid findings envelope")
        # Native diagnostic exports wrap detailed schema-1 evidence in data.
        # Compact schema-2 summaries intentionally contain no per-item arrays.
        if isinstance(snapshot.get("data"),dict):
            snapshot=snapshot["data"]
        schema=snapshot.get("schema_version")
        if type(schema) is not int or schema not in (1,2):
            raise ValueError("unsupported/invalid findings schema")
        details_available=schema==1
        if schema==2:
            if snapshot.get("kind")!="summary":
                raise ValueError("unsupported findings kind")
            open_total=snapshot.get("open_count")
            reasons=snapshot.get("open_by_reason")
            groups=snapshot.get("issue_groups",{})
            if (type(open_total) is not int or open_total<0 or not isinstance(reasons,dict)
                or any(not isinstance(k,str) or type(v) is not int or v<0 for k,v in reasons.items())
                or sum(reasons.values())!=open_total or not isinstance(groups,dict)):
                raise ValueError("invalid compact findings counts")
            gaps=snapshot.get("provider_field_gaps",0)
            if type(gaps) is not int or not 0<=gaps<=open_total:
                raise ValueError("invalid provider field gap count")
            for value in groups.values():
                if (not isinstance(value,dict) or type(value.get("count")) is not int or value["count"]<0
                    or not isinstance(value.get("examples",[]),list)
                    or any(not isinstance(v,str) for v in value.get("examples",[]))):
                    raise ValueError("invalid compact issue group")
            # Internal empty lists mean detail was not exported, never resolved.
            snapshot={**snapshot,"open":[],"recently_resolved":[],"run_history":[]}
        generated=iso_epoch(snapshot.get("generated_at"))
        run=snapshot.get("run")
        if not isinstance(run,dict) or run.get("status") not in ("completed","incomplete") or not isinstance(run.get("run_id"),str):
            raise ValueError("invalid run envelope")
        finished=iso_epoch(run.get("finished_at"))
        if (not details_available and abs(generated-finished)>300) or (details_available and finished>generated+300):
            raise ValueError("export and run timestamps disagree")
        for field in ("open","recently_resolved","run_history"):
            if not isinstance(snapshot.get(field),list):
                raise ValueError("invalid "+field+" collection")
        if now-min(generated,finished)>8*3600:
            problem="Latest findings export is older than eight hours; retained findings below are historical, not current verification."
        if run["status"]!="completed":
            problem="Latest MetaFusion run is incomplete; coverage is unverified and retained findings must not be interpreted as a complete inventory."
        records=snapshot["open"]+snapshot["recently_resolved"]
        for row in records:
            if not isinstance(row,dict) or row.get("status") not in ("open","resolved") or not all(isinstance(row.get(k),str) and row[k] for k in ("finding_id","first_seen","last_checked_at","reason_code","operation")):
                raise ValueError("invalid item identity/lifecycle fields")
            iso_epoch(row["first_seen"]); iso_epoch(row["last_checked_at"])
            if not isinstance(row.get("evidence",{}),dict):
                raise ValueError("invalid finding evidence")
        if any(row["status"]!="open" for row in snapshot["open"]) or any(row["status"]!="resolved" for row in snapshot["recently_resolved"]):
            raise ValueError("finding collection/status mismatch")
        opened=snapshot["open"]
        fixed=list(snapshot["recently_resolved"])
        # Dedupe the same occurrence; finding_id alone is insufficient on relapse.
        def unique(rows):
            return list({(r["finding_id"],r["first_seen"]):r for r in rows}.values())
        opened=unique(opened); fixed=unique(fixed)
        if details_available:
            open_total=len(opened)
        def priority(row):
            code=row["reason_code"]
            if row["operation"].startswith("application/readback/") and code in ("different","unverifiable"):
                return 0
            if row.get("evidence",{}).get("error_type") or code in ("ownership_collision","library_processing_failed","incomplete_coverage") or code.startswith("retry_"):
                return 0
            if code in ("no_candidate_returned","source_missing","locked_skipped"):
                return 2
            return 1
        opened.sort(key=lambda row:(priority(row),row.get("library") or "",row.get("title") or "",row["finding_id"]))
        fixed.sort(key=lambda row:row["resolved_at"],reverse=True)
        histories=[r for r in snapshot["run_history"] if isinstance(r,dict) and iso_epoch(r.get("finished_at"))>=cutoff]
        histories=list({r["run_id"]:r for r in histories if isinstance(r.get("run_id"),str)}.values())
        summaries=["MetaFusion native findings: "+str(open_total)+" open; RECOVERY_COUNT newly reported verified recoveries.",
                   "MetaFusion open reasons (native observations, not an error total): "+safe(json.dumps(snapshot.get("open_by_reason",{}),ensure_ascii=False),1500),
                   "MetaFusion export: "+stamp(generated)+"; latest run: "+run["status"]+"; mode: "+safe(run.get("mode","unknown"),30)+"; targeted: "+str(bool(run.get("targeted")))+".",
                   "MetaFusion recorded runs this week: "+str(len(histories))+"; completed: "+str(sum(r.get("status")=="completed" for r in histories))+". Counts describe recorded runs, not unique items.",
                   "MetaFusion producer build: "+safe(json.dumps(run.get("build",{}),ensure_ascii=False),600),
                   "Latest run libraries: "+safe(json.dumps(run.get("libraries",{}),ensure_ascii=False),1500),
                   "Latest run field actions: "+safe(json.dumps(run.get("fields_by_action",{}),ensure_ascii=False),800),
                   "Latest artwork-present evaluations by action: "+safe(json.dumps(run.get("artwork_present_by_action",{}),ensure_ascii=False),800),
                   "Latest cleanup counts: "+safe(json.dumps(run.get("cleanup",{}),ensure_ascii=False),800),
                   "Enabled operations: "+safe(json.dumps(run.get("enabled_operations",{}),ensure_ascii=False),1000)+"; full-scan libraries: "+safe(json.dumps(run.get("full_scan_libraries",[]),ensure_ascii=False),500),
                   "Native source-missing observations concern provider/generated fields; they are not a direct audit of every field currently stored in Plex.",
                   "Native history is limited to retained producer runs; missing historical exports are not reconstructed from logs."]
        summaries.append("Latest native changes: "+safe(json.dumps(run.get("changes",{}),ensure_ascii=False),1500))
        if not details_available:
            summaries[0]="MetaFusion native findings: "+str(open_total)+" open; item-level recoveries are not included in the compact summary."
            summaries[3]="MetaFusion run history: not included in the compact summary; no weekly run count inferred."
            summaries.append("Provider field gaps: "+safe(snapshot.get("provider_field_gaps","not supplied"),60)+"; native issue groups: "+safe(json.dumps(snapshot.get("issue_groups",{}),ensure_ascii=False),2500))
            summaries.append("Item identities, recently resolved findings and run history require the native detailed findings export (arrays under data). Missing arrays in a summary are not evidence of recovery. Existing delivery tracking is retained.")
            for reason,count in sorted(snapshot["open_by_reason"].items(),key=lambda pair:(-pair[1],pair[0])):
                if count==0:continue
                group=snapshot.get("issue_groups",{}).get(reason,{})
                block=["","[MetaFusion] "+safe(reason,120)+" | "+str(count)+" open finding(s)",
                       "Finding: Native summary count; per-item identity and evidence are not exported here.",
                       "Action taken: Reported MetaFusion's current findings and retained existing recovery-delivery tracking; no media, metadata or artwork was modified.",
                       "Recommended next step: "+("Allow native provider rechecks; review persistent gaps if they affect required metadata/artwork." if reason in ("source_missing","awaiting_provider_episode") else "Review this reason in MetaFusion's native detailed findings export; exact item evidence is required before any corrective action."),
                       "Reference: native issue examples="+safe(json.dumps(group.get("examples",[])),500)]
                mf_blocks.append(block)
                email_groups[("summary",reason)]={"count":count,"block":block,"summary":True}
        if run.get("unreadable_audits"):
            problem=(problem+" " if problem else "")+"MetaFusion reported unreadable application audits; inspect native reports."
        readback_blocks,readback_summary,readback_problem,readback_stats,delivery_updates,confirmed_keys=metafusion_readback_review(run,histories)
        summaries.extend(readback_summary)
        if readback_problem:
            problem=(problem+" " if problem else "")+readback_problem
        resolution_ledger=metafusion_delivery_ledger("metafusionResolutionsDelivered")
        eligible=[]
        for resolved in fixed:
            resolved_at=iso_epoch(resolved.get("resolved_at"))
            proof={key:resolved.get(key) for key in ("server_id","library_uuid","plex_rating_key")}
            proof.update(resolved.get("recovery_evidence",{}))
            replayed=(resolved["operation"].startswith("application/readback/") and resolved.get("resolution")=="confirmed"
                      and metafusion_event_key(metafusion_readback_identity(proof)) in confirmed_keys)
            fingerprint=metafusion_event_key([resolved["finding_id"],resolved["first_seen"],resolved.get("resolved_at"),resolved.get("resolution"),resolved.get("recovery_evidence",{})])
            if fingerprint not in resolution_ledger and (replayed or resolved_at>=max(cutoff,saved.get("lastReportAt",0)+1)):
                eligible.append(resolved);resolution_updates[fingerprint]=now
        fixed=eligible
        summaries[0]=summaries[0].replace("RECOVERY_COUNT",str(len(fixed)))
        extraction_summary,extraction_problem,coverage_stats=metafusion_extraction_review(run)
        summaries.extend(extraction_summary)
        if extraction_problem:
            problem=(problem+" " if problem else "")+extraction_problem
        action_map={
            "await_provider_update":"Provider data remains unavailable. MetaFusion retains the gap for its native eligible rechecks; no generated-output repair or manual edit is implied.",
            "review_ownership":"Compare the recorded owner and current Plex rating key using MetaFusion --explain-item. If the prior Plex item is proven absent and both records have the same provider identity/destination, use native --output-action preview, then forget only the stale artwork claim and run an exact-item artwork retry. Retain the artwork and media; do not remove another live owner or infer identity from title alone.",
            "verify_application":"Review the native application audit. Generated YAML or artwork on disk does not prove Plex applied it.",
            "inspect_retry_queue":"Review the native retry queue and failure class; correct the provider, identity or storage problem before retrying.",
            "check_storage_permissions":"Check the recorded destination, container-visible mount and write permissions.",
            "review_inventory":"Review the protected Plex inventory change; confirm intended removals before releasing an inventory hold.",
            "recheck_on_eligible_scan":"Review the provider/policy evidence and allow a subsequent eligible scan to recheck this exact item."
        }
        resolutions={
            "confirmed":"MetaFusion read back the expected value or selected artwork from Plex for this exact output. Other fields/artwork remain independently tracked.",
            "no_longer_in_library":"MetaFusion verified this exact item is no longer in the library; this is not proof the output was applied.",
            "destination_present":"Artwork file is present; this does not establish Plex application.",
            "verified":"Native verification found the managed output present as a nonempty regular file. This does not prove a repair was performed or that Plex selected the image.",
            "ownership_conflict_cleared":"Native ownership checks verified the competing claim was cleared; no artwork rewrite or Plex selection is implied.",
            "filesystem_verified":"Artwork passed native filesystem verification; Plex application is a separate check.",
            "item_removed":"MetaFusion verified that this exact item was removed from Plex.",
            "season_removed":"MetaFusion verified this season's completed cleanup/removal.",
            "applied":"Native application audit confirmed the output was applied.",
            "selected":"Native verification confirmed the artwork was selected.",
            "identity_verified":"Native identity verification now passes."
        }
        for row in opened+fixed:
            resolved_row=row["status"]=="resolved"
            checked=iso_epoch(row["last_checked_at"])
            lifecycle="RESOLVED" if resolved_row else ("NEW" if iso_epoch(row["first_seen"])>=max(cutoff,saved.get("lastReportAt",0)+1) else "PERSISTENT")
            code=row["reason_code"]
            block=["", "[MetaFusion] "+lifecycle+" | "+safe(row["operation"],120)+" | "+safe(code,100),
                   "Library: "+safe(row.get("library") or "not identified",180)+"; item: "+safe(row.get("title") or ("title not supplied; use exact Plex ID" if row.get("plex_rating_key") else "library/job scope"),220),
                   "Identity: server="+safe(row.get("server_id") or "unknown",120)+"; library UUID="+safe(row.get("library_uuid") or "unknown",120)+"; Plex="+safe(row.get("plex_rating_key") or "unknown",50)+"; TMDb="+safe(row.get("tmdb_id") or "unknown",50)+"; season="+safe(row.get("season_number"),20)+"; episode="+safe(row.get("episode_number"),20),
                   "Finding ID: "+safe(row["finding_id"],100)+"; component: "+safe(row.get("component") or "core",50)+"; mode: "+safe(row.get("mode") or "unknown",30),
                   "First observed: "+stamp(iso_epoch(row["first_seen"]))+"; last checked: "+stamp(checked)+"; observations: "+safe(row.get("observations",0),20),
                   "Evidence: "+safe(json.dumps(row.get("evidence",{}),ensure_ascii=False),1800)]
            if resolved_row:
                resolution=row.get("resolution","unknown")
                block += ["Verified resolved: "+stamp(iso_epoch(row["resolved_at"]))+"; evidence: "+safe(resolution,100),
                          resolutions.get(resolution,"Native processing verified this operation's recovery; generated output alone does not prove Plex application."),
                          "Recovery details: "+safe(json.dumps(row.get("recovery_evidence",{}),ensure_ascii=False),1000)]
            else:
                if row.get("last_run_id")!=run["run_id"]:
                    block.append("Not rechecked in latest run; remains open. Skipped/unchanged processing is not resolution evidence.")
                if code=="no_candidate_returned":
                    block.append("Provider returned no artwork candidate; this is not automatically a download or storage error.")
                elif code=="source_missing":
                    block.append("Provider field unavailable; inspect target_value_present before assuming existing metadata is missing.")
                elif code=="locked_skipped":
                    block.append("Field update held by the configured lock/policy; an intentional hold is not a failed download.")
                if row["operation"].startswith("managed_file/"):
                    block.append("Managed poster output: "+safe(row["operation"].removeprefix("managed_file/"),120)+"; destination: "+safe(row.get("evidence",{}).get("destination") or "not supplied",700))
                    if code=="local_missing":
                        block.append("Native sampling found a missing/empty managed file. MetaFusion owns repair of eligible missing poster paths; empty, unreadable or unexpected file types require native review. This export does not distinguish every case or prove a repair was queued.")
                        block.append("Native policy considers up to eight queued destinations per library per run; an attempted output still missing waits 24 hours. Exact queue status/deadline is not exported, so no retry time or completed repair is inferred.")
                    else:
                        block.append("Native file verification deferred/unproven; retain the output and review the recorded reason. No duplicate repair or filesystem scan was performed by this audit.")
                    block.append("Recommended action: allow eligible native repair and review persistent or protected cases in MetaFusion; no media/artwork was modified by this report.")
                elif row["operation"].startswith("application/readback/"):
                    evidence=row.get("evidence",{})
                    output=evidence.get("output") or row["operation"].removeprefix("application/readback/")
                    block.append("Exact Plex output: "+safe(output,800)+"; output root: "+safe(evidence.get("output_root") or "not supplied",500))
                    if code=="different":
                        block.append("Plex readback differs from the expected output; other confirmed outputs are not reopened.")
                    elif code=="unverifiable":
                        block.append("Plex readback could not establish an outcome; this is not a confirmed mismatch.")
                    due=evidence.get("next_eligible_at")
                    if due:
                        try: block.append("Next eligible native retry: "+stamp(iso_epoch(due,future=True))+" ("+str(zone)+"); MetaFusion owns retry timing. No Kometa run was forced.")
                        except (ValueError,TypeError,OverflowError):
                            problem=(problem+" " if problem else "")+"An open readback finding has an invalid next-eligible timestamp."
                            block.append("Next eligible native retry: invalid/unverified producer timestamp; finding retained.")
                    else:
                        block.append("Next eligible native retry: not supplied; absence is not evidence of completion.")
                    block.append("Recommended action: review this output if it remains different/unverifiable after native retries; no YAML edits, reapplication or restarts were performed by this audit.")
                else:
                    block.append("Recommended action: "+action_map.get(row.get("next_action"),"Review the exact native reason code and evidence. Unknown future reasons are retained for review."))
            mf_blocks.append(block)
            # Email groups are presentation only. The full report and producer
            # retain every identity/occurrence and its own recovery evidence.
            grouped_operation=re.sub(r"(?<=\.)[0-9]+(?=\.|$)","*",row["operation"])
            grouped_operation=re.sub(r"(?<=:)[0-9]+(?=[:/]|$)","*",grouped_operation)
            grouped_operation=re.sub(r"^season [0-9]+ poster$","season * poster",grouped_operation)
            grouped_operation=re.sub(r"(?<=/)[0-9]+(?=/|$)","*",grouped_operation)
            # Exact Plex identity is the media heading. Distinct per-output
            # reasons/lifecycles remain subentries; no native evidence is merged.
            key=(row.get("server_id"),row.get("library_uuid"),row.get("plex_rating_key")) if row.get("plex_rating_key") else ("finding",row["finding_id"])
            if key not in email_groups:
                email_groups[key]={"count":0,"block":block.copy(),"operation":grouped_operation,"reasons":{}}
            email_groups[key]["count"]+=1
            reason=(grouped_operation,code,lifecycle,row.get("resolution"))
            if reason not in email_groups[key]["reasons"]:
                email_groups[key]["reasons"][reason]={"count":0,"block":block.copy()}
            email_groups[key]["reasons"][reason]["count"]+=1
    except (ValueError,TypeError,KeyError,OverflowError) as error:
        problem="Native findings unavailable/unverified: "+safe(error,200)+". Await the next non-dry MetaFusion run or inspect its native exporter. No missing file is interpreted as a clean result."
        opened=[]; fixed=[]; open_total=0; mf_blocks=[]; email_groups={};readback_blocks=[];readback_stats={};delivery_updates={};resolution_updates={};coverage_stats={}
        summaries=["MetaFusion findings coverage: UNVERIFIED."]
    email_blocks=[]
    for group in email_groups.values():
        if group.get("summary"):
            email_blocks.append(group["block"]);continue
        example=group["block"]
        block=["","[MetaFusion] "+example[2].split("; item: ",1)[-1],example[2],example[3],
               "Related native findings: "+str(group["count"])+"; pending and resolved outputs remain independently tracked."]
        for reason,entry in group["reasons"].items():
            block.append("- "+entry["block"][1].replace("[MetaFusion] ","")+"; related records="+str(entry["count"]))
            block.extend(line.replace("Recommended action:","Recommended next step:") for line in entry["block"][4:])
        block.append("Action taken: Weekly reporting only here; native application/recovery evidence is stated per output above.")
        block.append("Recommended next step: Follow each pending output next step; a resolved field/artwork does not close another output.")
        email_blocks.append(block)
    if problem:
        warning=["","[MetaFusion] COVERAGE UNVERIFIED",problem,
                 "Recommended action: check the producer run, findings export freshness/schema and native application-audit availability; no automatic fix was inferred."]
        mf_blocks.insert(0,warning); email_blocks.insert(0,warning)
    return mf_blocks,email_blocks,summaries,open_total,len(fixed),bool(problem),readback_blocks,readback_stats,delivery_updates,resolution_updates,coverage_stats

# BEGIN SCHEDULED JOB WEEKLY REPORT
# Read only the watchdog's compact producer catalogues. Missing/stale evidence
# stays unverified, and confirmed removals are retired rather than called fixed.
def scheduled_job_reviews(data, now, cutoff, saved, safe, stamp):
    blocks=[];summaries=[];active=resolved=warnings=0;handoff={}
    producers=data.get('jobProducers',[])
    if not isinstance(producers,list):
        producers=[{'name':'scheduled jobs','profile':'unknown','catalogue':None}]
    for producer in producers:
        name=producer.get('name','unknown');profile=producer.get('profile',name)
        if producer.get('retired'):
            continue
        label='ImageMaid' if profile=='imagemaid' else 'Recyclarr'
        cat=producer.get('catalogue');problem=None
        try:
            if not isinstance(cat,dict) or cat.get('schema')!=1 or not isinstance(cat.get('issues'),dict) or not isinstance(cat.get('runs'),dict):
                raise ValueError('producer catalogue unavailable or unsupported')
            scan=cat.get('lastScanAt',0);coverage=cat.get('coverage',{})
            if not isinstance(scan,(int,float)) or not now-3600<=scan<=now+300:
                raise ValueError('watchdog collection is stale; retained outcomes are historical')
            if producer.get('error'):
                raise ValueError('watchdog could not update this producer catalogue; retained state was preserved')
            paused=coverage.get('paused') is True
            if not coverage.get('valid') and not paused:
                problem='Native run/evidence coverage is incomplete or unavailable; no clean result is inferred.'
            if cat.get('droppedAt',0)>=cutoff:
                problem='Capture limit reached within this period; some history/reasons are unavailable.'
            runs=[r for r in cat['runs'].values() if isinstance(r,dict) and isinstance(r.get('finished'),(int,float)) and cutoff<=r['finished']<=now+300]
            latest=max(runs,key=lambda r:r['finished'],default={})
            summaries.append(f'{label} ({safe(name,80)}): {len(runs)} recorded run(s) this week; latest outcome={safe(latest.get("result",producer.get("result","not recorded")),40)}; finished={stamp(latest.get("finished",producer.get("finished",0)))}.')
            if isinstance(producer.get('started'),(int,float)) and producer['started']>producer.get('finished',0):
                summaries.append(label+': current native run is active since '+stamp(producer['started'])+'; the prior completion is not its outcome.')
            if paused:
                summaries.append(label+': planned maintenance deferred collection; previous findings remain retained.')
            if cat.get('trackingSince',now)>cutoff:
                summaries.append(label+': history collection began within this review period; earlier runs/reasons were not reconstructed.')
            # Only current valid coverage can delegate routine warning/error mail.
            handoff[name]=bool(not problem and (coverage.get('valid') or paused))
            for issue in cat['issues'].values():
                if not isinstance(issue,dict) or not isinstance(issue.get('message'),str) or not all(isinstance(issue.get(k),(int,float)) for k in ('firstSeen','lastSeen')):
                    raise ValueError('invalid retained finding identity/timestamps')
                fixed=issue.get('resolvedAt',0)
                if fixed and fixed<max(cutoff,saved.get('lastReportAt',0)+1):continue
                recoveries=[at for at in issue.get('recoveries',[]) if isinstance(at,(int,float)) and at>=max(cutoff,saved.get('lastReportAt',0)+1)]
                resolved+=len(recoveries) or int(bool(fixed))
                if not fixed:active+=1
                message=issue['message'];lower=message.lower()
                if profile=='recyclarr':
                    if re.search(r'401|403|unauthori|forbidden|api.?key',lower):action='Check the affected Sonarr/Radarr URL, API key and permissions in Recyclarr configuration; credentials are redacted.'
                    elif re.search(r'format|quality|profile|trash|yaml|config|invalid|unsupported',lower):action='Review the named Recyclarr YAML, instance, custom-format or quality-profile mapping against the installed Recyclarr release. Correct its source configuration before the next scheduled sync.'
                    else:action='Inspect the named instance and native scheduler result; check Arr availability/connectivity and the complete Recyclarr sync log. Per-instance Completed messages alone do not prove whole-job success.'
                elif re.search(r'restore|clear.before.move|move mode',lower):action='Review native ImageMaid move/clear-before-move settings and the restore destination. Confirm retained files are intentional before changing cleanup settings.'
                elif re.search(r'permission|denied|read.only|path|directory|no such file',lower):action='Check the recorded ImageMaid/Plex container-visible paths, mount access and permissions; do not recursively change unrelated media ownership.'
                else:action='Review the ImageMaid native run and Plex connectivity; correct the exact reported processing condition before its next scheduled run.'
                blocks.append(['',f'[{label}] '+('RESOLVED' if fixed else 'REVIEW REQUIRED')+' | '+safe(issue.get('severity','WARNING'),20),
                    'Container: '+safe(name,80)+'; finding ID: '+safe(issue.get('id','unknown'),80),
                    'Message: '+safe(message,900),'Source: '+safe(issue.get('source','native scheduler/run log'),250),
                    'Verified recoveries in this review: '+(', '.join(stamp(at) for at in recoveries) or 'none recorded')+(' (condition recurred afterward)' if recoveries and not fixed else ''),
                    'First observed: '+stamp(issue['firstSeen'])+'; last observed: '+stamp(issue['lastSeen'])+'; affected recorded runs/conditions: '+str(issue.get('occurrences',len(issue.get('affectedRuns',[])))),
                    ('Verified resolved: '+stamp(fixed)+'; '+safe(issue.get('resolution','Native recovery evidence recorded.'),500)) if fixed else 'Recommended action: '+action])
            if latest.get('counts'):
                summaries.append(label+' latest native summary/counts: '+safe(json.dumps(latest['counts'],ensure_ascii=False),1200)+'. No counts are inferred from a completion banner.')
            elif profile=='imagemaid':
                summaries.append('ImageMaid: move/delete/skip counts were not explicitly captured; this is not a claim of zero cleanup.')
        except (ValueError,TypeError,KeyError) as exc:
            problem=safe(str(exc),250);handoff[name]=False
        if problem:
            warnings+=1;handoff[name]=False
            blocks.append(['',f'[{label}] COVERAGE UNVERIFIED','Container: '+safe(name,80)+'; '+problem,
                           'Recommended action: inspect Docker watchdog job-evidence/collection status. Missing, skipped or truncated evidence does not resolve previous findings.'])
    return blocks,summaries,active,resolved,warnings,handoff
# END SCHEDULED JOB WEEKLY REPORT

# BEGIN MEDIA OPERATIONAL WEEKLY REPORT
# Reporting adapters consume bounded producer JSON only. No APIs, library walks
# or producer-state writes. Every count retains its observation scope.
def media_operational_reviews(data, now, cutoff, saved, safe, stamp):
    from collections import defaultdict
    blocks=[]; summary=[]; active=resolved=warnings=0; states={}
    history=dict(saved.get('cleanupObservedRuns',{})) if isinstance(saved.get('cleanupObservedRuns',{}),dict) else {}
    history={k:v for k,v in history.items() if isinstance(v,dict) and isinstance(v.get('epoch'),(int,float)) and now-14*86400<=v['epoch']<=now+300}
    producers=data.get('mediaProducers',{})
    if not isinstance(producers,dict): producers={}
    def number(v): return isinstance(v,(int,float)) and not isinstance(v,bool) and v>=0
    def integer(v): return str(int(v)) if number(v) else 'unknown'
    def count(obj,key): return integer(obj.get(key))
    def coverage(label, reason):
        nonlocal warnings
        warnings+=1; states[label]=False
        blocks.append(['',f'[{label}] COVERAGE UNVERIFIED',safe(reason,650),
                       'Next action: review the producer execution and published evidence. No clean result or recovery is inferred.'])
    def group_rows(label, rows, scope, kind='issue'):
        grouped=defaultdict(list)
        for row in rows:
            entity=row.get('entity') if isinstance(row.get('entity'),dict) else {}
            app=safe(entity.get('app',row.get('app','Monitor')),60)
            title=safe(row.get('title','not identified'),180)
            if app=='Sonarr': title=re.sub(r' - [Ss][0-9]+[Ee][0-9]+.*$', '', title)
            entity=row.get('entity') if isinstance(row.get('entity'),dict) else {}
            identity=(app,str(entity.get('id'))) if isinstance(entity.get('id'),(int,float)) and entity['id']>0 else (app,title)
            grouped[identity].append((title,row))
        for identity,entries in sorted(grouped.items()):
            app=identity[0];items=[r for _,r in entries]
            current=[r for r in items if r.get('active') is True]
            closed=[r for r in items if r.get('active') is False]
            block=['',f'[{label}] {app} | {entries[0][0]}',f'Current findings: {len(current)}; cleared/administratively closed this period: {len(closed)}.']
            reasons=defaultdict(list)
            for row in items:
                status='Pending' if row.get('active') is True and row.get('severity') not in ('WARNING','ERROR','CRITICAL') else 'Review' if row.get('active') is True else 'Closed'
                reasons[(status,safe(row.get('classification','previous warning'),100))].append(row)
            for (status,reason),matches in sorted(reasons.items()):
                block.append(f'- {status}: {reason}; {len(matches)} related record(s).')
                for row in matches[:3]:
                    block.append('  '+safe(row.get('title','not identified'),180)+'; '+safe(row.get('message') if row.get('active') is True else row.get('resolutionReason') or row.get('resolutionKind') or 'Producer marked the warning inactive; import is not inferred.',500)+'; reference: '+safe(row.get('ackId') or 'not recorded',40))
                if len(matches)>3:block.append(f'  Additional matching records: {len(matches)-3}; retained in the producer state.')
            block.append('Action taken: '+('Monitoring/reporting only here; corrective actions remain owned by the producing script. ' if current else 'Producer lifecycle closure recorded. ')+'A cleared warning does not resolve another download or prove import/replacement.')
            block.append('Next step: '+('Await guarded automation for pending work; review the specific manual/storage/policy blockers above.' if current else 'No further action for these closed reporting records; administrative closure is not verified recovery.'))
            blocks.append(block)
    for key,label,max_age in (('health','Media health',1200),('integrity','Media integrity',8*86400),('cleanup','Media cleanup',2*86400)):
        if key not in producers: continue # Older renderer fixtures/contracts remain supported.
        wrapper=producers[key]
        if not isinstance(wrapper,dict) or wrapper.get('status')!='available' or not isinstance(wrapper.get('snapshot'),dict):
            coverage(label,wrapper.get('status','invalid evidence wrapper') if isinstance(wrapper,dict) else 'invalid evidence wrapper');continue
        try:
            obj=wrapper['snapshot'];at=obj.get('epoch')
            if not number(at) or at<=0 or at>now+300:
                coverage(label,'Missing/invalid/future producer observation timestamp.');continue
            if now-at>max_age:
                coverage(label,'Last producer observation '+stamp(at)+' is stale; retained findings below are historical, not current. No recovery is inferred.')
            else: states[label]=True
            summary.append(f'{label}: status={safe(obj.get("status","unknown"),30)}; observed {stamp(at)}'+(' (historical)' if not states[label] else '')+'.')
            if key=='health':
                if obj.get('version')!=17 or not isinstance(obj.get('issues'),list) or not isinstance(obj.get('collectionCoverage'),dict):
                    coverage(label,'Unsupported health state version or missing lifecycle/collection coverage.');continue
                bad=[name for name,c in obj['collectionCoverage'].items() if not isinstance(c,dict) or (c.get('enabled',True) and (c.get('complete') is not True or not number(c.get('checkedAt')) or not now-1200<=c['checkedAt']<=now+300))]
                if bad or not obj['collectionCoverage']: coverage(label,'Collectors not currently proven complete: '+', '.join(map(str,bad[:10])) if bad else 'No collection coverage published.')
                rows=[r for r in obj['issues'] if isinstance(r,dict)]
                current=[r for r in rows if r.get('active') is True]
                attention=[r for r in current if r.get('severity') in ('ERROR','CRITICAL','WARNING')]
                informational=[r for r in current if r.get('severity') not in ('ERROR','CRITICAL','WARNING')]
                acknowledged=sum(bool(r.get('acknowledged')) for r in attention)
                changes=[r for r in rows if r.get('active') is False and number(r.get('resolvedAt')) and max(cutoff,saved.get('lastReportAt',0)+1)<=r['resolvedAt']<=now]
                administrative=[r for r in changes if re.search(r'archiv|dismiss|acknowledg|manual',str(r.get('resolutionKind','')),re.I)]
                recovered=[r for r in changes if r not in administrative]
                active+=len(attention);resolved+=len(recovered)
                summary.append(f'Media health current issues: attention={len(attention)}; acknowledged within attention={acknowledged}; informational/deferred={len(informational)}. Recorded lifecycle resolutions this period={len(recovered)}; administrative closures={len(administrative)} (not recoveries).')
                group_rows(label,current+changes,'Current and recent media outcomes')
            elif key=='integrity':
                if obj.get('schema')!=1 or obj.get('evidenceSchema')!=2 or not isinstance(obj.get('coverage'),dict):
                    coverage(label,'Unsupported integrity receipt/coverage schema.');continue
                cov=obj['coverage'];stats=obj.get('stats',{});progress=obj.get('progress',{})
                attention=obj.get('actionableFindings');candidate=obj.get('replacementCandidates');recoveries=obj.get('recoveries')
                summary.append('Integrity coverage: known='+count(cov,'knownFiles')+'; fully verified='+count(cov,'fullyVerified')+'; pending verification='+count(cov,'pendingVerification')+'. Incomplete coverage is not proof of corruption.')
                active+=int(attention) if number(attention) else 0
                summary.append('Integrity current findings='+integer(attention)+'; eligible replacement candidates='+integer(candidate)+'; producer-retained recovered actions='+integer(recoveries)+' (not weekly totals).')
                lines=['',f'[{label}] VERIFICATION AND REPLACEMENT',
                    'Automatic replacement: '+('ENABLED' if obj.get('recoveryEnabled') is True else 'DISABLED; original files retained')+'.',
                    'Latest observation: '+stamp(at)+'; last real scan: '+stamp(obj.get('lastRealScanAt',0))+'; last decode progress: '+stamp(obj.get('lastDecodeProgressAt',0))+'.',
                    'Latest run checks: quick='+count(stats,'quickPassed')+'; decoded ranges='+count(stats,'segmentsPassed')+'; full cycles='+count(stats,'cyclesCompleted')+'.',
                    'Recovery attention='+count(obj,'recoveryAttention')+'; candidate eligibility comes only from the integrity producer. No replacement is initiated by reporting.']
                if isinstance(progress,dict):
                    for library in progress.get('libraries',[])[:6]:
                        if isinstance(library,dict):
                            c=library.get('counts',{});lines.append('- '+safe(library.get('name','unknown'),80)+': verified='+count(c,'verified')+' / '+count(c,'total')+'; pending='+count(c,'awaitingVerification'))
                # Receipt contains a bounded native findings display, not the full media inventory.
                native=str(obj.get('body','')).split('Current actionable findings',1)
                if len(native)==2:
                    lines.extend('Finding example: '+safe(line[2:],400) for line in native[1].splitlines() if line.startswith('- '))
                lines.append('Next action: '+('Review producer replacement/storage evidence; audit limitations and recoverable defects do not authorize replacement.' if (number(attention) and attention>0) else 'Allow the scheduled verification cycle to continue; no corruption is inferred from pending coverage.'))
                blocks.append(lines)
            else:
                if obj.get('schema')!=1 or not isinstance(obj.get('modules'),list) or obj.get('dryRun') is not False or obj.get('mode') not in ('all','--execute'):
                    coverage(label,'A complete-scope production cleanup receipt is unavailable; previews/manual module runs are not completion evidence.');continue
                if obj.get('status') in ('RUNNING','STARTING'):
                    coverage(label,'Latest full-scope cleanup is still running; incomplete counters are not treated as a completed run.');continue
                run_id=obj.get('runId')
                if not isinstance(run_id,str) or not run_id or len(run_id)>160:
                    coverage(label,'Cleanup run identity is missing or invalid.');continue
                retained=[]
                for module in obj['modules'][:8]:
                    if not isinstance(module,dict):continue
                    metrics=module.get('metrics',{})
                    if not isinstance(metrics,dict):continue
                    counts=('retired','sidecarsQuarantined','foldersRemoved','quarantined','purgedFiles','purgedBytes','routineBackupsExpired')
                    compact={k:metrics[k] for k in counts if number(metrics.get(k))}
                    if isinstance(metrics.get('applications'),list):
                        compact['applications']=[{k:app[k] for k in counts if number(app.get(k))} for app in metrics['applications'][:8] if isinstance(app,dict)]
                    retained.append({'module':str(module.get('module','unknown'))[:40],'metrics':compact})
                history[run_id]={'epoch':at,'modules':retained}
                for module in obj['modules']:
                    if not isinstance(module,dict): coverage(label,'Invalid module result');continue
                    name=module.get('module','unknown');status=module.get('status','unknown');m=module.get('metrics',{})
                    lines=['',f'[{label}] {safe(name,40).upper()} | {safe(status,30)}',
                        'Latest production run: '+safe(run_id,100)+'; observed '+stamp(at)+'.',
                        'Reason: '+safe(module.get('reason','No reason published'),500)]
                    if status in ('FAILED','WARNING'):active+=1
                    if name=='arr':
                        for app in m.get('applications',[]):
                            lines.append('- '+safe(app.get('application','unknown'),30)+': episodes unmonitored='+count(app,'episodeActions')+'; seasons='+count(app,'seasonActions')+'; series='+count(app,'seriesActions')+'; entries retired='+count(app,'retired')+'; sidecars quarantined='+count(app,'sidecarsQuarantined')+'; empty folders removed='+count(app,'foldersRemoved')+'; pending folders='+count(app,'pendingFolderCleanup')+'; recorded errors='+count(app,'errors')+'.')
                    elif name=='sab':
                        lines.append('Payloads quarantined='+count(m,'quarantined')+'; expired application/NZB backups removed='+count(m,'routineBackupsExpired')+'; destination unverified/preserved='+count(m,'destinationUnverified')+'; active queue protected='+count(m,'protectedByQueue')+'; recorded errors='+count(m,'errors')+'.')
                    elif name=='quarantine':
                        lines.append('Purged runs='+count(m,'purgedRuns')+'; purged files='+count(m,'purgedFiles')+'; purged bytes='+count(m,'purgedBytes')+'; expired runs remaining='+count(m,'remainingExpiredRuns')+'; scan errors='+count(m,'scanErrors')+'.')
                    lines.append('Next action: '+('No intervention indicated by this module receipt.' if status=='COMPLETED' else 'The owning cleanup workflow retains pending checkpoints and rechecks next run; review the recorded reason for failed/manual cases. Budget or maintenance deferral is not a failed deletion.'))
                    blocks.append(lines)
        except (TypeError,ValueError,KeyError,AttributeError,OverflowError):
            coverage(label,"Malformed producer fields; remaining producers continue independently; no clean result inferred.")
    history=dict(sorted(history.items(),key=lambda item:item[1]['epoch'])[-64:])
    observed=[r for r in history.values() if cutoff<=r['epoch']<=now]
    totals={'retired':0,'sidecarsQuarantined':0,'foldersRemoved':0,'quarantined':0,'purgedFiles':0,'purgedBytes':0,'routineBackupsExpired':0}
    for run in observed:
        for module in run.get('modules',[]):
            metrics=module.get('metrics',{})
            for m in (metrics.get('applications',[]) if module.get('module')=='arr' else [metrics]):
                for key in totals:
                    if number(m.get(key)):totals[key]+=m[key]
    if 'cleanup' in producers:
        summary.append('Cleanup sampled seven-day known-counter totals ('+str(len(observed))+' distinct observed production run(s); missed runs are not reconstructed): retired='+integer(totals['retired'])+'; sidecars quarantined='+integer(totals['sidecarsQuarantined'])+'; empty folders removed='+integer(totals['foldersRemoved'])+'; SAB payloads quarantined='+integer(totals['quarantined'])+'; metadata-bin files purged='+integer(totals['purgedFiles'])+'; purged bytes='+integer(totals['purgedBytes'])+'.')
    notify=bool(active or resolved or warnings or any(totals.values()))
    return blocks,summary,active,resolved,warnings,states,history,notify
# END MEDIA OPERATIONAL WEEKLY REPORT

# BEGIN MEDIA PROTECTION WEEKLY REPORT
# Read-only maintenance, protection and update adapters. Do not follow paths
# supplied by receipts, invoke apps, wake ISS or independently rehash payloads.
def media_protection_reviews(data, now, cutoff, saved, safe, stamp):
    from collections import defaultdict
    wrappers=data.get('protectionProducers',{})
    if not isinstance(wrappers,dict):wrappers={}
    blocks=[];summary=[];states={};active=warnings=completed=0;operated=False
    def number(v):return isinstance(v,(int,float)) and not isinstance(v,bool) and v>=0
    def moment(v):return number(v) and 0<v<=now+300
    def problem(label,reason):
        nonlocal warnings
        warnings+=1;states[label]=False
        blocks.append(['',f'[{label}] COVERAGE UNVERIFIED',safe(reason,650),
                       'Next action: review the owning producer receipt/execution; reporting did not rerun maintenance, wake ISS or change applications.'])
    def read(key,label):
        if key not in wrappers:return None
        w=wrappers[key]
        if not isinstance(w,dict) or w.get('status')!='available' or not isinstance(w.get('snapshot'),dict):
            problem(label,w.get('status','Invalid producer wrapper') if isinstance(w,dict) else 'Invalid producer wrapper');return None
        return w['snapshot']
    def timestamp(label,obj,age,key='epoch'):
        at=obj.get(key)
        if not moment(at):problem(label,'Missing/invalid/future producer timestamp.');return False
        states.setdefault(label,True)
        if now-at>age:problem(label,'Last evidence '+stamp(at)+' exceeds the configured freshness allowance; retained results are historical. No successful new operation is inferred.')
        return True
    def status_attention(status):return status in ('WARNING','ATTENTION','FAILED','ERROR','CRITICAL')
    def count(obj,key):return str(int(obj[key])) if number(obj.get(key)) else 'unknown'
    limits=data.get('protectionLimits',{})
    def age_limit(key,default):
        value=limits.get(key,default) if isinstance(limits,dict) else default
        return value if number(value) and 3600<=value<=366*86400 else default
    for key,label,default in [('plex','Plex database maintenance',8*86400),('mediaBackup','Media backup',8*86400),('vaultBackup','Vault backup',3*86400),('restore','Restore drill',35*86400)]:
        try:
            obj=read(key,label)
            if obj is None:continue
            expected={'plex':'media_plex_dbrepair','mediaBackup':'backup_media_remote','vaultBackup':'backup_vault_remote','restore':'backup_restore_drill'}[key]
            if obj.get('name')!=expected or not isinstance(obj.get('status'),str):problem(label,'Producer identity/status mismatch.');continue
            if not timestamp(label,obj,age_limit(key,default)):continue
            status=obj['status'];reason=safe(obj.get('summary','No producer summary supplied'),900)
            operated=operated or (max(cutoff,saved.get('lastReportAt',0)+1)<=obj['epoch']<=now and status in ('OK','WARNING'))
            if status_attention(status):active+=1
            summary.append(f'{label}: recorded status={safe(status,30)}; observed {stamp(obj["epoch"])}'+(' (historical)' if not states[label] else '')+'.')
            lines=['',f'[{label}] {safe(status,30)}','Observed: '+stamp(obj['epoch'])+'; runtime seconds='+count(obj,'duration_seconds')+'.','Recorded outcome: '+reason]
            if key=='plex':
                # The native receipt currently supplies aggregate operational counters.
                counters=dict(re.findall(r'\b(processed|successful|failed|repaired|healthy|warnings|errors|recovered)=(\d+)\b',str(obj.get('summary',''))))
                if counters:lines.append('Latest maintenance counts: '+'; '.join(name+'='+value for name,value in counters.items())+'.')
                lines.append('Scope: latest recorded DBRepair run across its configured Plex instances; no new database check was performed by reporting.')
            elif key in ('mediaBackup','vaultBackup'):
                lines.append('Latest execution: copy='+safe(obj.get('copy','unverified'),40)+'; verification='+safe(obj.get('verification','unverified'),80)+'; phase='+safe(obj.get('phase','unknown'),40)+'; shutdown='+safe(obj.get('shutdown','not recorded'),40)+'.')
                if key=='mediaBackup':
                    success=read('mediaSuccess',label)
                    if success is not None:
                        jobs=success.get('jobs')
                        if success.get('schema')!=2 or success.get('name')!='backup_media_remote' or success.get('status')!='OK' or success.get('copy')!='OK' or success.get('verification')!='rsync_transfer_verified' or not isinstance(success.get('runId'),str) or not success.get('runId') or not re.fullmatch(r'[a-f0-9]{64}',str(success.get('policySha256',''))) or not isinstance(jobs,list) or not jobs or not all(isinstance(j,dict) and type(j.get('exitCode')) is int and j['exitCode']==0 for j in jobs):
                            problem(label,'Media last-success receipt does not prove complete successful rsync jobs.')
                        elif timestamp(label,success,age_limit(key,default)):
                            lines.append('Last proven media copy: '+stamp(success['epoch'])+'; successful jobs='+str(len(jobs))+'; shares='+', '.join(safe(j.get('name','unknown'),60) for j in jobs[:8])+'.')
                            lines.append('Verification scope: rsync transferred-data verification; unchanged files use size/mtime. This is not a full mirror rehash or full restore test.')
                    sample=obj.get('mediaRestore')
                    if isinstance(sample,dict):lines.append('Transfer-linked restore sample: '+safe(sample.get('status','unknown'),40)+'; '+safe(sample.get('summary','No sample detail recorded'),650))
                    else:lines.append('Transfer-linked restore sample: not exported by this backup receipt; no successful sample is inferred.')
                else:
                    ack=read('vaultAck',label);request=read('vaultRequest',label)
                    if ack is not None:
                        if ack.get('schema')!=1 or ack.get('verification')!='sha256' or not isinstance(ack.get('requestId'),str) or not ack.get('requestId'):
                            problem(label,'ISS acknowledgement identity/SHA verification is invalid.')
                        elif timestamp(label,ack,age_limit(key,default),'verifiedAt'):
                            lines.append('Last ISS SHA-verified generation: '+safe(ack.get('source','not recorded'),220)+'; verified '+stamp(ack['verifiedAt'])+'.')
                            if request is not None:
                                if request.get('schema')!=1 or not isinstance(request.get('generation'),str) or not re.fullmatch(r'[a-f0-9]{64}',str(request.get('manifestSha256',''))) or not moment(request.get('completedAt')):
                                    problem(label,'Current vault completion request is invalid; delivery currency is unknown.')
                                else:
                                    expected_id=request['generation'].rstrip('/').split('/')[-1]+':'+request['manifestSha256']
                                    if ack['requestId']!=expected_id or ack.get('source')!=request['generation']:
                                        active+=1;lines.append('Pending ISS protection: the latest completed local generation has not been acknowledged by this receipt. The owning backup consumer handles delivery.')
                                    else:lines.append('Latest completed local generation matches the delivered request identity.')
                    lines.append('Vault-linked restore sample: '+safe(obj.get('restoreDrill','not exported'),40)+'; recorded sample time='+stamp(obj.get('restoreDrillEpoch',0))+'. A not-due/skipped sample is not a newly passed test.')
            else:
                lines.append('Scope: only the producer-selected restore sample. A passed sample does not prove every app, media file or boot recovery path.')
            lines.append('Next action: '+('Review the recorded failure/warning and the producer recovery evidence; the report does not replay operations or change backup retention.' if status_attention(status) else 'No new action was performed by reporting; follow any producer pending/deferred outcome.'))
            blocks.append(lines)
        except (TypeError,ValueError,KeyError,AttributeError,OverflowError):problem(label,'Malformed producer fields; other sections continue independently.')
    label='Media container updates'
    try:
        obj=read('updates',label)
        if obj is not None:
            if obj.get('schema')!=1 or not isinstance(obj.get('items'),list) or not isinstance(obj.get('jobs'),list):
                problem(label,'Unsupported update journal or item/job structure.')
            elif timestamp(label,obj,3600):
                def media(row):
                    return isinstance(row,dict) and row.get('kind')=='docker' and bool(re.search(r'sonarr|radarr|sabnzbd|prowlarr|qbittorrent|recyclarr|bazarr|plex|kometa|metafusion|imagemaid|tautulli|seerr|lumunarr',str(row.get('name',''))+' '+str(row.get('identity','')),re.I))
                jobs=[r for r in obj['jobs'] if media(r)]
                pending=[r for r in jobs if r.get('status') in ('INTENT','VERIFYING','ATTENTION')]
                installed=[r for r in jobs if r.get('status')=='COMPLETED' and moment(r.get('verifiedAt')) and max(cutoff,saved.get('lastReportAt',0)+1)<=r['verifiedAt']<=now]
                invalid=[r for r in jobs if r.get('status')=='COMPLETED' and not moment(r.get('verifiedAt'))]
                if invalid:problem(label,'Completed update entries lack a valid verification timestamp; they are not counted as installed.')
                candidates=[r for r in obj['items'] if media(r) and r.get('available') is True and r.get('missingScans')==0]
                active+=sum(r.get('status')=='ATTENTION' for r in pending)
                completed+=len(installed)
                summary.append(f'Media-container updates: verified installations this period={len(installed)}; unresolved verification={len(pending)}; available candidates={len(candidates)}. Unchanged/up-to-date apps are omitted.')
                for status,rows in [('VERIFIED INSTALLED',installed),('VERIFICATION PENDING',pending)]:
                    if not rows:continue
                    lines=['',f'[{label}] {status} | {len(rows)} update(s)']
                    for r in rows[:4]:
                        lines.append('- '+safe(r.get('name','unknown'),80)+'; job='+safe(r.get('id','not recorded'),100)+'; state='+safe(r.get('status','unknown'),30)+'; verified='+stamp(r.get('verifiedAt',0)))
                        if status=='VERIFICATION PENDING':lines.append('  Evidence: '+safe(r.get('verificationDetail') or r.get('reason') or 'Native installation/readiness verification remains unresolved; native exit zero alone is not proof of success.',500))
                    if len(rows)>4:lines.append('Additional matching updates: '+str(len(rows)-4)+'; exact jobs remain in the update journal.')
                    lines.append('Next action: '+('No reinstall or rollback was performed; the coordinator verified the installed identity/configuration/readiness.' if status=='VERIFIED INSTALLED' else 'Allow scheduled verification to reconcile. Review ATTENTION outcomes using the coordinator recovery evidence; this report never forces an update or rollback.'))
                    blocks.append(lines)
                groups=defaultdict(list)
                for r in candidates:
                    since=r.get('candidateSeenAt');holds=r.get('holds',{})
                    code='CANDIDATE';why='Eligible candidate awaiting coordinator checks/maintenance slot; no hold evidence supplied.'
                    if r.get('checkStatus')!='VERIFIED':code='CHECK UNVERIFIED';why='Candidate check is not currently verified; no installation inferred.'
                    elif isinstance(holds,dict) and holds.get('reasons'):
                        reasons=holds['reasons']
                        if not isinstance(reasons,list) or not all(isinstance(h,dict) for h in reasons):raise ValueError('Invalid holds')
                        code=', '.join(sorted({safe(h.get('code','unknown'),60) for h in reasons}))
                        why='; '.join(safe(h.get('reason','No reason supplied'),250) for h in reasons[:3])
                        if not moment(holds.get('at')) or now-holds['at']>3600:why+=' [Hold assessment is stale/unverified; no continuing lock is inferred.]'
                    if not moment(r.get('checkedAt')) or now-r['checkedAt']>86400:
                        why+=' [Candidate check is older than 24 hours or unavailable; current availability is unverified.]'
                    prolonged=moment(since) and now-since>=age_limit('updateHold',48*3600)
                    if prolonged:active+=1
                    groups[('PROLONGED CANDIDATE' if prolonged else 'CANDIDATE',code)].append((r,why))
                for (state,code),rows in sorted(groups.items()):
                    lines=['',f'[{label}] {state} | {len(rows)} app(s) | {code}']
                    for r,why in rows[:3]:
                        lines.append('- '+safe(r.get('name','unknown'),80)+'; first candidate observed='+stamp(r.get('candidateSeenAt',0))+'; last checked='+stamp(r.get('checkedAt',0)))
                        lines.append('  Recorded hold: '+why)
                    if len(rows)>3:lines.append('Additional matching candidates: '+str(len(rows)-3)+'.')
                    lines.append('Next action: the coordinator retries in its eligible windows. Candidate age is not continuous-lock duration; no app or lock was changed by reporting.')
                    blocks.append(lines)
    except (TypeError,ValueError,KeyError,AttributeError,OverflowError):problem(label,'Malformed update journal fields; verified installation is not inferred and other report sections remain available.')
    notify=bool(active or warnings or completed or operated)
    return blocks,summary,active,warnings,states,completed,notify
# END MEDIA PROTECTION WEEKLY REPORT

mf_blocks,mf_email_blocks,mf_summary,mf_active,mf_resolved,mf_partial,mf_readback_blocks,mf_readback_stats,mf_delivery_updates,mf_resolution_updates,mf_coverage=metafusion_review()
job_blocks,job_summary,job_active,job_resolved,job_partial,job_handoff=scheduled_job_reviews(data,now,cutoff,saved,safe,stamp)
media_blocks,media_summary,media_active,media_resolved,media_partial,media_states,cleanup_runs,media_notify=media_operational_reviews(data,now,cutoff,saved,safe,stamp)
protection_blocks,protection_summary,protection_active,protection_partial,protection_states,updates_completed,protection_notify=media_protection_reviews(data,now,cutoff,saved,safe,stamp)

# Retain raw producer failures. Exact downtime proof changes presentation, not
# the native result or resolution status. A later unrelated affected run makes
# the same issue actionable again; historical maintenance is reported once.
def maintenance_only(issue):
    if issue.get("message") not in ("Config Error: No libraries were found in config", "Plex Error: Plex URL is probably invalid"):
        return False
    affected=issue.get("affectedRuns",[])
    rows=issue.get("maintenanceProofs",[])
    if not isinstance(affected,list) or not isinstance(rows,list):
        return False
    proofs={p.get("startedAt") for p in rows if isinstance(p,dict) and all(isinstance(p.get(k),(int,float)) and not isinstance(p.get(k),bool) for k in ("stoppedAt","startedAt","finishedAt","restartedAt")) and p.get("status")=="maintenance-blocked" and
            p.get("stoppedAt",0)<=p.get("startedAt",0)<=p.get("finishedAt",0)<=p.get("restartedAt",0) and p.get("nativeResult")=="failed" and p.get("successNotClaimed") is True}
    return bool(affected) and all(start in proofs for start in affected)
# Exact native empty-overlay notices are retained by the collector as INFO.
# Apply the same policy to older catalogue entries awaiting the next scan.
def informational_overlay(issue):
    return issue.get("severity") in ("INFO", "WARNING", "WARN") and bool(re.fullmatch(
        r"No Items found for Overlay File \(\d+\) \S[^\r\n]*", str(issue.get("message", "")).strip()))
informational_overlays = [v for v in catalogue.get("issues", {}).values() if informational_overlay(v)]
maintenance_issues=[dict(value) for value in catalogue.get("issues",{}).values() if not informational_overlay(value) and maintenance_only(value) and value.get("lastSeen",0)>=max(cutoff,saved.get("lastReportAt",0)+1)]
issues = [dict(value) for value in catalogue.get("issues", {}).values()
          if not informational_overlay(value) and not maintenance_only(value) and (not value.get("resolvedAt") or value.get("resolvedAt", 0) >= max(cutoff, saved.get("lastReportAt",0)+1))]
issues.sort(key=lambda issue: (bool(issue.get("resolvedAt")), issue.get("severity") not in ("FATAL", "CRITICAL", "ERROR"), -issue.get("lastSeen", 0)))
resolved = sum(bool(issue.get("resolvedAt")) for issue in issues)
active = len(issues)-resolved
runs = [run for run in catalogue.get("runs", []) if run.get("finished", 0) >= cutoff]
partial = bool(data.get("gap") or data.get("backlog") or catalogue.get("dropped") or catalogue.get("trackingSince", now)>cutoff)
lines = ["Media stack weekly maintenance review", "Period: "+stamp(cutoff)+" to "+stamp(now)+" ("+str(zone)+")",
         f"Kometa recorded normal runs: {len(runs)}; findings needing review: {active}; verified resolved: {resolved}.",
         "Tracking started: "+stamp(catalogue.get("trackingSince", 0))+"; last scan: "+stamp(scan)+"."]
if partial:
    lines.append("Coverage is partial: collection started within this period, a log gap/backlog exists, or a capture limit was reached. Missing findings do not establish a clean week.")
if catalogue.get("dropped"):
    lines.append("Capture-limit events recorded: "+str(catalogue["dropped"])+"; the catalogue is bounded to 256 issues/128 distinct findings per run.")
if informational_overlays:
    lines.append("Informational only: "+str(len(informational_overlays))+" distinct empty-overlay notices retained; excluded from attention, recovery counts and email findings.")
latest_run = max(runs, key=lambda run: run.get("finished", 0), default={})
latest_start = latest_run.get("started", 0)
lines += mf_summary + job_summary + media_summary + protection_summary
if kometa_problem:
    lines.append(kometa_problem)
lines[0]="MEDIA STACK WEEKLY REVIEW"
lines.insert(2,"SUMMARY | Issues below are grouped by owner, classification and workflow state; counts are issue records, not repeated log lines.")
header = lines.copy()
if len(sys.argv)>8 and sys.argv[8]!="true":
    header.append("Renderer: "+safe(sys.argv[9] if len(sys.argv)>9 else "fallback",80)+"; Kometa configuration attribution omitted. Native source/library evidence is retained; missing attribution stays unknown.")
blocks = []
if maintenance_issues:
    history=["", "[Kometa] MAINTENANCE-BLOCKED | historical native failures",
             "Verified Plex stop/start intervals cover these connection-only failures. Native runs remain failed; this is not a claim that processing succeeded.",
             "Reasons: "+"; ".join(sorted({safe(issue["message"],250) for issue in maintenance_issues})),
             "Action: no YAML change is indicated by these maintenance-only findings. The watchdog awaits a later scheduled completion and keeps normal deadlines active."]
    blocks.append(history);lines.extend(history)
for number, issue in enumerate(issues, 1):
    block_start = len(lines)
    context = dict(issue.get("context", {}))
    libraries = file_libraries.get(normal_path(context.get("file", "")), set())
    if not context.get("library") and len(libraries)==1:
        context["library"] = next(iter(libraries))
    category, action, ownership = advice(issue["message"], context)
    fixed = issue.get("resolvedAt", 0)
    state = "RESOLVED: two completed runs processed the same scope without findings" if fixed else (
        "OBSERVED in latest recorded run" if latest_start in issue.get("affectedRuns", []) else "NOT RE-OBSERVED; resolution unverified")
    lines += ["", f"{number}. [Kometa] [{safe(issue.get('severity','WARNING'),20)}] {category} | {state}",
              "Library: "+safe(context.get("library") or "not identified",180),
              "YAML/source: "+safe(context.get("file") or "not identified in log context",300),
              "Scope: "+safe(context.get("kind") or "not identified",40)+"; item: "+safe(context.get("item") or "not identified",220),
              "Issue ID: "+safe(issue.get("id","unknown"),30), "Message: "+safe(issue["message"]),
              "Affected recorded runs this week: "+str(sum(epoch>=cutoff for epoch in issue.get("affectedRuns",[])))+
              "; occurrences in last affected run: "+str(issue.get("occurrencesInLatestRun",1)),
              "First observed: "+stamp(issue["firstSeen"])+"; last observed: "+stamp(issue["lastSeen"])+("; verified resolved: "+stamp(fixed) if fixed else ""),
              "Recommended action: "+action, "File ownership: "+ownership]
    if not context.get("file") and context.get("library") in library_files:
        lines.append("Configured local sources (candidates, not proven origin): "+safe("; ".join(library_files[context["library"]][:5]),700))
    blocks.append(lines[block_start:])
# Round-robin producer sections share the existing item/byte budget.
all_blocks=[]
email_candidates=[]
if kometa_problem:
    warning=["","[Kometa] COVERAGE UNVERIFIED",kometa_problem]
    all_blocks.append(warning);email_candidates.append(warning)
job_groups={label:[block for block in job_blocks if block[1].startswith("["+label+"]")] for label in ("Recyclarr","ImageMaid")}
media_groups={label:[block for block in media_blocks if len(block)>1 and block[1].startswith("["+label+"]")] for label in ("Media health","Media integrity","Media cleanup")}
protection_groups={label:[block for block in protection_blocks if len(block)>1 and block[1].startswith("["+label+"]")] for label in ("Plex database maintenance","Media backup","Vault backup","Restore drill","Media container updates")}
for groups,target in (([mf_blocks,blocks,*job_groups.values(),*media_groups.values(),*protection_groups.values()],all_blocks),([mf_email_blocks,blocks,*job_groups.values(),*media_groups.values(),*protection_groups.values()],email_candidates)):
    for index in range(max((len(group) for group in groups),default=0)):
        for group in groups:
            if index<len(group):target.append(group[index])
footer=["", "Reporting performed no YAML edits, cleanup, sync, restarts or corrective actions. Native verified recoveries describe the owning application's evidence. Urgent availability/fatal/deadline failures remain with their owning watchdog or media script. Weekly reporting does not replace immediate alerts. Existing detailed producer reviews retain their own delivery policies."]
# Group repeated Kometa/job reasons in email; the full report retains exact records.
def grouped_email_blocks(candidates):
    groups={};ordered=[]
    for block in candidates:
        heading=block[1] if len(block)>1 else ""
        if not heading.startswith(("[Kometa]","[Recyclarr]","[ImageMaid]")) and "[Kometa]" not in heading:
            ordered.append(block);continue
        clean_heading=re.sub(r"^\d+\. ","",heading)
        reasons=tuple(line for line in block if line.startswith(("Message:","Reason:","Library:","YAML/source:")))
        # Only group when a concrete reason/context is available.
        if not reasons:ordered.append(block);continue
        key=(clean_heading,reasons)
        if key not in groups:groups[key]=[];ordered.append(key)
        groups[key].append(block)
    result=[]
    for value in ordered:
        if isinstance(value,list):result.append(value);continue
        rows=groups[value]
        if len(rows)==1:result.append(rows[0]);continue
        merged=list(rows[0]);merged.insert(2,f"Matching findings: {len(rows)}; same reason, source and workflow status.")
        merged.extend("Related example: "+safe(next((line for line in row if line.startswith(('Scope:','Container:'))),'Exact record retained in full report'),350) for row in rows[1:3])
        if len(rows)>3:merged.append(f"Additional matching findings: {len(rows)-3}; full report retains their exact evidence.")
        result.append(merged)
    return result
def concise_email_block(block):
    heading=block[1] if len(block)>1 else "[Media] Review"
    if (heading.startswith("[MetaFusion]") and any(line.startswith("Related native findings:") for line in block)) or (heading.startswith("[Media health]") and any(line.startswith("Current findings:") for line in block)):
        # These are already bounded entity groups. Re-shortening to eight facts
        # would drop another output/episode outcome from the same media item.
        return ["",safe(heading,240)]+[safe(line,1800) for line in block[2:]]
    rows=[safe(line,600) for line in block[2:] if line.strip()]
    reasons=[line for line in rows if line.startswith(("Message:","Reason:","Finding:","Condition:","Evidence:","Meaning:"))]
    finding=" ".join(reasons[:2] or rows[:1])
    steps=[line.split(":",1)[1].strip() for line in rows if line.startswith(("Recommended action:","Next action:","Recommended next step:","Next eligible native retry:"))]
    facts=[line for line in rows if line not in reasons and not line.startswith(("Recommended action:","Next action:","Recommended next step:","Issue ID:","YAML/source:","File ownership:"))]
    refs=[line for line in rows if line.startswith(("Issue ID:","YAML/source:","Reference:","Container:"))]
    return ["",safe(heading,200),"Finding: "+safe(finding or heading,650),
            "Action taken: Weekly reporting only; no corrective action was performed by this report."]+[
            "Producer evidence: "+safe(line,450) for line in facts[:8]]+[
            "Recommended next step: "+safe(" ".join(steps[:2]) or "Review the owning application and the stated finding; retain uncertain outcomes for verification.",650)]+(
            ["Reference: "+safe("; ".join(refs[:2]),350)] if refs else [])
email_candidates=grouped_email_blocks(email_candidates)
email_candidates=[concise_email_block(block) for block in email_candidates]
email_header=["MEDIA STACK WEEKLY REVIEW",lines[1],
    "Finding: "+str(active+mf_active+job_active+media_active+protection_active)+" retained findings need review; "+str(resolved+mf_resolved+job_resolved+media_resolved)+" recorded resolutions/recoveries.",
    "Coverage: "+("partial/unverified evidence exists; see the affected producer groups." if partial or mf_partial or kometa_problem or job_partial or media_partial or protection_partial else "producer evidence available; this does not certify every media file or output."),
    "Related findings are grouped by owner, reason and outcome; full evidence is retained in weekly-report.txt."]
# Keep administrative closures, sampled/unknown proof and backlog scope visible.
email_header += [line for line in mf_summary+media_summary+protection_summary if re.search(r"not |unknown|unverified|incomplete|closures|observed|pending|coverage|retired|quarantined",line,re.I)]
email_lines=email_header+["", "GROUPED FINDINGS AND ACTIONS", "---------------------------"]
shown=0
# Reserve one entry per owner so a large metadata catalogue cannot hide backup,
# integrity or update attention. Rotate the remaining detail within the budget.
if len(email_candidates)>maximum:
    fixed=[];rotating=[];seen_owners=set()
    for block in email_candidates:
        match=re.search(r"\[([^]]+)\]",block[1] if len(block)>1 else "")
        owner=match.group(1) if match else "unknown"
        if owner not in seen_owners and len(fixed)<maximum:
            seen_owners.add(owner);fixed.append(block)
        else:rotating.append(block)
    offset=int(saved.get("reviewOffset",0))%len(rotating) if rotating else 0
    email_candidates=fixed+rotating[offset:]+rotating[:offset]
for block in email_candidates[:maximum]:
    if len("\n".join(email_lines+block+["Reference: weekly-report.txt"]).encode())>22000:
        break
    email_lines.extend(block); shown+=1
if shown<len(email_candidates):
    email_lines += ["",f"Email includes {shown} of {len(email_candidates)} review entries/groups. {len(email_candidates)-shown} additional entries/groups are retained with details in weekly-report.txt. All installed producers share the item/byte budget."]
if not all_blocks:
    footer.insert(0,"No actionable findings recorded. This does not certify unprocessed items or disabled operations.")
full_body="\n".join(header+[line for block in all_blocks+mf_readback_blocks for line in block]+footer)
body="\n".join(email_lines+["", "Reference: weekly-report.txt retains detailed evidence and coverage. Corrective actions remain with the owning application/script."])
if len(body.encode())>24000:
    body=body.encode()[:23000].decode(errors="ignore")+"\n[Email size limit reached; full details retained.]"
schedule_key = f"{zone}/{weekday}/{hour}/{minute}"
next_due = saved.get("nextDue", next_review()) if saved.get("scheduleKey")==schedule_key else next_review()
due = now >= next_due
new_state = {**saved, "schema":1, "scheduleKey":schedule_key, "lastCheckedAt":now, "nextDue":next_review() if due else next_due,
             "renderer":(sys.argv[9] if len(sys.argv)>9 else "not supplied"), "lastEvidenceAt":scan, "kometaEvidenceOk":not bool(kometa_problem),
             "metafusionEvidenceOk":not mf_partial,"metafusionReadback":mf_readback_stats,"metafusionExtractionCoverage":mf_coverage,"producerEvidenceOk":job_handoff,"mediaEvidenceOk":media_states,"cleanupObservedRuns":cleanup_runs,"protectionEvidenceOk":protection_states,"reportCapabilities":["scheduled-job-review-v1","metafusion-summary-v2","metafusion-readback-v2","metafusion-extraction-coverage-v1","media-operations-review-v1","media-protection-review-v1"],"lastReportAt":saved.get("lastReportAt",0),"reviewOffset":int(saved.get("reviewOffset",0))+(max(1,maximum-4) if due else 0)}
if due:
    new_state["lastReportAt"] = now
    if mf_delivery_updates or mf_resolution_updates:
        for ledger_name,updates,limit in (("metafusionReadbackDelivered",mf_delivery_updates,4096),("metafusionResolutionsDelivered",mf_resolution_updates,8192)):
            ledger,evicted=metafusion_bound_ledger(metafusion_delivery_ledger(ledger_name),updates,limit)
            new_state[ledger_name]=ledger
            if evicted:
                new_state["metafusionDeliveryTrackingLimitedAt"]=now
                body+="\nDelivery tracking limit reached: "+str(evicted)+" older identities expired; old retained observations may be reported again."
                full_body+="\nDelivery tracking limit reached: "+str(evicted)+" older identities expired; old retained observations may be reported again."
print(json.dumps({"state":new_state,"due":due,"send":due and (bool(mf_blocks or blocks or job_blocks or kometa_problem) or media_notify or protection_notify),"actionable":active+mf_active+job_active+media_active+protection_active,"resolved":resolved+mf_resolved+job_resolved+media_resolved,
                  "metafusionOpen":mf_active,"metafusionResolved":mf_resolved,"metafusionReadback":mf_readback_stats,"metafusionExtractionCoverage":mf_coverage,
                  "coverageWarnings":int(bool(kometa_problem))+int(mf_partial)+job_partial+media_partial+protection_partial,"partial":partial or mf_partial or bool(kometa_problem) or bool(job_partial) or bool(media_partial) or bool(protection_partial),"verifiedMediaUpdates":updates_completed,"body":body,"fullBody":full_body,"preview":preview=="true"}))
PYWEEKLY
)" || { rm -f "$input" "$result" "$saved"; return 1; }
    stack_report_render "$program" "$epoch" "$input" "$result" "$preview" || rc=$?
    if ((rc!=0)) || ! jq -e '.state.schema==1 and (.body|type=="string")' "$result" >/dev/null 2>&1; then
        rm -f "$input" "$result" "$saved"; usr_ops_log_line ERROR reporting 'Weekly evidence collection failed; delivery deadline retained for retry; watchdog availability reporting remains active' >&2; return 1
    fi
    if [[ "$preview" == true ]]; then jq -r .fullBody "$result"; rm -f "$input" "$result" "$saved"; return 0; fi
    local pending="$STATE_DIR/weekly-pending-notification.json" pending_temp previous_temp
    if [[ -e "$pending" ]];then
      [[ ! -L "$pending" ]] && jq -e '.state.schema==1 and .send==true and (.body|type)=="string"' "$pending" >/dev/null || { rm -f "$input" "$result" "$saved";return 1; }
      cp "$pending" "$result" || return 1
    fi
    if [[ $(jq -r .send "$result") == true ]]; then
        pending_temp=$(mktemp "$STATE_DIR/.weekly-pending.XXXXXX") || return 1
        if ! cp "$result" "$pending_temp" || ! sync -f "$pending_temp" || ! mv "$pending_temp" "$pending";then rm -f "$pending_temp";return 1;fi
    fi
    # Two weekly reports only; ordinary four-hour checks do not rotate reports.
    if [[ $(jq -r .due "$result") == true ]];then
        [[ ! -L "$STATE_DIR/weekly-report.previous.txt" ]] || return 1
        jq -r .fullBody "$result" >"$input" || return 1
        if ! cmp -s "$input" "$STATE_DIR/weekly-report.txt";then
            if [[ -f "$STATE_DIR/weekly-report.txt" ]];then
                previous_temp=$(mktemp "$STATE_DIR/.weekly-report.previous.XXXXXX") || return 1
                if ! cp "$STATE_DIR/weekly-report.txt" "$previous_temp" || ! mv "$previous_temp" "$STATE_DIR/weekly-report.previous.txt";then rm -f "$previous_temp";return 1;fi
            fi
            mv "$input" "$STATE_DIR/weekly-report.txt" || return 1
        else rm -f "$input";fi
    else rm -f "$input";fi
    if [[ $(jq -r .send "$result") == true ]]; then
        local importance=warning
        if jq -e '.actionable==0 and .coverageWarnings==0' "$result" >/dev/null; then importance=normal; fi
        if [[ ! -x "$NOTIFY_BIN" ]] || ! stack_report_notify timeout 30 "$NOTIFY_BIN" -i "$importance" -s 'Media Stack Weekly Review' -d "Weekly findings: $(jq -r .actionable "$result"); recorded resolutions: $(jq -r .resolved "$result"); coverage warnings: $(jq -r .coverageWarnings "$result")" -m "$(jq -r .body "$result")"; then
            rm -f "$result" "$saved"; usr_ops_log_line ERROR notification 'Notification delivery failed; exact report retained for retry; delivery deadline unchanged' >&2; return 1
        fi
        usr_ops_log_line INFO notification 'Completed weekly notification delivery'
    fi
    jq .state "$result" >"$saved" && mv -f "$saved" "$report_state" || { rm -f "$result" "$saved"; return 1; }
    rm -f "$result" "$pending"
}

# Expiring updater handoff: current operations finish; new conflicting work
# yields before reading/mutating app state. Never deletes or overrides a lock.
app_update_requested() {
    local scope="$1" file now boot seen=0
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || return 1
    for file in "${APP_UPDATE_REQUEST_DIR:-/run/docker-update-requests}/"*.json;do
        [[ -f "$file" && ! -L "$file" ]] || continue
        seen=$((seen+1));((seen<=128)) || break
        (( $(stat -c %s "$file" 2>/dev/null || printf 999999)<=8192 )) || continue
        if jq -e --arg scope "$scope" --arg boot "$boot" --argjson now "$now" '
          .schema==1 and .owner=="system_update_coordinator" and .boot==$boot and
          (.expires|type)=="number" and .expires>$now and .expires<=$now+1200 and
          (.scopes|type)=="array" and (.scopes|index($scope))!=null' "$file" >/dev/null 2>&1;then return 0;fi
    done
    return 1
}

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

main() {
    if [[ ${1:-} == --version ]]; then printf 'media_stack_report.sh %s\n' "$SCRIPT_VERSION"; return; fi
    if [[ ${1:-} == --help ]]; then
        printf 'Usage: bash script [--version|--weekly-report|--report-preview]\nNormal and --weekly-report runs check the weekly reporting deadline. MetaFusion owns metadata/artwork maintenance; this script reads operational evidence only. --weekly-report checks the weekly deadline only; no YAML edits. --report-preview prints the current review without email, state updates or YAML edits. Native MetaFusion findings and optional per-output Plex readback join watchdog Kometa, Recyclarr and ImageMaid catalogues, media-health lifecycle state, integrity coverage and full-scope cleanup receipts; no second log scan or media scan. Similar issues are grouped with counts and examples; cleanup totals cover observed production receipts only. Plex DB maintenance, media/vault backup proof, restore samples and verified/pending media Docker updates are included from local receipts. Up-to-date apps are omitted; prolonged candidates default to 48 hours. No ISS wake, API call, update, database check or restore is triggered. First-time readback confirmations are not counted as recoveries and do not generate all-clear mail. Only two weekly reports are retained. Healthy unchanged weeks are silent. Missing/stale exports are reported as unverified. Review defaults to Sunday 11:55 Asia/Singapore, first available invocation afterward.\n'; return
    fi
    case "${1:-}" in ''|--weekly-report|--report-preview) ;; *) return 2;; esac
    umask 077
    mountpoint -q /mnt/vault || return 1
    mkdir -p "$STATE_DIR" "$STATUS_DIR" || return 1
    exec 9>"$STATE_DIR/report.lock"; flock -n 9 || return 0
    exec {STACK_REPORT_EXPORT_FD}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}"; flock -s -n "$STACK_REPORT_EXPORT_FD" || return 0
    if [[ ${1:-} == --report-preview ]]; then weekly_media_report true; return $?; fi
    STACK_REPORT_STARTED=$(date +%s);STACK_REPORT_RUN_ID="${STACK_REPORT_STARTED}_$$";STACK_REPORT_STATUS=RUNNING;STACK_REPORT_PHASE=weekly-report;STACK_REPORT_SUMMARY='Audit started';STACK_REPORT_WEEKLY_STATUS=RUNNING
    trap 'stack_report_finish "$?"' EXIT
    if appdata_backup_deferred;then
        STACK_REPORT_STATUS=DEFERRED;STACK_REPORT_WEEKLY_STATUS=DEFERRED
        STACK_REPORT_SUMMARY="$APPDATA_BACKUP_REASON; findings and weekly delivery deadline preserved"
        return 0
    fi
    # Planned container downtime is a maintenance deferral, not failed reporting.
    exec {gate}>"${ARR_BACKUP_GATE:-/run/arr-appdata-coordination.lock}";flock -s -n "$gate" || { STACK_REPORT_STATUS=DEFERRED;STACK_REPORT_WEEKLY_STATUS=DEFERRED;STACK_REPORT_SUMMARY='Scheduled application maintenance active; reporting deferred';return 0; }
    local weekly_rc=0
    weekly_media_report false || weekly_rc=$?
    STACK_REPORT_WEEKLY_STATUS=OK;((weekly_rc==0)) || STACK_REPORT_WEEKLY_STATUS=FAILED
    [[ "${STACK_REPORT_EXPORT_LOST:-false}" != true ]] || return 75
    STACK_REPORT_PHASE=weekly-report
    STACK_REPORT_STATUS=OK
    STACK_REPORT_SUMMARY='Weekly operational report checked; application changes remain owned by their producers'
    return "$weekly_rc"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi

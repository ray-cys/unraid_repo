#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="3.10.1"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'ram_logs_watchdog.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Monitor RAM-log storage and preserve recoverable application logs.
# WORKFLOW: Check RAM logs; use native cadence and bounded archive timing; verify and retain two
#   snapshots plus current protection evidence.
# SAFETY LIMITS: A sudden loss preserves only the last completed persistent checkpoint; validate
#   archive identity and payload before replacing evidence.
# COORDINATION: Publish archive/checkpoint receipts for host and backup audits; install
#   documented persistence hooks without changing User Scripts schedules.
# REFERENCE: docs/script-reference-map.md links CLI commands, settings and workflows.
# END CURRENT OPERATIONAL PURPOSE
# BEGIN SHARED PATH DISCOVERY
pd_query() {
    local cache_enabled="${USER_SCRIPT_DISCOVERY_CACHE_ENABLE:-0}"
    case "$0" in /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) cache_enabled=1;;esac
    USER_SCRIPT_DISCOVERY_CACHE_ENABLE="$cache_enabled" php -d auto_prepend_file= -d auto_append_file= /dev/stdin "$@" <<'PATH_DISCOVERY_PHP'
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
// BEGIN DISCOVERY INVENTORY CACHE
// Credential-free RAM discovery cache. Never use this as health/action proof.
function udMeta($ids,$root){
 $m=[];foreach(['/proc/self/mountinfo','/boot/config/docker.cfg','/var/run/docker.pid'] as $f)$m[$f]=is_file($f)&&!is_link($f)?hash_file('sha256',$f):null;
 foreach($ids as $id)foreach(['config.v2.json','hostconfig.json'] as $base){$f=$root.'/containers/'.$id.'/'.$base;clearstatcache(true,$f);$st=@lstat($f);if(!$st||is_link($f)||$st['size']>1048576)return null;$m[$id.'/'.$base]=[$st['ino'],$st['mtime'],$st['ctime'],$st['size'],($st['size']<=1048576?hash_file('sha256',$f):null)];}
 foreach(array_slice(glob('/boot/config/plugins/dockerMan/templates-user/*.xml')?:[],0,512) as $f){clearstatcache(true,$f);$st=@lstat($f);$m[$f]=$st?[$st['ino'],$st['mtime'],$st['ctime'],$st['size']]:null;}
 return hash('sha256',json_encode($m));
}
function udInventory($run){
 $ids=preg_split('/\s+/',trim($run(['docker','ps','-aq','--no-trunc'])),-1,PREG_SPLIT_NO_EMPTY);sort($ids);if(count($ids)>256)throw new RuntimeException('Discovery inventory limit');
 $boot=trim(@file_get_contents('/proc/sys/kernel/random/boot_id')?:'unknown');$dir=getenv('USER_SCRIPT_DISCOVERY_CACHE_ROOT')?:'/run/user-script-discovery';$file=$dir.'/inventory.json';$uid=function_exists('posix_geteuid')?posix_geteuid():getmyuid();$cache=null;
 if($dir[0]!=='/'||is_link($dir)||is_link($file))throw new RuntimeException('Unsafe discovery cache');
 if(is_file($file)&&filesize($file)<=8388608&&fileowner($file)===$uid)$cache=json_decode(file_get_contents($file),true);
 if(is_array($cache)&&is_array($cache['objects']??null)&&is_string($cache['dockerRoot']??null)&&count($cache['objects'])===count($ids)&&array_reduce($cache['objects']??[],fn($ok,$c)=>$ok&&is_array($c)&&is_string($c['Name']??null)&&is_array($c['Config']??null)&&in_array($c['Id']??'', $ids,true)&&is_array($c['Mounts']??null)&&!isset($c['Config']['Env']),true)&&($cache['schema']??0)===1&&($cache['boot']??'')===$boot&&($cache['ids']??null)===$ids&&($cache['at']??0)<=time()&&($cache['at']??0)>=time()-15&&is_array($cache['objects']??null)&&($cache['meta']??null)!==null&&udMeta($ids,$cache['dockerRoot']??'')===$cache['meta'])return $cache['objects'];
 $all=$ids?json_decode($run(array_merge(['docker','inspect'],$ids)),true,512,JSON_THROW_ON_ERROR):[];
 $after=preg_split('/\s+/',trim($run(['docker','ps','-aq','--no-trunc'])),-1,PREG_SPLIT_NO_EMPTY);sort($after);
 if($ids!==$after||!is_array($all)||count($all)!==count($ids))throw new RuntimeException('Discovery inventory changed');
 $seen=[];$out=[];foreach($all as $c){if(!isset($c['Id'],$c['Name'],$c['Mounts'])||!in_array($c['Id'],$ids,true)||isset($seen[$c['Id']]))throw new RuntimeException('Incomplete discovery identity');$seen[$c['Id']]=true;
  $labels=[];foreach(['unraid.media.role','unraid.media.plex'] as $k)if(isset($c['Config']['Labels'][$k]))$labels[$k]=$c['Config']['Labels'][$k];
  $out[]=['Id'=>$c['Id'],'Name'=>$c['Name'],'Image'=>$c['Image']??'', 'Config'=>['Image'=>$c['Config']['Image']??'','Labels'=>$labels], 'Mounts'=>$c['Mounts'], 'HostConfig'=>['NetworkMode'=>$c['HostConfig']['NetworkMode']??'','PortBindings'=>$c['HostConfig']['PortBindings']??[]], 'NetworkSettings'=>['Ports'=>$c['NetworkSettings']['Ports']??[], 'Networks'=>array_map(fn($n)=>array_intersect_key($n,array_flip(['IPAddress','Gateway','GlobalIPv6Address','IPAMConfig','NetworkID','EndpointID'])),$c['NetworkSettings']['Networks']??[])], 'State'=>['Running'=>$c['State']['Running']??false]];
 }
 try{$root=trim($run(['docker','info','--format','{{.DockerRootDir}}']));}catch(Throwable $e){return $out;}
 if(!preg_match('~^/(?:mnt|var/lib)/[A-Za-z0-9_./-]+$~D',$root)||str_contains($root,'..'))return $out;
 $meta=udMeta($ids,$root);if($meta===null)return $out;
 if(!is_dir($dir)&&!@mkdir($dir,0700,true))return $out;
 if(is_link($dir)||fileowner($dir)!==$uid)return $out;
 $lock=@fopen($dir.'/inventory.lock','c');if(!$lock||!flock($lock,LOCK_EX|LOCK_NB))return $out;
 $tmp=tempnam($dir,'.inventory-');if($tmp!==false){chmod($tmp,0600);$encoded=json_encode(['schema'=>1,'at'=>time(),'boot'=>$boot,'ids'=>$ids,'dockerRoot'=>$root,'meta'=>$meta,'objects'=>$out],JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR);if(strlen($encoded)<=8388608&&file_put_contents($tmp,$encoded)!==false)rename($tmp,$file);if(is_file($tmp))unlink($tmp);}
 flock($lock,LOCK_UN);fclose($lock);return $out;
}
// END DISCOVERY INVENTORY CACHE
function pdInventory($all,$container){
 if(getenv('USER_SCRIPT_DISCOVERY_CACHE_ENABLE')==='1'){$objects=udInventory('pdExec');if($all)return $objects;foreach($objects as $c)if(ltrim($c['Name'],'/')===$container||$c['Id']===$container)return [$c];pdFail('Requested container absent from complete inventory');}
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

pd_notice(){ if declare -F usr_ops_log_line >/dev/null;then usr_ops_log_line INFO discovery "$*";else printf 'INFO: %s\n' "$*";fi; }

pd_error(){ local detail;detail=$(jq -r '.error // "Path discovery unavailable"' <<<"${1:-}" 2>/dev/null) || detail='Path discovery unavailable';if declare -F usr_ops_log_line >/dev/null;then usr_ops_log_line WARNING discovery "Path discovery deferred: $detail; no guessed mapping will be used" >&2;else printf 'Path discovery deferred: %s; no guessed mapping will be used.\n' "$detail" >&2;fi; }
# END SHARED PATH DISCOVERY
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

discover_ramlog_apps() {
    local boot_only="${1:-false}" paths snapshot="$STATUS_DIR/ram-log-bindings.json" next
    if paths=$(pd_query ram "$RAMLOG_PATH");then
        if mountpoint -q "$VAULT_MOUNT";then
            mkdir -p "$STATUS_DIR" || return 1
            if [[ ! -f "$snapshot" ]] || ! diff -q <(jq -S 'del(.observedAt)' "$snapshot") <(jq -S 'del(.observedAt)' <<<"$paths") >/dev/null;then
                next=$(mktemp "$STATUS_DIR/.ram-log-bindings.XXXXXX") || return 1
                printf '%s\n' "$paths" >"$next" && chmod 600 "$next" && mv "$next" "$snapshot" || return 1
            fi
        fi
    elif [[ "$boot_only" == true && -f "$snapshot" && ! -L "$snapshot" ]] &&
         jq -e --arg root "$RAMLOG_PATH" '.schema==1 and .complete==true and .root==$root and (.bindings|type)=="array" and all(.bindings[];(.directory|test("^[A-Za-z0-9][A-Za-z0-9._-]*$")))' "$snapshot" >/dev/null;then
        paths=$(cat "$snapshot")
        pd_notice 'Docker unavailable during boot preparation; using last complete installed RAM-log binding inventory'
    else pd_error "$paths";return 1;fi
    mapfile -t RAMLOG_APPS < <(jq -r '[.bindings[].directory]|unique[]' <<<"$paths")
}

# CHECKPOINT EVIDENCE: records current-boot archive metadata after read-back;
# backup_health_audit independently detects staleness without a new timer.
# Unchanged archives stay valid; empty sources require independent empty read-back.
clearLog=true
# RAM-log readiness and lifecycle monitor (Unraid User Scripts).
# Schedule: */10 * * * * (unchanged). Normal runs check RAM-log health and save
# changed logs to vault at most once per interval. Application logs are never
# deleted/truncated/rotated. --prepare is the existing PRE-DOCKER boot hook;
# it also registers a bounded unmounting_disks archive callback on every boot.
#
# RECOVERY: clean array stops/reboots/shutdowns request a final snapshot while
# vault is mounted. Sudden power loss cannot run a shutdown hook: recover the
# latest completed checkpoint instead. Changes after it may be lost, and a
# hanging/unavailable filesystem or missed schedule can make that gap longer.
# Archives are for review; old logs are never restored into active RAM paths.
#
# RETENTION: keep at most TWO completed archives: current boot's rolling snapshot
# plus the newest other boot. Each successful capture replaces the prior snapshot
# for its boot. This preserves crash evidence across repeated new-boot checkpoints.
# A temporary third archive can exist during creation/promotion; old snapshots
# are pruned only after a verified, synced replacement. Cap each compressed file
# at 256 MiB; metadata is small. Unknown/unmanaged paths are never purged.
# All archive diagnostics go to console and existing monitor health reporting,
# never a new syslog stream or additional scheduled User Script.
# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="ram_logs_watchdog"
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
# BEGIN SCHEDULED EXECUTION SUPERVISOR
if [[ "${BASH_SOURCE[0]}" == "$0" && $# == 0 && "${USR_OPS_SUPERVISED:-}" != "$OPS_SCRIPT_ID" ]];then
    sd_supervise "$0";exit $?
fi
# END SCHEDULED EXECUTION SUPERVISOR
set -uo pipefail
RAMLOG_PATH="${RAMLOG_PATH:-/mnt/ramlogs}"
RAMLOG_SIZE="${RAMLOG_SIZE:-2G}"
RAMLOG_APPS=()
WARNING_PERCENT=70
CRITICAL_PERCENT=90
RECOVER_PERCENT=65
REMINDER_SECONDS=86400
APP_WARNING_BYTES=$((512 * 1024 * 1024))
STATE_DIR="${STATE_DIR:-/run/ram_logs_watchdog}"
NOTIFY="${NOTIFY:-/usr/local/emhttp/webGui/scripts/notify}"
STATUS_DIR="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}"

ARCHIVE_ROOT="${ARCHIVE_ROOT:-/mnt/vault/cloud/logs/ram_logs_watchdog_archives}"
VAULT_MOUNT="${VAULT_MOUNT:-/mnt/vault}"
ARCHIVE_INTERVAL_SECONDS="${ARCHIVE_INTERVAL_SECONDS:-600}"
ARCHIVE_MAX_BYTES=$((256 * 1024 * 1024))
ARCHIVE_RESERVE_BYTES=$((64 * 1024 * 1024))
ARCHIVE_TIMEOUT_SECONDS=25
ARCHIVE_HOOK_ROOT="${ARCHIVE_HOOK_ROOT:-/usr/local/emhttp/plugins/ram_logs_watchdog}"
EMHTTP_EVENT="${EMHTTP_EVENT:-/usr/local/sbin/emhttp_event}"
INSTALLED_SCRIPT="${INSTALLED_SCRIPT:-/boot/config/plugins/user.scripts/scripts/ram_logs_watchdog/script}"
BOOT_ID_FILE="${BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}"
readonly SELF_PATH="$(realpath -- "${BASH_SOURCE[0]}")"
ARCHIVE_LAST_ERROR=""
RAMLOG_CHECKPOINT_LOCK="${RAMLOG_CHECKPOINT_LOCK:-/run/ram-logs-checkpoint.lock}"

# BEGIN QUIET SSH SYSLOG FILTER
ramlog_quiet_ssh_defaults() {
    cat <<'QUIETSSH'
# Managed by ram_logs_watchdog: quiet SSH sessions v1
# Persistent user-editable source; --prepare validates and installs a RAM copy.
# Only known INFO/DEBUG lifecycle messages are discarded. All other messages pass.
# Sources 192.168.50.100 (external watchdog) and .150 (Codex workstation).
# PAM/elogind PID-only lifecycle messages cannot be scoped to a source IP.
if ($inputname == "imuxsock" and $syslogseverity >= 6) then {
    if ($programname == "sshd" or $programname == "sshd-session" or $programname == "sshd-auth") then {
        if (re_match($msg, "^ *User child is on pid [0-9]+\$") or
            re_match($msg, "^ *Accepted key [^ ]+ [^ ]+ found at /root/[.]ssh/authorized_keys:[0-9]+\$") or
            re_match($msg, "^ *pam_unix[(]sshd:session[)]: session (opened for user root[(]uid=0[)] by [(]uid=0[)]|closed for user root)\$") or
            re_match($msg, "^ *Connection from 192[.]168[.]50[.](100|150) port [0-9]+ on .+\$") or
            re_match($msg, "^ *(Accepted|Postponed) publickey for root from 192[.]168[.]50[.](100|150) port [0-9]+ ssh2.*\$") or
            re_match($msg, "^ *Starting session: .+ for root from 192[.]168[.]50[.](100|150) port [0-9]+ id [0-9]+\$") or
            re_match($msg, "^ *Close session: user root from 192[.]168[.]50[.](100|150) port [0-9]+ id [0-9]+\$") or
            re_match($msg, "^ *Received disconnect from 192[.]168[.]50[.](100|150) port [0-9]+:11: disconnected by user\$") or
            re_match($msg, "^ *Disconnected from user root 192[.]168[.]50[.](100|150) port [0-9]+\$")) then {
            stop
        }
    }
    if ($programname == "elogind-daemon" or $programname == "elogind") then {
        if (re_match($msg, "^ *New session [0-9]+ of user root[.]\$") or
            re_match($msg, "^ *Session [0-9]+ logged out[.] Waiting for processes to exit[.]\$") or
            re_match($msg, "^ *Removed session [0-9]+[.]\$")) then {
            stop
        }
    }
}
QUIETSSH
}
# Persistent source, disposable runtime include. Stock SSH/PAM/rsyslog files stay intact.
RAMLOG_SYSLOG_SOURCE="${RAMLOG_SYSLOG_SOURCE:-/boot/config/custom/rsyslog.d/20-quiet-ssh-sessions.conf}"
RAMLOG_SYSLOG_TARGET="${RAMLOG_SYSLOG_TARGET:-/etc/rsyslog.d/20-quiet-ssh-sessions.conf}"
RAMLOG_SYSLOG_CONFIG="${RAMLOG_SYSLOG_CONFIG:-/etc/rsyslog.conf}"
ramlog_syslog_validate() { timeout --kill-after=2 10 rsyslogd -N1 -f "$RAMLOG_SYSLOG_CONFIG"; }
ramlog_syslog_running() {
    local pid
    pid=$(cat /var/run/rsyslogd.pid 2>/dev/null) || return 1
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null &&
      [[ $(cat "/proc/$pid/comm" 2>/dev/null) == rsyslogd ]]
}
ramlog_syslog_restart() { timeout --kill-after=2 15 /etc/rc.d/rc.rsyslogd restart; }
install_quiet_ssh_filter() (
    local source="$RAMLOG_SYSLOG_SOURCE" target="$RAMLOG_SYSLOG_TARGET" marker='# Managed by ram_logs_watchdog: quiet SSH sessions v1'
    local stage='' previous='' had_previous=false changed=false fd attempt rc=0
    [[ "$source" == /* && "$target" == /* && ! -L "$source" && ! -L "$target" && -d "${target%/*}" &&
       $(realpath -m "${source%/*}") == "${source%/*}" && $(realpath -e "${target%/*}") == "${target%/*}" ]] || { printf 'Quiet SSH filter paths unavailable/unsafe; existing logging retained.\n' >&2;return 1; }
    if [[ "$source" == /boot/* ]];then mountpoint -q /boot || { printf 'Boot storage unavailable; no shadow filter directory created.\n' >&2;return 1; };fi
    exec {fd}>"${RAMLOG_SYSLOG_LOCK:-/run/ram-logs-syslog-filter.lock}" || return 1
    flock -w 5 "$fd" || return 1
    mkdir -p -- "${source%/*}" || return 1
    if [[ ! -e "$source" ]];then
        stage=$(mktemp "${source%/*}/.quiet-ssh.XXXXXX") || return 1
        ramlog_quiet_ssh_defaults >"$stage" && chmod 644 "$stage" && mv "$stage" "$source" || { rm -f "$stage";return 1; }
        stage=''
    fi
    [[ -f "$source" ]] && grep -Fqx "$marker" "$source" || { printf 'Persistent quiet SSH filter is unrecognized; preserved without installation.\n' >&2;return 1; }
    if [[ -e "$target" ]];then
        [[ -f "$target" ]] && grep -Fqx "$marker" "$target" || { printf 'Runtime quiet SSH filter is not owned by this script; preserved.\n' >&2;return 1; }
        if cmp -s "$source" "$target";then
            ramlog_syslog_validate >/dev/null 2>&1 && ramlog_syslog_running || { printf 'Existing syslog configuration/service needs review; no restart attempted.\n' >&2;return 1; }
            usr_ops_log_line INFO preparation 'Quiet SSH filter already active; persistent source unchanged; no logger restart needed';return 0
        fi
        previous=$(mktemp "${target%/*}/.quiet-ssh-previous.XXXXXX") || return 1
        cp -p "$target" "$previous" || return 1;had_previous=true
    fi
    restore_quiet_filter() {
        if [[ "$had_previous" == true ]];then mv -f "$previous" "$target";previous='';else rm -f "$target";fi
        changed=false
    }
    cleanup_quiet_filter() {
        local exit_rc=$?
        if ((exit_rc!=0)) && [[ "$changed" == true ]];then restore_quiet_filter;fi
        [[ -z "$stage" ]] || rm -f "$stage"
        [[ -z "$previous" ]] || rm -f "$previous"
    }
    trap cleanup_quiet_filter EXIT
    stage=$(mktemp "${target%/*}/.quiet-ssh-install.XXXXXX") || return 1
    cp "$source" "$stage" && chmod 644 "$stage" && mv "$stage" "$target" || return 1
    stage='';changed=true
    if ! ramlog_syslog_validate >/dev/null 2>&1;then
        printf 'Quiet SSH filter rejected by full rsyslog validation; previous runtime configuration restored.\n' >&2;return 1
    fi
    if ! ramlog_syslog_running;then printf 'Syslog daemon is not running; runtime filter restored without starting an unverified service.\n' >&2;return 1;fi
    ramlog_syslog_restart || rc=$?
    for ((attempt=0;attempt<10;attempt++));do ramlog_syslog_running && break;sleep .2;done
    if ((rc!=0)) || ! ramlog_syslog_running;then
        restore_quiet_filter
        ramlog_syslog_validate >/dev/null 2>&1 && ramlog_syslog_restart || true
        printf 'Logger restart failed; previous runtime filter restored; inspect syslog service readiness.\n' >&2;return 1
    fi
    changed=false
    usr_ops_log_line INFO preparation "Quiet SSH filter active; persistent source=$source; known routine sessions suppressed; authentication failures, warnings/errors and unknown messages retained"
)
# END QUIET SSH SYSLOG FILTER

# This is a RAM-resident event adapter, not another User Scripts entry. The
# existing --prepare call recreates it before emhttp starts on every boot.
install_archive_hook() {
    local hook="$ARCHIVE_HOOK_ROOT/event/unmounting_disks" temp
    [[ -f "$EMHTTP_EVENT" ]] && grep -q '^# unmounting_disks' "$EMHTTP_EVENT" || {
        usr_ops_log_line INFO archive "$(printf 'Archive hook unavailable: Unraid event interface not recognized.\n')" >&2; return 1;
    }
    [[ "$ARCHIVE_HOOK_ROOT" == /usr/local/emhttp/plugins/* || "$ARCHIVE_HOOK_ROOT" == /tmp/* ]] || return 1
    [[ ! -L "$ARCHIVE_HOOK_ROOT" && $(realpath -m "$ARCHIVE_HOOK_ROOT") == "$ARCHIVE_HOOK_ROOT" &&
       "$INSTALLED_SCRIPT" == /* && "$INSTALLED_SCRIPT" != *$'\n'* ]] || return 1
    if [[ -e "$hook" ]]; then
        [[ -f "$hook" && ! -L "$hook" ]] && grep -Fqx '# Managed by ram_logs_watchdog.sh archive hook v1' "$hook" || {
            usr_ops_log_line WARNING archive "$(printf 'Unrecognized archive event hook preserved.\n')" >&2; return 1;
        }
    fi
    [[ $(realpath -m "${hook%/*}") == "${hook%/*}" ]] || return 1
    mkdir -p -- "${hook%/*}" || return 1
    temp=$(mktemp "${hook%/*}/.ramlog-hook.XXXXXX") || return 1
    {
        printf '#!/bin/bash\n# Managed by ram_logs_watchdog.sh archive hook v1\n'
        printf 'cd /\n'
        printf 'if ! /usr/bin/timeout --kill-after=2 %s /bin/bash %q --archive shutdown; then\n' "$ARCHIVE_TIMEOUT_SECONDS" "$INSTALLED_SCRIPT"
        printf '  printf "%%s\\n" "RAM-log shutdown archive incomplete; previous completed checkpoints retained." >/dev/console\nfi\nexit 0\n'
    } >"$temp" || { rm -f "$temp"; return 1; }
    chmod 755 "$temp" || { rm -f "$temp"; return 1; }
    if [[ -f "$hook" ]] && cmp -s "$temp" "$hook"; then rm -f "$temp"; return 0; fi
    mv -f -- "$temp" "$hook"
}

archive_source_inventory() {
    local files="$1" inventory="$2"
    mountpoint -q "$RAMLOG_PATH" && [[ $(findmnt -rn -T "$RAMLOG_PATH" -o FSTYPE) == tmpfs && ! -L "$RAMLOG_PATH" &&
        $(realpath -e "$RAMLOG_PATH") == "$RAMLOG_PATH" ]] || return 1
    # Do not follow links, cross mounted filesystems or archive sockets/devices.
    find "$RAMLOG_PATH" -xdev -type f -printf '%P\0' >"$files" || return 1
    sort -z -o "$files" "$files" || return 1
    find "$RAMLOG_PATH" -xdev -type f -printf '%P\0%i:%s:%T@:%C@\0' >"$inventory" || return 1
    sort -z -o "$inventory" "$inventory"
}

archive_generation_valid() {
    local dir="$1" id="${1##*/}"
    [[ "$id" =~ ^ramlogs_[0-9]{8}_[0-9]{6}_[a-f0-9-]{36}_[A-Za-z0-9]+$ &&
       -d "$dir" && ! -L "$dir" && -f "$dir/.owner" && ! -L "$dir/.owner" &&
       $(cat "$dir/.owner") == ramlog_archive ]] || return 1
    [[ -z $(find "$dir" -mindepth 1 ! -type f -print -quit) ]] || return 1
    [[ -z $(find "$dir" -mindepth 1 -maxdepth 1 ! -name .owner ! -name payload.tar.gz ! -name manifest.json ! -name SHA256SUMS -print -quit) ]] || return 1
    [[ -f "$dir/payload.tar.gz" && -f "$dir/SHA256SUMS" ]] || return 1
    jq -e '.schema==1 and (.bootId|test("^[a-f0-9-]{36}$")) and (.createdAt|type=="number")' "$dir/manifest.json" >/dev/null
}

prune_ram_logs_watchdog_archives() {
    local list="$STATE_DIR/archive-retention.list" dir boot kept=1 promoted="$1" promoted_boot
    local -A retained_boots=()
    archive_generation_valid "$promoted" || return 1
    promoted_boot=$(jq -r .bootId "$promoted/manifest.json") || return 1
    retained_boots[$promoted_boot]=1
    find "$ARCHIVE_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'ramlogs_*' -printf '%f\n' | sort -r >"$list" || return 1
    while IFS= read -r dir; do
        [[ -n "$dir" ]] || continue
        dir="$ARCHIVE_ROOT/$dir"
        archive_generation_valid "$dir" || { usr_ops_log_line WARNING archive "$(printf 'Unrecognized archive generation preserved: %s\n' "$dir")" >&2; return 1; }
        [[ "$dir" != "$promoted" ]] || continue
        boot=$(jq -r .bootId "$dir/manifest.json") || return 1
        if [[ -z "${retained_boots[$boot]:-}" ]] && ((kept<2)); then
            retained_boots[$boot]=1; kept=$((kept+1)); continue
        fi
        # Valid, known generation only; never follow directory/file links.
        rm -- "$dir/payload.tar.gz" "$dir/manifest.json" "$dir/SHA256SUMS" "$dir/.owner" && rmdir -- "$dir" || return 1
    done <"$list"
    sync -- "$ARCHIVE_ROOT"
}

# SECTION: Persistent checkpoint
# Capture and verify the current RAM logs before publishing protection evidence.
archive_ramlogs() (
    local cadence
    cadence=$(usr_scripts_schedule_evidence ram_logs_watchdog) || cadence='{}'
    cadence=$(jq -r 'if .verified==true then .intervalSeconds//0 else 0 end' <<<"$cadence")
    if [[ "$cadence" =~ ^[1-9][0-9]*$ ]] && ((cadence<ARCHIVE_INTERVAL_SECONDS));then ARCHIVE_INTERVAL_SECONDS=$cadence;fi
    umask 077
    local reason="$1" boot now work='' stage='' target files inventory fingerprint after newest='' dir available size count rc=0 temp
    local LC_ALL=C
    cleanup_archive() {
        [[ -z "$work" ]] || rm -rf -- "$work"
        if [[ -n "$stage" && -d "$stage" && ! -L "$stage" && -f "$stage/.owner" && $(cat "$stage/.owner") == ramlog_archive ]]; then
            rm -f -- "$stage/payload.tar.gz" "$stage/manifest.json" "$stage/SHA256SUMS" "$stage/.owner"
            rmdir -- "$stage" 2>/dev/null || true
        fi
    }
    trap cleanup_archive EXIT
    trap 'exit 143' TERM
    trap 'exit 130' INT
    case "$reason" in checkpoint|shutdown|manual) ;; *) return 2;; esac
    for dependency in jq flock timeout tar gzip sha256sum stat find sort df sync realpath; do command -v "$dependency" >/dev/null || return 1; done
    tar --version 2>/dev/null | grep -q 'GNU tar' || { usr_ops_log_line ERROR archive "$(printf 'Archive failed: GNU tar is required.\n')" >&2; return 1; }
    [[ "$ARCHIVE_INTERVAL_SECONDS" =~ ^[0-9]+$ ]] || return 1
    mountpoint -q "$VAULT_MOUNT" || { usr_ops_log_line ERROR archive "$(printf 'Archive failed: vault is not mounted; no shadow directory created.\n')" >&2; return 1; }
    [[ "$ARCHIVE_ROOT" == "$VAULT_MOUNT"/* && ! -L "$ARCHIVE_ROOT" && $(realpath -m "$ARCHIVE_ROOT") == "$ARCHIVE_ROOT" ]] || return 1
    mkdir -p -- "$STATE_DIR" || return 1
    exec {archive_fd}>"$STATE_DIR/archive.lock" || return 1
    if ! flock -w 5 "$archive_fd"; then usr_ops_log_line INFO archive "$(printf 'Archive deferred: another capture is active.\n')"; return 1; fi
    boot=$(cat "$BOOT_ID_FILE") || return 1
    [[ "$boot" =~ ^[a-f0-9-]{36}$ ]] || return 1
    now=$(date +%s)
    work=$(mktemp -d "$STATE_DIR/.archive-work.XXXXXX") || return 1
    files="$work/files"; inventory="$work/inventory"
    archive_source_inventory "$files" "$inventory" || { usr_ops_log_line ERROR archive "$(printf 'Archive failed: RAM-log source is unavailable or is not tmpfs.\n')" >&2; return 1; }
    [[ -s "$files" ]] || { usr_ops_log_line INFO archive "$(printf 'Archive skipped: RAM log tree has no regular files.\n')"; return 0; }
    fingerprint=$(sha256sum "$inventory" | awk '{print $1}') || return 1
    if [[ -d "$ARCHIVE_ROOT" ]]; then
        if [[ ! -f "$ARCHIVE_ROOT/.owner" || -L "$ARCHIVE_ROOT/.owner" || $(cat "$ARCHIVE_ROOT/.owner") != ram_logs_watchdog ]]; then
            usr_ops_log_line ERROR archive "$(printf 'Archive failed: existing destination is unowned; preserved.\n')" >&2; return 1
        fi
    else
        mkdir -m 700 -- "$ARCHIVE_ROOT" || return 1
        printf 'ram_logs_watchdog\n' >"$ARCHIVE_ROOT/.owner" || return 1
    fi
    # Only this worker owns the archive lock. Remove recognizable interrupted
    # staging directories; completed generations are never treated as scratch.
    while IFS= read -r -d '' dir; do
        [[ ! -L "$dir" && -f "$dir/.owner" && ! -L "$dir/.owner" && $(cat "$dir/.owner") == ramlog_archive ]] || continue
        [[ -z $(find "$dir" -mindepth 1 ! -type f -print -quit) ]] || continue
        [[ -z $(find "$dir" -mindepth 1 -maxdepth 1 ! -name .owner ! -name payload.tar.gz ! -name manifest.json ! -name SHA256SUMS -print -quit) ]] || continue
        rm -f -- "$dir/payload.tar.gz" "$dir/manifest.json" "$dir/SHA256SUMS" "$dir/.owner" && rmdir "$dir" || return 1
    done < <(find "$ARCHIVE_ROOT" -mindepth 1 -maxdepth 1 -type d -name '.ramlog-*.partial' -print0)
    while IFS= read -r dir; do
        [[ -n "$dir" ]] || continue
        if archive_generation_valid "$ARCHIVE_ROOT/$dir" && [[ $(jq -r .bootId "$ARCHIVE_ROOT/$dir/manifest.json") == "$boot" ]]; then newest="$ARCHIVE_ROOT/$dir"; break; fi
    done < <(find "$ARCHIVE_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'ramlogs_*' -printf '%f\n' | sort -r)
    [[ -z "$newest" ]] || prune_ram_logs_watchdog_archives "$newest" || return 1
    if [[ "$reason" == checkpoint && -n "$newest" ]]; then
        local epoch
        epoch=$(jq -r .createdAt "$newest/manifest.json")
        if ((now>=epoch && now-epoch<ARCHIVE_INTERVAL_SECONDS)); then usr_ops_log_line INFO archive "$(printf 'Archive checkpoint not due; last success %ss ago.\n' "$((now-epoch))")"; return 0; fi
        if [[ $(jq -r .sourceFingerprint "$newest/manifest.json") == "$fingerprint" ]]; then
            usr_ops_log_line INFO archive "$(printf 'Archive checkpoint unchanged; previous completed snapshot retained.\n')"; return 0
        fi
    fi
    available=$(df -PB1 "$ARCHIVE_ROOT" | awk 'NR==2{print $4}') || return 1
    [[ "$available" =~ ^[0-9]+$ ]] && ((available>=ARCHIVE_MAX_BYTES+ARCHIVE_RESERVE_BYTES)) || {
        usr_ops_log_line ERROR archive "$(printf 'Archive failed: insufficient vault space for the bounded archive plus reserve; previous archives retained.\n')" >&2; return 1;
    }
    stage=$(mktemp -d "$ARCHIVE_ROOT/.ramlog-$boot.XXXXXX.partial") || return 1
    printf 'ramlog_archive\n' >"$stage/.owner" || return 1
    # Bash file limits use KiB when POSIX mode is off. Limit the compressed output,
    # not source logs. GNU tar status 1 is allowed for a live, changing log file;
    # compressed integrity and headers must still verify before promotion.
    (
        set +o posix; unset POSIXLY_CORRECT
        ulimit -f "$((ARCHIVE_MAX_BYTES/1024))" || exit 2
        tar --create --use-compress-program='gzip -1' --file="$stage/payload.tar.gz" \
            --directory="$RAMLOG_PATH" --no-recursion --hard-dereference --null --verbatim-files-from --files-from="$files"
    ) 2>"$work/tar.err" || rc=$?
    if ((rc>1)); then usr_ops_log_line ERROR archive "$(printf 'Archive failed: tar exit=%s; incomplete staging discarded.\n' "$rc")" >&2; return 1; fi
    size=$(stat -c %s "$stage/payload.tar.gz") || return 1
    ((size>0 && size<=ARCHIVE_MAX_BYTES)) || return 1
    gzip -t "$stage/payload.tar.gz" || { usr_ops_log_line ERROR archive "$(printf 'Archive failed: gzip CRC verification failed.\n')" >&2; return 1; }
    tar -tzf "$stage/payload.tar.gz" >"$work/archive-list" 2>"$work/verify.err" || {
        usr_ops_log_line ERROR archive "$(printf 'Archive failed: compressed archive verification failed.\n')" >&2; return 1;
    }
    archive_source_inventory "$work/after-files" "$work/after-inventory" || return 1
    after=$(sha256sum "$work/after-inventory" | awk '{print $1}') || return 1
    count=$(tr -cd '\000' <"$files" | wc -c)
    jq -n --arg version "$SCRIPT_VERSION" --arg boot "$boot" --arg reason "$reason" --arg source "$RAMLOG_PATH" \
        --arg hash "$fingerprint" --arg after "$after" --argjson epoch "$now" --argjson count "$count" --argjson bytes "$size" --argjson tarStatus "$rc" \
        '{schema:1,scriptVersion:$version,bootId:$boot,reason:$reason,createdAt:$epoch,source:$source,
          sourceFingerprint:$hash,sourceAfterFingerprint:$after,selectedFiles:$count,compressedBytes:$bytes,tarStatus:$tarStatus,
          consistency:(if $hash==$after and $tarStatus==0 then "source metadata stable during capture" else "live best-effort; files changed during capture" end),
          recovery:"review only; never automatically restore archived logs into active application folders"}' >"$stage/manifest.json" || return 1
    (cd "$stage" && sha256sum payload.tar.gz manifest.json >SHA256SUMS && sha256sum -c SHA256SUMS >/dev/null) || return 1
    sync -- "$stage/payload.tar.gz" "$stage/manifest.json" "$stage/SHA256SUMS" "$stage/.owner" "$stage" || return 1
    target="$ARCHIVE_ROOT/ramlogs_$(date -u +%Y%m%d_%H%M%S)_${boot}_${stage##*.ramlog-$boot.}"
    target=${target%.partial}
    [[ ! -e "$target" ]] || return 1
    mv -- "$stage" "$target" || return 1
    stage=''
    sync -- "$ARCHIVE_ROOT" || return 1
    prune_ram_logs_watchdog_archives "$target" || { usr_ops_log_line INFO archive "$(printf 'Archive completed but retention needs review; existing generations preserved.\n')" >&2; return 1; }
    usr_ops_log_line INFO archive "Completed RAM-log archive: reason=$reason; files=$count; compressed=$size bytes; destination=$target; retained=at most two boot snapshots"
)

# One owner covers promotion, retention and the public checkpoint receipt.
# The timeout worker calls only the capture function, avoiding nested CLI locks.
verify_retained_ramlog_payload() {
    local dir="$1" marker="$STATE_DIR/retained-verification.json" now identity rc=0 tmp old
    now=$(date +%s)
    archive_generation_valid "$dir" || return 1
    identity=$(stat -c '%d:%i:%s:%Y:%Z' "$dir/payload.tar.gz" "$dir/manifest.json" "$dir/SHA256SUMS" | sha256sum | cut -d ' ' -f1) || return 1
    [[ ! -L "$marker" ]] || return 1
    if [[ -f "$marker" ]] && jq -e --arg path "$dir" --arg identity "$identity" --argjson now "$now" '.schema==1 and .generations[$path].identity==$identity and .generations[$path].verifiedAt<=$now and .generations[$path].verifiedAt>=$now-7*86400' "$marker" >/dev/null;then return 0;fi
    # Exact known files only; never follow names supplied by a checksum file.
    timeout --kill-after=2 12 bash -c '
      cd -- "$1" || exit 1
      [[ ! -L payload.tar.gz && ! -L manifest.json && ! -L SHA256SUMS ]] || exit 1
      [[ $(wc -l <SHA256SUMS) == 2 ]] || exit 1
      grep -Eq "^[a-f0-9]{64}  payload[.]tar[.]gz$" SHA256SUMS && grep -Eq "^[a-f0-9]{64}  manifest[.]json$" SHA256SUMS || exit 1
      sha256sum -c SHA256SUMS >/dev/null && gzip -t payload.tar.gz
    ' ramlog-verify "$dir" || rc=$?
    if ((rc!=0));then
        [[ "$rc" == 124 || "$rc" == 137 ]] && return 75
        ARCHIVE_LAST_ERROR='Retained RAM-log payload failed its checksum/CRC read-back; archives preserved for review.';return 1
    fi
    [[ $(stat -c '%d:%i:%s:%Y:%Z' "$dir/payload.tar.gz" "$dir/manifest.json" "$dir/SHA256SUMS" | sha256sum | cut -d ' ' -f1) == "$identity" ]] || return 75
    tmp=$(mktemp "$STATE_DIR/.retained-verification.XXXXXX") || return 1
    old=$(jq -ce '.generations|select(type=="object")' "$marker" 2>/dev/null) || old='{}'
    jq -n --argjson old "$old" --arg path "$dir" --arg identity "$identity" --argjson now "$now" '{schema:1,generations:($old+{($path):{identity:$identity,verifiedAt:$now}}|to_entries|sort_by(.value.verifiedAt)|.[-2:]|from_entries)}' >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$marker"
}

run_ramlog_archive() {
    local reason="$1" result rc=0 checkpoint newest='' candidate boot at files inventory started=$(date +%s)
    mkdir -p -- "$STATE_DIR" || return 1
    result=$(mktemp "$STATE_DIR/.archive-result.XXXXXX") || return 1
    timeout --kill-after=2 "$(sd_allowance archive-checkpoint "$ARCHIVE_TIMEOUT_SECONDS" 10 "$ARCHIVE_TIMEOUT_SECONDS")" /bin/bash -c 'source "$1"; archive_ramlogs "$2"' ramlog-worker "$SELF_PATH" "$reason" >"$result" 2>&1 || rc=$?
    cat "$result"
    if ((rc==0));then
        boot=$(cat "$BOOT_ID_FILE") || rc=1
        while IFS= read -r candidate;do
            if archive_generation_valid "$candidate" && [[ $(jq -r .bootId "$candidate/manifest.json") == "$boot" ]];then newest="$candidate";break;fi
        done < <(find "$ARCHIVE_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'ramlogs_*' 2>/dev/null|sort -r)
        at=$(date +%s);checkpoint=$(mktemp "$STATE_DIR/.checkpoint.XXXXXX") || rc=1
        if [[ -n "$newest" ]];then
            local retained_rc=0
            local retained_count=0 retained_dir
            while IFS= read -r retained_dir;do
                archive_generation_valid "$retained_dir" || continue
                retained_count=$((retained_count+1));((retained_count<=2)) || break
                retained_rc=0;verify_retained_ramlog_payload "$retained_dir" || retained_rc=$?
                if ((retained_rc!=0 && retained_rc!=75));then rc=1;fi
            done < <(find "$ARCHIVE_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'ramlogs_*' | sort -r)
            jq -n --arg boot "$boot" --arg path "$newest" --arg manifest "$(sha256sum "$newest/manifest.json"|cut -d ' ' -f1)" --argjson bytes "$(stat -c %s "$newest/payload.tar.gz")" --argjson at "$at" '{schema:1,bootId:$boot,checkedAt:$at,path:$path,manifestSha256:$manifest,payloadBytes:$bytes}' >"$checkpoint" || rc=1
        else
            files=$(mktemp "$STATE_DIR/.empty-files.XXXXXX");inventory=$(mktemp "$STATE_DIR/.empty-inventory.XXXXXX")
            if archive_source_inventory "$files" "$inventory" && [[ ! -s "$files" ]];then
                jq -n --arg boot "$boot" --arg source "$RAMLOG_PATH" --argjson at "$at" '{schema:1,bootId:$boot,checkedAt:$at,empty:true,source:$source}' >"$checkpoint" || rc=1
            else rc=1;fi
            rm -f -- "$files" "$inventory"
        fi
        if ((rc==0));then mv "$checkpoint" "$STATE_DIR/checkpoint.json" || rc=1;else rm -f -- "$checkpoint";fi
    fi
    if ((rc!=0));then ARCHIVE_LAST_ERROR="${ARCHIVE_LAST_ERROR:+$ARCHIVE_LAST_ERROR }Archive/checkpoint publication failed (exit=$rc). $(tail -n 3 "$result") Previous completed snapshots were retained.";fi
    ((rc!=0)) || sd_record_timing archive-checkpoint "$(( $(date +%s)-started ))" 0 || true
    rm -f -- "$result"
    return "$rc"
}

publish_ramlog_checkpoint() {
    mountpoint -q "$VAULT_MOUNT" || return 1
    mkdir -p -- "$STATUS_DIR" || return 1
    local previous="$STATUS_DIR/ram_logs_watchdog.json" temp
    temp=$(mktemp "$STATUS_DIR/.ramlog-checkpoint.XXXXXX") || return 1
    # Archive-only invocations update protection evidence without claiming a new
    # health/usage scan. Normal monitoring publishes its complete state below.
    if [[ -f "$previous" ]];then
        jq --slurpfile c "$STATE_DIR/checkpoint.json" '.checkpoint=$c[0]|.archiveCheckedAt=$c[0].checkedAt' "$previous" >"$temp"
    else
        jq -n --slurpfile c "$STATE_DIR/checkpoint.json" '{name:"ram_logs_watchdog",status:"UNVERIFIED",summary:"RAM-log checkpoint recorded; health usage has not been scanned",epoch:0,checkpoint:$c[0],archiveCheckedAt:$c[0].checkedAt}' >"$temp"
    fi || { rm -f "$temp";return 1; }
    mv "$temp" "$previous"
}

coordinated_ramlog_capture() {
    local reason="$1" health="${2:-false}" fd rc=0 monitor_rc=0
    [[ ! -L "$RAMLOG_CHECKPOINT_LOCK" ]] || return 1
    exec {fd}>"$RAMLOG_CHECKPOINT_LOCK" || return 1
    if ! flock -x -w 5 "$fd";then exec {fd}>&-;usr_ops_log_line INFO archive 'Checkpoint deferred: another archive/publication is active; next scheduled run retries';[[ "$health" == true ]] && return 0;return 75;fi
    run_ramlog_archive "$reason" || rc=$?
    if ((rc==0)) && ! publish_ramlog_checkpoint;then
        rc=1;ARCHIVE_LAST_ERROR='Checkpoint receipt publication failed; inspect the status directory. Archive evidence retained.'
    fi
    if [[ "$health" == true ]];then monitor_ramlogs || monitor_rc=$?;fi
    exec {fd}>&-
    ((monitor_rc==0)) || return "$monitor_rc"
    [[ "$health" != true ]] || return 0
    return "$rc"
}

prepare_ramlogs() {
    [[ "$RAMLOG_PATH" == /mnt/* && "$RAMLOG_PATH" != /mnt/ && ! -L "$RAMLOG_PATH" &&
       $(realpath -m "$RAMLOG_PATH") == "$RAMLOG_PATH" && "$RAMLOG_SIZE" =~ ^[1-9][0-9]*[MG]$ ]] || return 1
    if mountpoint -q "$RAMLOG_PATH"; then
        [[ $(findmnt -rn -T "$RAMLOG_PATH" -o FSTYPE) == tmpfs ]] || return 1
        usr_ops_log_line INFO archive "$(printf 'RAM logs: existing tmpfs retained; mount size and files unchanged.\n')"
    else
        if pgrep -x dockerd >/dev/null || [[ -d "$RAMLOG_PATH" && -n $(find "$RAMLOG_PATH" -mindepth 1 -print -quit) ]]; then
            usr_ops_log_line ERROR archive "$(printf 'RAM-log preparation refused: Docker is active or unmounted path is nonempty; no files changed.\n')" >&2; return 1
        fi
        mkdir -p -- "$RAMLOG_PATH" || return 1
        mount -t tmpfs -o "size=$RAMLOG_SIZE,noatime,nosuid,nodev" tmpfs "$RAMLOG_PATH" || return 1
        usr_ops_log_line INFO archive "$(printf 'RAM logs: mounted %s tmpfs before Docker startup.\n' "$RAMLOG_SIZE")"
    fi
    discover_ramlog_apps true || return 1
    local app
    for app in "${RAMLOG_APPS[@]}"; do
        [[ ! -L "$RAMLOG_PATH/$app" ]] || return 1
        mkdir -p -- "$RAMLOG_PATH/$app" || return 1
        # Only the declared tmpfs root/direct application directories, never
        # recursive file ownership changes or other host directories.
        chown 99:100 "$RAMLOG_PATH/$app" || return 1
        chmod 775 "$RAMLOG_PATH/$app" || return 1
    done
    chown 99:100 "$RAMLOG_PATH" && chmod 775 "$RAMLOG_PATH"
}

ramlog_notification_body() {
    local condition="$1" reason="$2" usage="$3" count=0 finding
    shift 3
    printf 'RAM LOG PROTECTION — %s\n\n' "$condition"
    if [[ "$condition" == OK ]];then printf 'RECOVERED: Current readiness/capacity checks passed.\n'
    else printf 'NEEDS ATTENTION\nFinding: %s\n' "$reason";fi
    if [[ -n "$ARCHIVE_LAST_ERROR" ]];then printf '\n- Archive/checkpoint: %s\n' "${ARCHIVE_LAST_ERROR:0:700}";fi
    for finding in "$@";do
      count=$((count+1));((count<=3)) || continue
      printf '\n- Large application log directory: %s\n' "$finding"
    done
    ((count<=3)) || printf '\nAdditional oversized directories: %s; full inventory retained in operational output.\n' "$((count-3))"
    printf '\nAction taken: RAM-log readiness/capacity and archive outcome checked; previous completed checkpoints retained.\n'
    if [[ "$condition" != OK ]];then
      local next=''
      [[ -z "$ARCHIVE_LAST_ERROR" ]] || next='Check vault availability/free space and checkpoint write permissions. '
      if ! [[ "$usage" =~ ^[0-9]+$ ]] || ((usage==0)) || [[ "$reason" == *binding* ]];then next+='Check the RAM-log mount and Docker log bindings. ';fi
      if [[ "$usage" =~ ^[0-9]+$ ]] && ((usage>=WARNING_PERCENT || count>0));then next+='Review the named applications and native log retention/verbosity. ';fi
      printf 'Next step: %s\n' "${next:-Review the stated protection finding.}"
    fi
}

# SECTION: RAM-log monitoring
# Check storage, checkpoint freshness and actionable archive conditions.
monitor_ramlogs() {
    local condition=OK reason='' usage=0 previous=OK last=0 now temp details='' largest='' bytes path severity=normal notification_body
    local -a findings=()
    for dependency in jq flock timeout findmnt mountpoint df stat du date; do command -v "$dependency" >/dev/null || { usr_ops_log_line INFO archive "$(printf 'Missing dependency: %s\n' "$dependency")" >&2; return 1; }; done
    mkdir -p -- "$STATE_DIR" || return 1
    exec 9>"$STATE_DIR/monitor.lock" || return 1
    flock -n 9 || return 0
    local discovery_failed=false
    discover_ramlog_apps false || discovery_failed=true
    now=$(date +%s)
    if [[ -f "$STATE_DIR/state.json" ]]; then
        jq -e '.condition|type=="string"' "$STATE_DIR/state.json" >/dev/null || { usr_ops_log_line INFO archive "$(printf 'Invalid RAM-log state preserved; no notification baseline overwritten.\n')" >&2; return 1; }
        previous=$(jq -r .condition "$STATE_DIR/state.json")
        last=$(jq -r '.notifiedAt // 0' "$STATE_DIR/state.json")
        [[ "$last" =~ ^[0-9]+$ ]] || return 1
    fi
    if ! mountpoint -q "$RAMLOG_PATH"; then
        condition=CRITICAL; reason='Dedicated RAM-log filesystem is not mounted; inspect pre-Docker boot preparation. No files were changed.'
    elif [[ $(findmnt -rn -T "$RAMLOG_PATH" -o FSTYPE) != tmpfs ]]; then
        condition=CRITICAL; reason='RAM-log path is mounted on the wrong filesystem; automatic mounting/removal prohibited while apps are running.'
    else
        usage=$(df -P "$RAMLOG_PATH" | awk 'NR==2 {gsub(/%/,"",$5);print $5}')
        [[ "$usage" =~ ^[0-9]+$ ]] || return 1
        if (( usage>=CRITICAL_PERCENT )); then condition=CRITICAL
        elif (( usage>=WARNING_PERCENT )) || [[ "$previous" != OK && "$usage" -gt "$RECOVER_PERCENT" ]]; then condition=WARNING; fi
        reason="RAM logs use ${usage}%; warning=${WARNING_PERCENT}%, critical=${CRITICAL_PERCENT}%, recovery<=${RECOVER_PERCENT}%."
        if [[ "$discovery_failed" == true ]];then [[ "$condition" == CRITICAL ]] || condition=WARNING;reason+=" Installed RAM-log binding inventory unavailable; prior bindings retained.";fi
        temp=$(mktemp "$STATE_DIR/.usage.XXXXXX") || return 1
        if timeout 8 du -sb -- "$RAMLOG_PATH"/* >"$temp" 2>/dev/null; then
            largest=$(sort -nr "$temp" | head -n 3 | awk '{printf "%s (%0.1f MiB)\n",$2,$1/1048576}')
            while read -r bytes path; do
                [[ "$bytes" =~ ^[0-9]+$ ]] || continue
                if (( bytes>=APP_WARNING_BYTES )); then findings+=("${path##*/}: $((bytes/1048576)) MiB; review its native log retention. Active logs were not deleted/truncated."); fi
            done <"$temp"
        fi
        rm -f -- "$temp"
        if (( ${#findings[@]}>0 )) && [[ "$condition" == OK ]]; then condition=WARNING; fi
        details="Largest application directories:"$'\n'"${largest:-none}"
        if (( ${#findings[@]}>0 )); then details+=$'\n'"$(printf '%s\n' "${findings[@]}")"; fi
    fi
    if [[ -n "$ARCHIVE_LAST_ERROR" ]]; then
        [[ "$condition" != OK ]] || condition=WARNING
        details+=$'\n'"$ARCHIVE_LAST_ERROR"
        reason+=" Archive protection needs attention."
    fi
    usr_ops_log_line "$( [[ "$condition" == CRITICAL ]] && printf CRITICAL || printf INFO )" monitoring "$condition: $reason | $details"
    if [[ "$condition" != "$previous" ]] || { [[ "$condition" != OK ]] && (( now-last>=REMINDER_SECONDS )); }; then
        [[ "$condition" != CRITICAL ]] || severity=alert
        [[ "$condition" != WARNING ]] || severity=warning
        notification_body=$(ramlog_notification_body "$condition" "$reason" "$usage" "${findings[@]}") || return 1
        if [[ ! -x "$NOTIFY" ]] || ! usr_ops_notify timeout 30 "$NOTIFY" -i "$severity" -s 'RAM Logs Watchdog' -d "RAM logs: $previous -> $condition" -m "$notification_body"; then
            printf 'Notification delivery failed; transition remains pending.\n' >&2; return 1
        fi
        last=$now
    fi
    temp=$(mktemp "$STATE_DIR/.state.XXXXXX") || return 1
    jq -n --arg condition "$condition" --arg reason "$reason" --argjson notifiedAt "$last" --argjson epoch "$now" '{condition:$condition,reason:$reason,notifiedAt:$notifiedAt,epoch:$epoch}' >"$temp" && mv "$temp" "$STATE_DIR/state.json" || return 1
    if mountpoint -q /mnt/vault; then
        mkdir -p -- "$STATUS_DIR" || return 1
        temp=$(mktemp "$STATUS_DIR/.ramlog.XXXXXX") || return 1
        jq --slurpfile checkpoint <(cat "$STATE_DIR/checkpoint.json" 2>/dev/null || printf '{}') --argjson checked "$(jq -r '.checkedAt // 0' "$STATE_DIR/checkpoint.json" 2>/dev/null || printf 0)" --arg name ram_logs_watchdog '{name:$name,status:.condition,summary:.reason,epoch:.epoch,archiveCheckedAt:$checked,checkpoint:($checkpoint[0] // {})}' "$STATE_DIR/state.json" >"$temp" && mv "$temp" "$STATUS_DIR/ram_logs_watchdog.json" || return 1
    fi
    [[ "$condition" != CRITICAL ]]
}
# SECTION: Run orchestration
# Dispatch preparation, checkpoint, hook or monitoring modes.
main() {
    case "${1:-}" in
        --prepare)
            local prepare_rc=0
            prepare_ramlogs && install_archive_hook || prepare_rc=$?
            install_quiet_ssh_filter || prepare_rc=1
            return "$prepare_rc";;
        --install-syslog-filter) install_quiet_ssh_filter;;
        --install-hook) install_archive_hook;;
        --archive) coordinated_ramlog_capture "${2:-manual}" false;;
        --version) printf 'ram_logs_watchdog.sh %s\n' "$SCRIPT_VERSION";;
        --help) printf 'Usage: bash script [--prepare|--install-hook|--install-syslog-filter|--archive [manual|checkpoint|shutdown]|--version]\nNative User Scripts cadence: health checks plus changed-log checkpoints. Two boot snapshots maximum, 256 MiB compressed each. --prepare mounts RAM logs before Docker, installs the shutdown event hook and restores the persistent quiet-SSH filter. --install-syslog-filter validates and applies only the persistent logging filter, restarting rsyslog when its runtime copy changes; SSH and application settings stay unchanged. --install-hook changes only the owned RAM-resident event adapter. --archive writes a vault snapshot; never restores old logs. Sudden power loss loses changes since the last successful checkpoint.\n';;
        '')
            if ! install_archive_hook; then ARCHIVE_LAST_ERROR='Archive shutdown hook unavailable; checkpoint protection remains best effort.'; fi
            coordinated_ramlog_capture checkpoint true
            ;;
        *) return 2;;
    esac
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi

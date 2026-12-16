#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="4.11.2"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'media_integrity_audit.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Detect actionable media corruption and coordinate native Arr replacement.
# WORKFLOW: Discover eligible native library scopes and verifier; run bounded sample/full
#   checks; prioritize exact native imports through the existing monitor; confirm primary-video
#   failures; track native replacement and verify imports. Benchmark optional parallel samples.
# SAFETY LIMITS: Samples are not full verification; preserve originals for Arr-owned
#   import/recycling; require two-run primary-video proof and fresh host health before recovery.
#   Preserve inactive scope evidence and private/quarantine exclusions; unverified host
#   remapping remains held.
# COORDINATION: Use Bazarr verifier/GPU capabilities; share media leases and recovery holds with
#   health, cleanup and updates. media_stack_report owns weekly reporting; no extra cron.
# LOGGING: logs/current.log plus compressed logs/archive/; latest five runs total.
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

pd_error(){ local detail;detail=$(jq -r '.error // "Path discovery unavailable"' <<<"${1:-}" 2>/dev/null) || detail='Path discovery unavailable';if declare -F usr_ops_log_line >/dev/null;then usr_ops_log_line WARNING discovery "Path discovery deferred: $detail; no guessed mapping will be used" >&2;else printf 'Path discovery deferred: %s; no guessed mapping will be used.\n' "$detail" >&2;fi; }
# END SHARED PATH DISCOVERY
# BEGIN AUTOMATION EVIDENCE
# shellcheck shell=bash
ae_document_valid() {
    local file="$1" kind="${2:-document}" size
    [[ -f "$file" && ! -L "$file" ]] || return 1
    size=$(stat -c %s "$file") || return 1
    ((size>0 && size<=67108864)) || return 1
    jq -e --arg kind "$kind" '
      type=="object" and
      all(to_entries[]|select(.key|IN("schema","version","epoch","startedAt","finishedAt","completedAt","observedAt"));
        .value==null or ((.value|type)=="number" and (.value|isfinite) and .value>=0)) and
      (if $kind=="arr-state" then all(to_entries[]|select(.key|IN("episodes","movies","seriesRetirements","movieRetirements","sidecarManifests","seriesActions","seasonActions"));(.value|type)=="object") else true end) and
      (if .deferral==null then true else .deferral.schema==1 and (.deferral.code|type)=="string" and (.deferral.eligible|type)=="boolean" end)
    ' "$file" >/dev/null 2>&1
}
# END AUTOMATION EVIDENCE
# BEGIN DYNAMIC MEDIA POLICIES
md_query() {
    local cache_enabled="${USER_SCRIPT_DISCOVERY_CACHE_ENABLE:-0}"
    case "$0" in /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) cache_enabled=1;;esac
    USER_SCRIPT_DISCOVERY_CACHE_ENABLE="$cache_enabled" MEDIA_DYNAMIC_POLICY=1 timeout --kill-after=2 60 php -d auto_prepend_file= -d auto_append_file= /dev/stdin "$@" <<'MEDIA_DYNAMIC_PHP'
<?php
// Read-only application-role and library-scope discovery. No credentials are exported.
function mdExec($args){$p=proc_open(array_merge(['timeout','--kill-after=1','10'],$args),[0=>['pipe','r'],1=>['pipe','w'],2=>['file','/dev/null','w']],$pipes);if(!is_resource($p))throw new Exception('Docker inventory unavailable');fclose($pipes[0]);$s=stream_get_contents($pipes[1],8388609);fclose($pipes[1]);$rc=proc_close($p);if($rc||strlen($s)>8388608)throw new Exception('Docker inventory unavailable/oversized');return $s;}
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
function mdInventory(){ if(getenv('USER_SCRIPT_DISCOVERY_CACHE_ENABLE')==='1')return udInventory('mdExec'); $ids=preg_split('/\s+/',trim(mdExec(['docker','ps','-aq','--no-trunc'])),-1,PREG_SPLIT_NO_EMPTY);if(count($ids)>256)throw new Exception('Docker inventory limit');$all=$ids?json_decode(mdExec(array_merge(['docker','inspect'],$ids)),true,512,JSON_THROW_ON_ERROR):[];$after=preg_split('/\s+/',trim(mdExec(['docker','ps','-aq','--no-trunc'])),-1,PREG_SPLIT_NO_EMPTY);sort($ids);sort($after);if($ids!==$after||count($all)!==count($ids)||count(array_unique(array_column($all,'Id')))!==count($ids)||array_diff($ids,array_column($all,'Id')))throw new Exception('Docker inventory changed');return $all;}
function mdCandidates($all,$role){return array_values(array_filter($all,function($c)use($role){$label=$c['Config']['Labels']['unraid.media.role']??'';$image=$c['Config']['Image']??'';return $label===$role||preg_match('~(?:^|/)'.preg_quote($role,'~').'(?::|@|$)~i',$image);}));}
function mdSelect($all,$role){$matches=mdCandidates($all,$role);if(count($matches)!==1)throw new Exception($role.': '.(count($matches)?'ambiguous installed role':'no installed role'));$c=$matches[0];if(!preg_match('/^\/[A-Za-z0-9][A-Za-z0-9_.-]*$/D',$c['Name']??''))throw new Exception('Invalid application name');return $c;}
function mdPath($p){if(!is_string($p)||!str_starts_with($p,'/')||preg_match('/[\x00-\x1f]/',$p))throw new Exception('Invalid path');$out=[];foreach(explode('/',$p) as $v){if($v===''||$v==='.')continue;if($v==='..')throw new Exception('Traversal refused');$out[]=$v;}return '/'.implode('/',$out);}
function mdBelow($p,$root){return $p===$root||str_starts_with($p,$root.'/');}
function mdMap($c,$native){$native=mdPath($native);$matches=[];foreach($c['Mounts']??[] as $m){$d=mdPath($m['Destination']);if(mdBelow($native,$d))$matches[strlen($d)][]=$m;}if(!$matches)throw new Exception('No host bind mapping');krsort($matches);$m=reset($matches);if(count($m)!==1||($m[0]['Type']??'')!=='bind')throw new Exception('Ambiguous/non-bind mapping');return mdPath(rtrim($m[0]['Source'],'/').'/'.ltrim(substr($native,strlen(mdPath($m[0]['Destination']))),'/'));}
function mdConfig($c,$native){$path=mdMap($c,$native);if(is_link($path)||!is_file($path)||filesize($path)>8388608)throw new Exception('Native configuration unavailable');return file_get_contents($path);}
function mdApi($c,$port,$path,$headers){$routes=[];foreach($c['NetworkSettings']['Ports'][$port.'/tcp']??[] as $b){$ip=$b['HostIp']??'';if(in_array($ip,['','0.0.0.0','::'],true))$ip='127.0.0.1';if(filter_var($ip,FILTER_VALIDATE_IP,FILTER_FLAG_IPV4))$routes[]=$ip.':'.$b['HostPort'];}if(($c['HostConfig']['NetworkMode']??'')==='host')$routes[]='127.0.0.1:'.$port;foreach($c['NetworkSettings']['Networks']??[] as $n)if(filter_var($n['IPAddress']??'',FILTER_VALIDATE_IP,FILTER_FLAG_IPV4))$routes[]=$n['IPAddress'].':'.$port;
 foreach(array_slice(array_unique($routes),0,2) as $route){$ch=curl_init('http://'.$route.$path);$body='';curl_setopt_array($ch,[CURLOPT_PROXY=>'',CURLOPT_HTTPHEADER=>$headers,CURLOPT_CONNECTTIMEOUT=>2,CURLOPT_TIMEOUT=>5,CURLOPT_FOLLOWLOCATION=>false,CURLOPT_WRITEFUNCTION=>function($ch,$s)use(&$body){if(strlen($body)+strlen($s)>8388608)return 0;$body.=$s;return strlen($s);}]);$ok=curl_exec($ch);$code=curl_getinfo($ch,CURLINFO_HTTP_CODE);curl_close($ch);if($ok&&$code===200)return $body;}throw new Exception('Native library API unavailable');}
function mdScopes($all,$root,$excluded){$root=mdPath($root);if(!str_starts_with($root,'/mnt/')||$root==='/mnt/user'||$root==='/mnt')throw new Exception('Unsafe media boundary');$paths=[];$sources=[];
 foreach(['sonarr','radarr'] as $role){$matches=mdCandidates($all,$role);if(!$matches)continue;$c=mdSelect($all,$role);$x=@simplexml_load_string(mdConfig($c,'/config/config.xml'),'SimpleXMLElement',LIBXML_NONET);if(!$x)throw new Exception('Arr config invalid');$port=(int)$x->Port;$key=(string)$x->ApiKey;$base=rtrim((string)$x->UrlBase,'/');if(!$key||$port<1||$port>65535||!preg_match('#^(?:/[A-Za-z0-9_-]+)*$#D',$base))throw new Exception('Arr route unverified');
  $info=json_decode(mdApi($c,$port,$base.'/api',['X-Api-Key: '.$key]),true);$version=$info['current']??null;if(!in_array($version,$role==='sonarr'?['v5','v3']:['v3'],true))throw new Exception('Unsupported Arr root contract');$rows=json_decode(mdApi($c,$port,$base.'/api/'.$version.'/rootfolder',['X-Api-Key: '.$key]),true,512,JSON_THROW_ON_ERROR);if(!is_array($rows)||!array_is_list($rows))throw new Exception('Incomplete Arr roots');foreach($rows as $r)$paths[]=['host'=>mdMap($c,$r['path']??null),'native'=>mdPath($r['path']??null),'source'=>$role];$sources[]=$role;
 }
 foreach($all as $c){if(!preg_match('~(?:^|/)(?:plex|plexmediaserver|pms-docker)(?::|@|$)~i',$c['Config']['Image']??'')&&($c['Config']['Labels']['unraid.media.plex']??'')!=='true')continue;
  $relevant=false;foreach($c['Mounts']??[] as $m)if(($m['Type']??'')==='bind'&&(mdBelow(mdPath($m['Source']),$root)||mdBelow($root,mdPath($m['Source']))))$relevant=true;if(!$relevant)continue;
  $x=@simplexml_load_string(mdConfig($c,'/config/Library/Application Support/Plex Media Server/Preferences.xml'),'SimpleXMLElement',LIBXML_NONET);$token=(string)($x['PlexOnlineToken']??'');if(!$token)throw new Exception('Plex library credentials unavailable');$sections=@simplexml_load_string(mdApi($c,32400,'/library/sections',['X-Plex-Token: '.$token]),'SimpleXMLElement',LIBXML_NONET);if(!$sections||$sections->getName()!=='MediaContainer'||!isset($sections['size'])||!ctype_digit((string)$sections['size'])||(int)$sections['size']!==count($sections->Directory))throw new Exception('Plex sections incomplete');foreach($sections->Directory as $d){if(!in_array((string)$d['type'],['show','movie'])||in_array((string)$d['title'],$excluded,true))continue;if(count($d->Location)===0)throw new Exception('Plex library locations unavailable');foreach($d->Location as $l)$paths[]=['host'=>mdMap($c,(string)$l['path']),'source'=>'plex'];}$sources[]=ltrim($c['Name'],'/');
 }
 return mdScopeFilter($paths,$root,$excluded,$sources);
}
function mdScopeFilter($paths,$root,$excluded,$sources=[]){$scopes=[];foreach($paths as $row){$host=mdPath($row['host']);if(!mdBelow($host,$root)||$host===$root)continue;$rel=substr($host,strlen($root)+1);$top=explode('/',$rel)[0];if(in_array($top,$excluded,true))continue;$scopes[$rel]=true;}if(!$scopes)throw new Exception('No eligible verified library roots');$scopes=array_keys($scopes);sort($scopes);$minimal=[];foreach($scopes as $scope){foreach($minimal as $parent)if(mdBelow($scope,$parent))continue 2;$minimal[]=$scope;}return ['schema'=>1,'hostRoot'=>$root,'libraries'=>$minimal,'sources'=>$sources,'owners'=>array_values(array_filter($paths,fn($r)=>in_array($r['source']??'', ['sonarr','radarr'],true)&&isset($r['native'])&&mdBelow(mdPath($r['host']),$root)&&$r['host']!==$root&&!in_array(explode('/',substr($r['host'],strlen($root)+1))[0],$excluded,true))),'excluded'=>$excluded,'observedAt'=>time()];}
if(getenv('MEDIA_DYNAMIC_POLICY')==='1')try{$all=mdInventory();$mode=$argv[1]??'';if($mode==='roles'){$roles=[];foreach(['bazarr','kometa','imagemaid','metafusion','qbittorrent','sonarr','radarr','sabnzbd'] as $r){$roles[$r]=array_map(fn($c)=>['container'=>ltrim($c['Name'],'/'),'id'=>$c['Id'],'running'=>$c['State']['Running']??false],mdCandidates($all,$r));}echo json_encode(['schema'=>1,'roles'=>$roles]);}elseif($mode==='role'){$c=mdSelect($all,$argv[2]);echo json_encode(['schema'=>1,'role'=>$argv[2],'container'=>ltrim($c['Name'],'/'),'id'=>$c['Id'],'running'=>$c['State']['Running']??false]);}elseif($mode==='libraries')echo json_encode(mdScopes($all,$argv[2],json_decode($argv[3],true,512,JSON_THROW_ON_ERROR)),JSON_THROW_ON_ERROR);else throw new Exception('Unknown dynamic policy operation');echo "\n";}catch(Throwable $e){echo json_encode(['schema'=>1,'error'=>$e->getMessage()]),"\n";exit(1);}
MEDIA_DYNAMIC_PHP
}
# Read-only dynamic media policies. Explicit mutation/retention limits remain unchanged.
md_role() {
    local role="$1" variable="$2" selected expected actual
    if [[ -z "${MD_ROLE_SNAPSHOT:-}" ]];then MD_ROLE_SNAPSHOT=$(md_query roles) || return 1;fi
    selected=$(jq -er --arg role "$role" '.roles[$role]|select(length==1)|.[0].container' <<<"$MD_ROLE_SNAPSHOT") || return 1
    expected=$(jq -er --arg role "$role" '.roles[$role][0].id' <<<"$MD_ROLE_SNAPSHOT") || return 1
    actual=$(timeout 6 docker inspect --format '{{.Id}}' "$selected" 2>/dev/null) || return 1
    [[ "$actual" == "$expected" ]] || { MD_ROLE_SNAPSHOT="";return 1; }
    printf -v "$variable" '%s' "$selected"
}
md_budget() {
    # Cap work before known protected maintenance; never interrupt active units.
    # Unknown schedule evidence retains the explicit cap, not a fabricated quiet window.
    local maximum="$1" name="$2" file="${MEDIA_DYNAMIC_RECEIPT:-/mnt/vault/cloud/logs/script/media_stack_report/receipts/dynamic-policy.json}" now next=0 cap load cores available total
    [[ "$maximum" =~ ^[0-9]+$ && "$maximum" -ge 1 ]] || return 1
    now=$(date +%s);cap=$maximum;MD_BUDGET_REASON='Explicit work ceiling; schedule evidence unavailable';MD_WORK_FACTOR=1
    if [[ -f "$file" && ! -L "$file" ]] && jq -e --argjson now "$now" '.schema==1 and .valid==true and .observedAt<=$now and .validUntil>=$now and (.protectedSlots|type)=="array"' "$file" >/dev/null;then
        next=$(jq -r --arg name "$name" --argjson now "$now" '[.protectedSlots[]|select(.name!=$name and .at>$now)]|map(.at)|min // 0' "$file")
        MD_BUDGET_REASON='Verified native maintenance horizon'
        if ((next>0 && next-now-120<cap));then cap=$((next-now-120));MD_BUDGET_REASON='Work capped before upcoming protected maintenance';fi
    fi
    ((cap>=0)) || cap=0
    cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
    read -r load _ </proc/loadavg || load=0
    read -r available total < <(awk '/^MemAvailable:/{a=$2}/^MemTotal:/{t=$2}END{print a+0,t+0}' /proc/meminfo)
    if awk -v l="$load" -v c="$cores" -v a="$available" -v t="$total" 'BEGIN{exit !(l>c*0.85 || (t>0 && a/t<0.15))}';then MD_WORK_FACTOR=2;fi
    if awk -v l="$load" -v c="$cores" -v a="$available" -v t="$total" 'BEGIN{exit !(l>c*1.5 || (t>0 && a/t<0.08))}';then MD_WORK_FACTOR=4;fi
    MD_WORK_SECONDS=$cap
}
# END DYNAMIC MEDIA POLICIES
# BEGIN REPORT ATTACHMENTS
# Latest-report attachments use the existing mail transport, never system-file edits.
usr_report_notify() (
    local arg native=false rc=0 temp reason message_index=-1 i
    local -a command=("$@")
    for arg in "${command[@]}";do case "$arg" in /usr/local/emhttp/webGui/scripts/notify|/usr/local/emhttp/plugins/dynamix/scripts/notify) native=true;;esac;done
    if [[ "$native" != true ]];then "${command[@]}";return $?;fi
    if ! mountpoint -q /mnt/vault;then "${command[@]}";return $?;fi
    temp=$(mktemp -d /tmp/user-report-email.XXXXXX) || return 1
    trap 'rm -rf -- "$temp"' EXIT
    chmod 700 "$temp"
    printf '%s\0' "${command[@]}" >"$temp/native.args";chmod 600 "$temp/native.args"
    usr_report_program >"$temp/delivery.php" || return 1
    timeout --signal=TERM --kill-after=5 35 php "$temp/delivery.php" send "$OPS_SCRIPT_ID" "/mnt/vault/cloud/logs/script/$OPS_SCRIPT_ID" "$USR_REPORT_FILE" "$temp/native.args" "${OPS_RUN_ID:-${RUN_ID:-${RUN_STAMP:-$$}}}" "$temp/queued-id" 2>"$temp/error" || rc=$?
    if ((rc==0));then return 0;fi
    if [[ -f "$temp/queued-id" ]];then
        local queued_id root="/mnt/vault/cloud/logs/script/$OPS_SCRIPT_ID/state/notification-delivery"
        queued_id=$(cat "$temp/queued-id")
        if [[ "$queued_id" =~ ^[a-f0-9]{64}$ ]] && { [[ -f "$root/pending/$queued_id/record.json" ]] || jq -e --arg id "$queued_id" '.id==$id and .status=="email_accepted"' "$root/latest.json" >/dev/null 2>&1; };then
            printf 'Report email is owned by the durable delivery queue; no native email replay performed.\n' >&2
            return 0
        fi
    fi
    # Once a message owns a durable snapshot, the PHP helper retains retry
    # ownership. Code 72 means no attachment email was submitted: native fallback.
    if ((rc==72));then
        reason="Attachment unavailable; summary sent through Unraid. Latest local report: $USR_REPORT_FILE"
        for ((i=0;i<${#command[@]};i++));do [[ "${command[$i]}" != -m ]] || message_index=$((i+1));done
        if ((message_index>=0));then command[$message_index]+=$'\n\n'"$reason";else command+=(-m "$reason");fi
        "${command[@]}";return $?
    fi
    cat "$temp/error" >&2
    return "$rc"
)


# Publish a bounded outcome TXT and matching local detail without mail/API calls.
# Raw detail follows the existing report lifetime; preview leaves no sidecar.
usr_report_format_file() (
    local report="$1" logical="${2:-$1}" preview="${3:-false}" temp next detail_next=''
    [[ -f "$report" && ! -L "$report" ]] || return 1
    [[ "$logical" == *.txt ]] || return 1
    [[ ! -L "$logical.details.json" ]] || return 1
    temp=$(mktemp -d /tmp/user-report-format.XXXXXX) || return 1
    trap 'rm -rf -- "$temp";rm -f -- "${next:-}" "${detail_next:-}"' EXIT
    usr_report_program >"$temp/format.php" || return 1
    local location="${logical%/*}/ (matching .txt.details.json file)" detail="$temp/detail.json"
    [[ "$preview" != true ]] || { location='';detail=''; }
    timeout --kill-after=5 20 php "$temp/format.php" format "$report" "$OPS_SCRIPT_ID" "$location" "$detail" >"$temp/report.txt" || return $?
    [[ -s "$temp/report.txt" && $(stat -c %s "$temp/report.txt") -le 921600 ]] || return 1
    next=$(mktemp "${report%/*}/.outcome-report.XXXXXX") || return 1
    if [[ -f "$detail" ]];then
        detail_next=$(mktemp "${logical%/*}/.report-detail.XXXXXX") || return 1
        cat "$detail" >"$detail_next" && chmod 600 "$detail_next" && touch --reference="$report" "$detail_next" && mv -f -- "$detail_next" "$logical.details.json" || return 1
    fi
    cat "$temp/report.txt" >"$next" && chmod --reference="$report" "$next" && touch --reference="$report" "$next" && mv -f -- "$next" "$report"
)

usr_report_program() {
    cat <<'USR_REPORT_PHP'
<?php
/* Attachment transport for embedded User Scripts. No system/configuration writes. */
const UR_REPORT_SCRIPTS=['backup_health_audit','media_health_monitor','media_cleanup','media_integrity_audit','media_plex_dbrepair','media_stack_report','system_update_coordinator'];
const UR_REPORT_LIMIT=921600;
function ur_atomic($path,$data){$tmp=tempnam(dirname($path),'.delivery-');if($tmp===false)throw new RuntimeException('Delivery staging unavailable');try{if(file_put_contents($tmp,$data)===false||!chmod($tmp,0600)||!rename($tmp,$path))throw new RuntimeException('Delivery state publication failed');}finally{if(is_file($tmp))unlink($tmp);}}
function ur_json($path,$data){ur_atomic($path,json_encode($data,JSON_UNESCAPED_SLASHES|JSON_UNESCAPED_UNICODE|JSON_THROW_ON_ERROR)."\n");}
function ur_read($path){if(is_link($path)||!is_file($path))throw new RuntimeException('Delivery record unavailable');return json_decode(file_get_contents($path),true,512,JSON_THROW_ON_ERROR);}
function ur_redact($text){
 $text=preg_replace('/[\x{1F000}-\x{1FAFF}\x{2600}-\x{27BF}\x{FE0F}\x{200D}]/u','',$text);
 $text=preg_replace('/((?:X-Api-Key|X-Plex-Token|api[_ -]?key|password|auth[_ -]?token|secret)\s*[=:]\s*[\x22\x27]?)[A-Za-z0-9+\/_=-]+/i','$1[REDACTED]',$text);
 $text=preg_replace('/(Authorization:\s*(?:Bearer|Basic)\s+)\S+/i','$1[REDACTED]',$text);
 $text=preg_replace('#(https?://)[^/\s:@]+:[^/\s@]+@#i','$1[REDACTED]@',$text);
 return preg_replace('/([?&](?:token|apikey|api_key|auth|access_token|X-Plex-Token)=)[^&\s]+/i','$1[REDACTED]',$text);
}
function ur_parse($args){
 $index=false;foreach($args as $i=>$v)if(in_array($v,['/usr/local/emhttp/webGui/scripts/notify','/usr/local/emhttp/plugins/dynamix/scripts/notify'],true)){$index=$i;break;}
 if($index===false)throw new RuntimeException('Native notifier not recognised');
 $out=['index'=>$index,'event'=>'Unraid Status','subject'=>'User Scripts report','description'=>'','message'=>'','importance'=>'normal','recipients'=>'','test'=>false,'severityIndex'=>null];
 $keys=['-e'=>'event','-s'=>'subject','-d'=>'description','-m'=>'message','-i'=>'importance','-r'=>'recipients'];
 for($i=$index+1;$i<count($args);$i++){if(isset($keys[$args[$i]])){if(!isset($args[$i+1]))throw new RuntimeException('Incomplete notification options');$key=$keys[$args[$i]];$out[$key]=$args[++$i];if($key==='importance')$out['severityIndex']=$i;}elseif($args[$i]==='-t')$out['test']=true;}
 $parts=explode(' ',trim($out['importance']));$out['importance']=$parts[0];$out['override']=isset($parts[1])&&ctype_digit($parts[1])?(int)$parts[1]:null;
 if(!in_array($out['importance'],['normal','warning','alert'],true))throw new RuntimeException('Notification severity unsupported');return $out;
}
function ur_config($native){
 $source=file_get_contents($native);
 foreach(['$overrule = strtok','($entity & 2)','$notify[$importance]'] as $marker)if(strpos($source,$marker)===false)throw new RuntimeException('Native channel routing changed');
 $GLOBALS['docroot']='/usr/local/emhttp';require_once '/usr/local/emhttp/webGui/include/Wrappers.php';$cfg=parse_plugin_cfg('dynamix',true);
 if(!isset($cfg['ssmtp'],$cfg['notify']))throw new RuntimeException('Native notification settings unavailable');return $cfg;
}
function ur_addresses($value){$list=preg_split('/[\s,;]+/',trim($value),-1,PREG_SPLIT_NO_EMPTY);if(!$list)throw new RuntimeException('No email recipient configured');foreach($list as $a)if(!filter_var($a,FILTER_VALIDATE_EMAIL))throw new RuntimeException('Configured email address unsupported');return implode(', ',$list);}
function ur_header($s){if(preg_match('/[\r\n\x00]/',$s))throw new RuntimeException('Invalid email header');return $s;}
function ur_subject($s){ur_header($s);$words=[];$chunk='';foreach(preg_split('//u',$s,-1,PREG_SPLIT_NO_EMPTY) as $ch){if(strlen($chunk.$ch)>39){$words[]='=?UTF-8?B?'.base64_encode($chunk).'?=';$chunk='';}$chunk.=$ch;}if($chunk!=='')$words[]='=?UTF-8?B?'.base64_encode($chunk).'?=';return implode("\r\n ",$words);}
// Presentation is applied only to a MIME email with a validated current report.
// Original notices, reports and operational delivery IDs remain unchanged.
function ur_email_body($message){
 $lines=[];$blank=false;
 foreach(preg_split('/\r\n|\r|\n/',$message) as $line){
  $trim=trim($line);
  if($trim===''){if(!$blank&&$lines)$lines[]='';$blank=true;continue;}
  $blank=false;
  // Commands and explicit recovery instructions may require their exact path.
  $instruction=preg_match('~^(?:[-*]\s*)?(?:sudo\b|(?:/bin/)?bash\b|docker\b|ssh\b|rsync\b|\$\s|```)|(?:recovery (?:command|instructions))\s*:|(?:next step|recommended next step|required action)\s*:.*?\b(?:run|execute|restore|copy|edit)\b~i',$trim);
  if(!$instruction){
   if(preg_match('~^(?:Reference|Ack ID|Download ID|State|Log|Wrapper log|Container log|Run report|Full report|Detailed report|Details|Report|Index|Current index|Full receipt|Media path|Observed/queued|Collected(?: for delivery)?|Queued|Monitor schedule|Runtime)\s*:~i',$trim))continue;
   // Drop report-storage Browse links; retain application links and commands.
   if(preg_match('~^https?://\S*/(?:Main|Shares)/Browse\?~i',$trim)&&preg_match('~(?:logs|reports|state)(?:%2[fF]|/)~',$trim))continue;
   $line=preg_replace('~(?:file://)?/mnt/(?:vault|user)/cloud/logs/script/[^\s;,)]+~','[attached report]',$line);
   $line=preg_replace('~/(?:mnt/vault/backup|mnt/user/backup)/system_updates/[^\s;,)]+~','[recovery evidence in attached report]',$line);
   if(preg_match('~^Last checked:\s*(.+)$~',$trim,$m))$line='Last checked: '.basename($m[1]);
  }
  $line=preg_replace('~^(\s*)(?:Recommended next step|Required action):~i','$1Next step:',$line);
  $headings=['WHAT NEEDS ATTENTION'=>'Needs attention','NEEDS ATTENTION'=>'Needs attention','UPDATED SUCCESSFULLY'=>'Completed','WAITING FOR AUTOMATIC RETRY'=>'Waiting','VERIFICATION IN PROGRESS'=>'Waiting for verification','COMPLETED'=>'Completed','WAITING'=>'Waiting'];
  if(isset($headings[strtoupper(trim($line))]))$line=$headings[strtoupper(trim($line))];
  $lines[]=rtrim($line);
 }
 return rtrim(implode("\n",$lines))."\n\nDetails: see attached report.\n";
}

function ur_mime($record,$report,$cfg){
 $p=$record['notice'];$smtp=$cfg['ssmtp'];$to=ur_addresses($p['recipients']!==''?$p['recipients']:(string)($smtp['RcptTo']??''));$from=ur_addresses((string)($smtp['root']??''));
 $boundary='=_unraid_report_'.$record['id'];$body=ur_email_body($p['message']);
 if($record['attempts']>1)$body.='Delivery note: retry '.$record['attempts'].'; report captured '.date(DATE_RFC2822,$record['queuedAt']).".\n";
 if(isset($record['nativeError']))$body.='Notification channel: '.$record['nativeError'].".\n";
 $headers=['MIME-Version: 1.0','Date: '.date(DATE_RFC2822),'Message-ID: <'.$record['id'].'@unraid-user-scripts>','From: '.ur_header($from),'Reply-To: '.ur_header($from),'Content-Type: multipart/mixed; boundary="'.$boundary.'"'];
 if(in_array($p['importance'],['warning','alert'],true)&&($smtp['SetEmailPriority']??'')==='True')$headers[]='X-Priority: 1';
 $mime="--$boundary\r\nContent-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n".chunk_split(base64_encode(ur_redact($body)),76,"\r\n");
 $mime.="--$boundary\r\nContent-Type: text/plain; charset=UTF-8; name=\"{$record['attachmentName']}\"\r\nContent-Disposition: attachment; filename=\"{$record['attachmentName']}\"\r\nContent-Transfer-Encoding: base64\r\n\r\n".chunk_split(base64_encode($report),76,"\r\n")."--$boundary--\r\n";
 return [$to,ur_subject((string)($smtp['Subject']??'').$p['subject']),$mime,implode("\r\n",$headers)];
}
function ur_native_args($record,$route){$args=$record['args'];$p=$record['notice'];$value=$p['importance'].' '.($route&~2);if($p['severityIndex']!==null)$args[$p['severityIndex']]=$value;else{$args[]='-i';$args[]=$value;}return $args;}
function ur_exec($args){$p=proc_open($args,[0=>['file','/dev/null','r'],1=>['file','/dev/null','a'],2=>['file','/dev/null','a']],$pipes);return is_resource($p)?proc_close($p):1;}
function ur_directory($root){
 foreach([$root,$root.'/state'] as $p)if(!is_dir($p)||is_link($p))throw new RuntimeException('Required script storage unavailable');
 $queue=$root.'/state/notification-delivery';foreach([$queue,$queue.'/pending'] as $p){if(is_link($p))throw new RuntimeException('Unsafe delivery storage');if(!is_dir($p)&&!mkdir($p,0700))throw new RuntimeException('Delivery storage unavailable');}return $queue;
}
function ur_queue($owner,$root,$reportPath,$args,$context,$cfg,$test=false){
 if(!in_array($owner,UR_REPORT_SCRIPTS,true))throw new RuntimeException('Script attachment policy unavailable');
 if(!$test&&$root!=='/mnt/vault/cloud/logs/script/'.$owner)throw new RuntimeException('Unexpected script delivery root');
 $notice=ur_parse($args);$route=$notice['test']?2:($notice['override']??(int)($cfg['notify'][$notice['importance']]??0));
 if(($route&2)===0)return ['nativeOnly'=>true,'args'=>$args];
 if(is_link($reportPath)||!is_file($reportPath)||realpath($reportPath)!==$reportPath||strpos($reportPath,$root.'/reports/')!==0||strtolower(pathinfo($reportPath,PATHINFO_EXTENSION))!=='txt')throw new RuntimeException('Latest TXT report unavailable or outside report storage');
 $size=filesize($reportPath);if($size===false||$size===0||$size>UR_REPORT_LIMIT)throw new RuntimeException('Latest report is empty or exceeds the 900 KiB attachment limit');
 $report=file_get_contents($reportPath);if(!is_string($report)||strlen($report)===0||strlen($report)>UR_REPORT_LIMIT)throw new RuntimeException('Report changed or became unreadable during snapshot');if(!preg_match('//u',$report))throw new RuntimeException('Latest report is not readable UTF-8 text');$report=ur_redact($report);
 // Validate configured addresses before suppressing native email.
 ur_addresses($notice['recipients']!==''?$notice['recipients']:(string)($cfg['ssmtp']['RcptTo']??''));ur_addresses((string)($cfg['ssmtp']['root']??''));
 $queue=ur_directory($root);$id=hash('sha256',$owner."\0".$context."\0".json_encode($args)."\0".hash('sha256',$report));$path="$queue/pending/$id";
 if(is_link($path))throw new RuntimeException('Unsafe pending delivery');
 if(is_file($queue.'/latest.json')){$latest=ur_read($queue.'/latest.json');if(($latest['id']??'')===$id&&($latest['status']??'')==='email_accepted')return ['alreadyAccepted'=>true,'nativeOnly'=>false];}
 if(!is_dir($path)){
  $count=0;$bytes=0;foreach(glob($queue.'/pending/*/record.json') as $r){$count++;$bytes+=filesize(dirname($r).'/report.txt');}
  if($count>=20||$bytes+strlen($report)>8388608)throw new RuntimeException('Attachment queue is full; existing pending messages retained');
  $staging=$queue.'/.pending-'.bin2hex(random_bytes(8));if(!mkdir($staging,0700))throw new RuntimeException('Queue staging unavailable');
  $record=['schema'=>1,'id'=>$id,'owner'=>$owner,'queuedAt'=>time(),'lastAttemptAt'=>0,'attempts'=>0,'nativeSubmitted'=>false,'route'=>$route,'notice'=>$notice,'args'=>$args,'attachmentName'=>preg_replace('/[^A-Za-z0-9._-]/','_',basename($reportPath)),'sha256'=>hash('sha256',$report)];
  ur_atomic($staging.'/report.txt',$report);ur_json($staging.'/record.json',$record);if(!rename($staging,$path))throw new RuntimeException('Delivery queue publication failed');ur_json($queue.'/latest.json',['schema'=>1,'id'=>$id,'status'=>'email_queued','queuedAt'=>time(),'attachmentName'=>$record['attachmentName']]);
 }
 return ['path'=>$path,'queue'=>$queue,'nativeOnly'=>false];
}
function ur_attempt($path,$cfg,$native='ur_exec',$sender=null){
 $r=ur_read($path.'/record.json');$queue=dirname(dirname($path));if(($r['schema']??0)!==1||basename($path)!==($r['id']??''))throw new RuntimeException('Invalid pending email record');
 if(($r['emailPhase']??'')==='accepted'){if(is_file($path.'/report.txt'))unlink($path.'/report.txt');unlink($path.'/record.json');rmdir($path);return true;}
 if(in_array($r['emailPhase']??'',['uncertain','oversized'],true))return false;
 if(($r['emailPhase']??'')==='submitting'&&$r['lastAttemptAt']<=time()-300){$r['emailPhase']='uncertain';ur_json($path.'/record.json',$r);ur_json($queue.'/latest.json',['schema'=>1,'status'=>'email_uncertain','id'=>$r['id'],'observedAt'=>time(),'reason'=>'Interrupted SMTP submission; no blind replay']);$native([$r['args'][$r['notice']['index']],'-i','alert','-s','User Scripts report delivery','-d','Email submission outcome unverified','-m','Finding: Attachment email submission was interrupted; its acceptance is unknown. Action taken: Frozen report retained and automatic replay paused to avoid duplicates. Next step: Check the inbox and SMTP delivery evidence before retrying. Reference: '.$r['id']]);return false;}
 if(!$r['notice']['test']&&(((int)($cfg['notify'][$r['notice']['importance']]??0))&2)===0){ur_json($queue.'/latest.json',['schema'=>1,'status'=>'email_paused_by_policy','id'=>$r['id'],'observedAt'=>time()]);return false;}
 if($r['lastAttemptAt']>time()-300)return false;
 $r['lastAttemptAt']=time();$r['attempts']++;ur_json($path.'/record.json',$r);
 if(!$r['nativeSubmitted']&&!$r['notice']['test']){
  // Record native submission separately so an email retry does not repeat UI/push.
  $rc=$native(ur_native_args($r,$r['route']));if($rc!==0){$r['nativeError']='Native notification channel returned nonzero; email delivery remains independent';}else{$r['nativeSubmitted']=true;}ur_json($path.'/record.json',$r);
 }
 $report=file_get_contents($path.'/report.txt');if(hash('sha256',$report)!==$r['sha256'])throw new RuntimeException('Pending attachment checksum mismatch');
 if(strlen($report)>UR_REPORT_LIMIT){$r['emailPhase']='oversized';ur_json($path.'/record.json',$r);ur_json($queue.'/latest.json',['schema'=>1,'status'=>'email_oversized_held','id'=>$r['id'],'reason'=>'Older immutable report exceeds the current 900 KiB cap; retained for review']);return false;}
 $mail=ur_mime($r,$report,$cfg);$r['emailPhase']='submitting';ur_json($path.'/record.json',$r);$accepted=$sender?$sender(...$mail):mail(...$mail);
 if(!$accepted){$r['emailPhase']='pending';$r['lastError']='Mail transport did not accept the attachment email';if($r['attempts']>=3&&$r['queuedAt']<=time()-3600&&!($r['deliveryAlertSubmitted']??false)){$r['deliveryAlertSubmitted']=true;ur_json($path.'/record.json',$r);$native([$r['args'][$r['notice']['index']],'-i','alert','-s','User Scripts report delivery','-d','Report email delivery remains pending','-m','Finding: The mail transport has rejected a queued report for over one hour. Action taken: Report snapshot retained; bounded retries continue. Next step: Check Unraid email settings and SMTP availability. Reference: '.$r['id']]);}ur_json($path.'/record.json',$r);ur_json($queue.'/latest.json',['schema'=>1,'status'=>'email_pending','id'=>$r['id'],'observedAt'=>time(),'attempts'=>$r['attempts']]);return false;}
 $r['emailPhase']='accepted';$r['emailAcceptedAt']=time();ur_json($path.'/record.json',$r);
 ur_json($queue.'/latest.json',['schema'=>1,'status'=>'email_accepted','id'=>$r['id'],'acceptedAt'=>time(),'attempts'=>$r['attempts'],'attachmentName'=>$r['attachmentName'],'attachmentSha256'=>$r['sha256'],'attachmentBytes'=>strlen($report),'nativeSubmitted'=>$r['nativeSubmitted']]);
 unlink($path.'/report.txt');unlink($path.'/record.json');rmdir($path);return true;
}
// Reporting only: never infer import, recovery, disposal or item identity proof.
function ur_short($value,$bytes=480){
 $s=preg_replace('/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/u','',(string)$value);$s=trim(preg_replace('/\s+/u',' ',$s));if(strlen($s)<=$bytes)return $s;
 $s=substr($s,0,$bytes-38);while($s!==''&&!preg_match('//u',$s))$s=substr($s,0,-1);
 return $s.' [shortened; full detail local]';
}
function ur_report_records($text,$owner){
 $records=[];$current=null;$parent='';$section='';$prototype=null;$contexts=[];
 $finish=function()use(&$records,&$current){if($current!==null){$empty=!$current['problem']&&!$current['action']&&!$current['result']&&!$current['facts']&&!$current['next'];if(!$empty||!in_array($current['app'],['Sonarr','Radarr'],true))$records[]=$current;}$current=null;};
 $new=function($title,$app,$status='')use(&$current){if(preg_match('/^(?:CURRENT|OTHER ACTIVE|Backup evidence)/i',$status))$status='';$current=['title'=>$title,'category'=>$title,'app'=>$app,'status'=>$status,'problem'=>[],'action'=>[],'result'=>[],'next'=>[],'refs'=>[],'facts'=>[],'library'=>'','entity'=>'','scopes'=>[],'classification'=>''];};
 foreach(explode("\n",str_replace(["\r\n","\r"],"\n",$text)) as $line){
  $s=trim($line);if($s==='')continue;
  if(preg_match('/^(?:RECOVERY LOCATIONS|Technical references|TORRENT MOVEMENT|PROGRESS|CURRENT ACTIVE FINDINGS|OTHER ACTIVE FINDINGS|CURRENT DELIVERY|Backup evidence|What needs attention|Needs attention|Completed|Waiting|UPDATED SUCCESSFULLY|WAITING FOR AUTOMATIC RETRY|VERIFICATION IN PROGRESS|NEEDS ATTENTION)(?: \([^)]*\))?:?$/i',$s)){
   $finish();$prototype=null;$section=$s;
   if(preg_match('/PROGRESS|TORRENT MOVEMENT/i',$s))$contexts[]=$s;
   continue;
  }
  if(preg_match('/^(?:\d+\.\s*)?(?:- )?\[([^]]+)\]\s*(.*)$/u',$s,$m)&&!in_array(strtoupper($m[1]),['WARNING','ERROR','INFO','CRITICAL','OK','FAILED'],true)){
   $finish();$prototype=null;$new($m[2]!==''?$m[2]:$m[1],$m[1],$section);$parent=$m[2];continue;
  }
  if(preg_match('/^(S\d+E\d+) — (.+)$/u',$s,$m)&&$parent!==''){
   $app=$current['app']??($prototype['app']??'Sonarr');$finish();$new($parent,$app,$m[2]);$current['scopes'][]=$m[1];continue;
  }
  if(in_array($s,['Affected items (individual evidence):','Affected items:'],true)&&$current!==null){$prototype=$current;$current=null;continue;}
  if($prototype!==null&&str_starts_with($s,'- ')){
   $finish();$current=$prototype;$label=preg_replace('/;\s*reference=.*$/i','',substr($s,2));$current['title']=$label;$current['refs']=[];$current['entity']='';
   // A scoped child inherits its explicit parent; an episode code is not a title.
   if(in_array($current['app'],['Sonarr','Radarr'],true)&&preg_match('/^S[0-9]+E[0-9]+$/',$label)){
    $current['title']=preg_replace('/ \| (?:Needs attention|Waiting|Completed).*$/i','',$prototype['title']);$current['scopes'][]=$label;
    if(preg_match('/ \| (Needs attention|Waiting|Completed)/i',$prototype['title'],$state))$current['status']=$state[1];
   }
   continue;
  }
  if(preg_match('/^(?:RECOVERY LOCATIONS|Technical references)/i',$section))continue;
  if($owner==='system_update_coordinator'&&str_starts_with($s,'- ')){
   $finish();$new(substr($s,2),'Updates',$section);continue;
  }
  if($owner==='backup_health_audit'&&str_starts_with($s,'- ')){
   $finish();$p=explode(': ',substr($s,2),2);$new($p[0],'Backup audit',$section);
   if(strcasecmp($section,'Backup evidence')===0){$current['problem'][]='Backup protection evidence reviewed.';$current['result'][]=$p[1]??'Evidence recorded without a result.';}
   else $current['problem'][]=$p[1]??$p[0];
   continue;
  }
  if(preg_match('/^(Period|Host|Run|Coverage|Collection coverage|Verification scope|Sample coverage|Files inspected this run|Integrity sampling|Integrity coverage|Last checked|Last attempted file|Reported|Finished|Duration|Logical destination change|Completed transfers|Media root|MetaFusion actionable findings|MetaFusion native findings|Media health current issues|Media-container updates|Cleanup sampled seven-day):/i',$s)){
   $contexts[]=ur_short($s,360);if($current===null)continue;
  }
  if(preg_match('/^Needs attention:\s*([0-9]+)$/i',$s)){$contexts[]=$s;continue;}
  if($current===null&&preg_match('/^Needs attention:\s*(.+)$/i',$s,$m)){$new('Operational finding',str_replace('_',' ',$owner),'ATTENTION');$current['problem'][]=$m[1];continue;}
  if($current===null){
   if(preg_match('/partial|unverified|coverage|not.*(?:certif|prove)|no current findings|^.*(?:—|audit:) (?:OK|WARNING|FAILED)/i',$s))$contexts[]=ur_short($s,360);
   continue;
  }
  if(preg_match('/^Classification: ([^;]+); severity: (.+)$/',$s,$m)){$current['classification']=$m[1];$current['status'].=' '.$m[2];continue;}
  if(preg_match('/^(?:Library): (.*?)(?:; item: (.*))?$/u',$s,$m)){$current['library']=$m[1];if(!empty($m[2]))$current['title']=$m[2];continue;}
  if(preg_match('/^(Item): (.+)$/u',$s,$m)){$current['title']=$m[2];continue;}
  if(preg_match('/^Entity reference: (.+)$/',$s,$m)){$current['entity']=$m[1];continue;}
  if(preg_match('/^(?:Reference|Finding ID|Issue ID|Ack ID): (.+)$/',$s,$m)){$current['refs'][]=$m[1];continue;}
  if(preg_match('/^(?:Problem|Finding|Message|Reason|Condition|Arr detail|Database checks|Current findings):\s*(.*)$/u',$s,$m)){$current['problem'][]=preg_match('/^Import reasons: Status message:.*: MANUAL \[WARNING\]/',$m[1])?'Arr requires manual import review; a specific cause was not supplied in this notice.':$m[1];continue;}
  if(preg_match('/^(?:Action taken|Action|Maintenance|Actions):\s*(.*)$/u',$s,$m)){$current['action'][]=$m[1];continue;}
  if(preg_match('/^(?:Result|Current outcome|Final state|Plex status|Status):\s*(.*)$/u',$s,$m)){$current['result'][]=$m[1];$current['status'].=' '.$m[1];continue;}
  if(preg_match('/^(?:Next step|Next action|Recommended next step|Recommended action|Required action):\s*(.*)$/u',$s,$m)){$current['next'][]=$m[1];continue;}
  if(preg_match('/^(?:Quarantined|Purged|Removed|Unmonitored|Applied|Updated|Repaired|Sidecars quarantined:|Arr entries removed:|Download quarantine:|Permanent purge:|Expired backup files:)/i',$s)){$current['action'][]=$s;continue;}
  if(preg_match('/^Update verified at /i',$s))$current['action'][]='Native update and follow-up verification completed.';
  if(preg_match('/^(?:Update verified|Application version:|Image rebuild;|Image updated;|Image build:|Warning cleared|Import verified)/i',$s)){$current['result'][]=$s;continue;}
  // Diagnostic paths, IDs, timestamps, JSON and stack/codec dumps stay local.
  if(!preg_match('/^(?:Identity:|Observed:|First observed:|Last native check:|Scope:|Source:|Evidence:|DBRepair:|Deployment:|.*log:|Reference:|Started epoch:|[\[{]|\/|#|at |Traceback)/i',$s))$current['facts'][]=$s;
 }
 $finish();return [$records,array_values(array_unique($contexts))];
}
function ur_outcome_report($owner,$text,$location='', $limit=UR_REPORT_LIMIT){
 if(str_starts_with($text,"USER SCRIPT OUTCOME REPORT v1\n")&&strlen($text)<=$limit)return $text;
 [$records,$contexts]=ur_report_records($text,$owner);$items=[];$routine=0;
 foreach($records as $index=>$r){
  $titleStatus='';
  if(preg_match('/^(?:\[(?:WARNING|ERROR|CRITICAL)\] )?(RESOLVED|RECOVERED|COMPLETED|REPAIRED|HEALTHY|VERIFIED INSTALLED)(?:[ |—:]|$)/i',$r['category'],$m)&&
      (preg_match('/^[A-Z _]+$/',$r['category'])||str_contains($r['category'],' | ')))$titleStatus=$m[1];
  $status=trim($r['status'].' '.$titleStatus);
  $closed=preg_match('/\b(?:RESOLVED|RECOVERED|COMPLETED|REPAIRED|HEALTHY|VERIFIED INSTALLED|UPDATED SUCCESSFULLY)\b/i',$status)&&!preg_match('/\b(?:PENDING|PARTIAL|UNVERIFIED|FAILED|ATTENTION|BLOCKED|REVIEW REQUIRED)\b/i',$r['status']);
  // Passive native provider waits are counts, not claimed failures or fixes.
  if(strcasecmp($r['app'],'MetaFusion')===0&&preg_match('/source_missing|awaiting_provider_episode/i',$r['category'])&&!preg_match('/critical|fatal|failed/i',$r['status'])){$routine++;continue;}
  $key=$r['app']."\0".$r['library']."\0".($r['entity']!==''?$r['entity']:$r['title']);
  $priority=$closed?2:(preg_match('/CRITICAL|FATAL|FAILED|ERROR/i',$r['status'])||preg_match('/^\[(?:ERROR|CRITICAL)\]/',$r['category'])?0:1);
  $problem=$r['problem']?:array_slice($r['facts'],0,1);
  if(!$problem)$problem=[$r['classification']!==''?'Recorded classification: '.$r['classification'].'; a specific cause was not supplied.':'No separate problem was described for this recorded outcome.'];
  $result=$r['result']?:[$closed?'Completed per producer; the stated verification scope still applies.':($r['status']!==''?'Recorded state: '.$r['status']:'Outcome not established.')];
  $action=$r['action']?:[$owner==='backup_health_audit'?'Audited backup evidence; no backup or restore was started.':'No corrective action recorded.'];
  $next=$r['next']?:[$closed?'No further action stated.':'Review local detail if this remains unresolved.'];
  if(!isset($items[$key]))$items[$key]=['title'=>$r['title'],'app'=>$r['app'],'library'=>$r['library'],'priority'=>$priority,'order'=>$index,'problem'=>[],'action'=>[],'result'=>[],'next'=>[],'count'=>0,'scopes'=>[],'hasClosed'=>false];
  $items[$key]['scopes']=array_values(array_unique(array_merge($items[$key]['scopes'],$r['scopes'])));
  $oldPriority=$items[$key]['priority'];$items[$key]['hasClosed']=$items[$key]['hasClosed']||$closed;
  $items[$key]['priority']=min($items[$key]['priority'],$priority);$items[$key]['count']++;
  foreach(['problem'=>$problem,'action'=>$action,'result'=>$result,'next'=>$next] as $field=>$values)$items[$key][$field]=array_values(array_unique($priority<$oldPriority?array_merge($values,$items[$key][$field]):array_merge($items[$key][$field],$values)));
 }
 if(!$items&&$routine===0)$items['summary']=['title'=>str_replace('_',' ',$owner),'app'=>'Report','library'=>'','priority'=>1,'order'=>0,'problem'=>['No separate item-level finding was supplied.'],'action'=>['Reporting only; no corrective action is asserted.'],'result'=>[$contexts?implode(' ',array_slice($contexts,0,3)):'Outcome unverified; consult local evidence.'],'next'=>['Use the local detail for the recorded scope and any required follow-up.'],'count'=>1];
 $items=array_values($items);usort($items,fn($a,$b)=>($a['priority']<=>$b['priority'])?:($a['order']<=>$b['order']));
 usort($contexts,fn($a,$b)=>(int)!preg_match('/partial|unverified|unknown|missing/i',$a)<=>(int)!preg_match('/partial|unverified|unknown|missing/i',$b));
 $header="USER SCRIPT OUTCOME REPORT v1\n".ucwords(str_replace('_',' ',$owner))."\n";
 $header.="One entry per reported item; actions and outcomes are taken from producer evidence.\n";
 $header.="Detailed messages, paths and histories are retained locally.\n";
 foreach(array_slice($contexts,0,12) as $context)$header.=$context."\n";
 $header.="\n";$body='';$shown=0;$omitted=[0,0,0];$total=count($items);$reserve=2400;
 $field=function($values){$take=array_slice($values,0,3);$s=implode(' ',array_map(fn($v)=>ur_short($v,440),$take));if(count($values)>3)$s.=' Additional distinct details: '.(count($values)-3).'; see local detail.';return $s;};
 foreach($items as $item){
  if($item['priority']<2&&!empty($item['hasClosed'])){
   array_unshift($item['result'],'Mixed outcomes: some related findings remain unresolved.');
   $item['next']=array_values(array_filter($item['next'],fn($v)=>!preg_match('/^No (?:further|additional|intervention)/i',$v)));
   if(!$item['next'])$item['next']=['Follow the remaining unresolved workflow.'];
  }
  $entry=ur_short('['.$item['app'].'] '.$item['title'].($item['library']!==''?' | '.$item['library']:''),360)."\n";
  if(!empty($item['scopes']))$entry.='Episodes: '.implode(', ',array_slice($item['scopes'],0,8)).(count($item['scopes'])>8?' (+'.(count($item['scopes'])-8).' more; full list local)':'')."\n";
  foreach(['problem'=>'Problem','action'=>'Action','result'=>'Result','next'=>'Next step'] as $key=>$label)$entry.=$label.': '.$field($item[$key])."\n";
  $entry.="\n";
  if(strlen($header.$body.$entry)+$reserve>$limit){$omitted[$item['priority']]++;continue;}
  $body.=$entry;$shown++;
 }
 $footer="Shown: $shown of $total outcome entries. Omitted: ".($total-$shown)." (critical/error={$omitted[0]}; other unresolved={$omitted[1]}; completed={$omitted[2]}).\n";
 if($routine)$footer.="Passive provider-wait records summarized: $routine; no failure or recovery inferred.\n";
 $footer.="Full local detail: ".($location!==''?ur_short($location,650):'producer state, receipts and logs; this preview did not publish a detail file')."\n";
 $footer.="Report reference: ".substr(hash('sha256',$text),0,20)."\n";
 $footer.="TXT limit: 900 KiB. Whole entries are prioritized; no omitted entry is considered resolved.\n";
 $out=$header.$body.$footer;if(strlen($out)>$limit)throw new RuntimeException('Outcome report budget could not be satisfied');return $out;
}

function ur_main($argv){
 $mode=$argv[1]??'';
 if($mode==='format'){
  $file=$argv[2]??'';$owner=$argv[3]??'user_script';$location=$argv[4]??'';$detail=$argv[5]??'';
  if(is_link($file)||!is_file($file)||filesize($file)>16777216)throw new RuntimeException('Report formatting input unavailable or oversized');
  $raw=file_get_contents($file);if(!is_string($raw)||!preg_match('//u',$raw))throw new RuntimeException('Report formatting input is not UTF-8');$text=ur_redact($raw);
  $already=str_starts_with($text,"USER SCRIPT OUTCOME REPORT v1\n")&&strlen($text)<=UR_REPORT_LIMIT;
  $out=ur_outcome_report($owner,$text,$location);
  if(!$already&&$detail!==''){
   if(dirname($detail)!==dirname(__FILE__))throw new RuntimeException('Unexpected detail staging path');
   ur_json($detail,['schema'=>1,'reportOwner'=>$owner,'sourceSha256'=>hash('sha256',$text),'sourceObservedAt'=>filemtime($file),'text'=>$text]);
  }
  echo $out;return 0;
 }
 if($mode==='send'){
  [$owner,$root,$report,$input,$context]=array_slice($argv,2);$args=explode("\0",file_get_contents($input));if(end($args)==="")array_pop($args);$notice=ur_parse($args);$cfg=ur_config($args[$notice['index']]);
  $queue=ur_directory($root);$lock=fopen($queue.'/.lock','c');if(!$lock||!flock($lock,LOCK_EX|LOCK_NB))return 75;
  $entry=ur_queue($owner,$root,$report,$args,$context,$cfg);
  if($entry['nativeOnly'])return ur_exec($entry['args']);
  if($entry['alreadyAccepted']??false)return 0;
  if(isset($argv[7])&&dirname($argv[7])===dirname($input)){file_put_contents($argv[7],basename($entry['path']));chmod($argv[7],0600);}
  try{ur_attempt($entry['path'],$cfg);}catch(Throwable $e){fwrite(STDERR,'Attachment email remains queued; transport/state error requires retry or review.\n');}
  // Durable queue acceptance transfers retry ownership away from the producer.
  return 0;
 }
 if($mode==='retry'){
  $total=0;$native='/usr/local/emhttp/webGui/scripts/notify';$cfg=ur_config($native);
  foreach(UR_REPORT_SCRIPTS as $owner){if(!is_file("/boot/config/plugins/user.scripts/scripts/$owner/script"))continue;$queue="/mnt/vault/cloud/logs/script/$owner/state/notification-delivery";if(!is_dir($queue)||is_link($queue))continue;$lock=fopen($queue.'/.lock','c');if(!$lock||!flock($lock,LOCK_EX|LOCK_NB))continue;
   foreach(glob($queue.'/pending/*/record.json') as $file){if($total>=3)break 2;if(is_link($file)||is_link(dirname($file)))continue;$r=ur_read($file);if(in_array($r['emailPhase']??'',['uncertain','oversized'],true)||($r['lastAttemptAt']??0)>time()-300)continue;ur_attempt(dirname($file),$cfg);$total++;}flock($lock,LOCK_UN);fclose($lock);
  }return 0;
 }
 throw new RuntimeException('Unknown attachment delivery operation');
}
if(!defined('UR_REPORT_LIBRARY_ONLY')){try{exit(ur_main($argv));}catch(Throwable $e){fwrite(STDERR,'Report attachment unavailable: '.$e->getMessage()."\n");exit(72);}}
USR_REPORT_PHP
}
# END REPORT ATTACHMENTS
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

# SECTION: Path discovery
# Resolve verifier and library mappings without guessing container paths.
integrity_discover_paths() {
    md_role bazarr BAZARR_CONTAINER && md_role sabnzbd SAB_CONTAINER || return 1
    local worker sab scope excluded sab_data sab_config
    worker=$(pd_query map "$BAZARR_CONTAINER" "$MEDIA_CONTAINER_ROOT") || { pd_error "$worker";return 1; }
    MEDIA_HOST_ROOT=$(jq -er .hostPath <<<"$worker") || return 1
    sab=$(pd_query sab "${SAB_CONTAINER:-sabnzbd}") || { pd_error "$sab";return 1; }
    FORMULA1_AUDIT_REQUEST_DIR=""
    if sab_data=$(pd_query map "$SAB_CONTAINER" /data) && \
       [[ $(jq -r .hostPath <<<"$sab_data") == "$MEDIA_HOST_ROOT" ]] && \
       sab_config=$(pd_query map "$SAB_CONTAINER" /config); then
        FORMULA1_AUDIT_REQUEST_DIR="$(jq -r .hostPath <<<"$sab_config")/scripts/state/formula1-sabnzbd/audit"
    fi
    mapfile -t RECOVERY_DOWNLOAD_ROOTS < <(jq -r '.paths.download_dir.host,.paths.complete_dir.host' <<<"$sab")
    excluded=$(printf '%s\n' "${LIBRARY_EXCLUSIONS[@]}" | jq -Rsc 'split("\n")|map(select(length>0))') || return 1
    scope=$(md_query libraries "$MEDIA_HOST_ROOT" "$excluded") || { pd_error "$scope";return 1; }
    INTEGRITY_LIBRARY_OWNERS=$(jq -c .owners <<<"$scope") || return 1
    mapfile -t LIBRARY_SUBDIRS < <(jq -er '.libraries[]' <<<"$scope")
    ((${#LIBRARY_SUBDIRS[@]}>0)) || return 1
    pd_record "$STATE_DIR/state/path-discovery.json" libraryScope "$scope" || return 1
    pd_record "$STATE_DIR/state/path-discovery.json" worker "$worker" && pd_record "$STATE_DIR/state/path-discovery.json" sab "$sab"
}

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

arr_contract_cached() {
    local app="$1" base="${2%/}" key="$3" work="$4" output="$5" cache scope
    scope=$(printf '%s' "$app|$base|$key" | sha256sum | cut -d ' ' -f1) || return 1
    cache="$work/arr-contract-$scope.json"
    # Read-only routing may reuse a 15-second private-run observation. Every
    # mutation still takes immediate build/version proof in assert_current.
    if [[ -s "$cache" ]] && jq -e --argjson now "$(date +%s)" '.adapterRevision==2 and .ready==true and .checkedAt<=$now and .checkedAt>=$now-15' "$cache" >/dev/null;then cp "$cache" "$output";return;fi
    # Cache only the implemented adapter, bound to fresh native build/version proof.
    # Unknown identity is rediscovered; authentication failures are never cached.
    local identity='null' status="$work/arr-$app-cache-status.json"
    identity=$(arr_contract_identity "$app") || identity=null
    if [[ -s "$cache" ]] && ! { jq -e --argjson identity "$identity" 'select(.adapterRevision==2 and .ready==true and $identity!=null and .containerIdentity==$identity)' "$cache" >/dev/null &&
      arr_contract_get "$(jq -r .root "$cache")/system/status" "$key" "$status" &&
      jq -e --slurpfile cached "$cache" '.version==$cached[0].applicationVersion' "$status" >/dev/null; };then rm -f -- "$cache";fi
    if [[ ! -s "$cache" ]];then
        arr_contract_discover "$app" "$base" "$key" "$work" "$cache.next" || { rm -f -- "$cache.next";return 1; }
        mv "$cache.next" "$cache" || return 1
    fi
    local refreshed="$cache.refreshed"
    jq --argjson now "$(date +%s)" '.checkedAt=$now' "$cache" >"$refreshed" && mv "$refreshed" "$cache" || return 1
    cp "$cache" "$output"
}

arr_contract_record() {
    local record="$1" destination="$2" app old='' signature next
    [[ -f "$record" && -d "${destination%/*}" && ! -L "$destination" ]] || return 1
    app=$(jq -er .application "$record") || return 1
    signature=$(jq -c 'del(.checkedAt)' "$record") || return 1
    if [[ -f "$destination" ]];then
        jq -e 'type=="object"' "$destination" >/dev/null || return 1
        old=$(jq -c --arg app "$app" '.[$app] // {}|del(.checkedAt)' "$destination") || return 1
    fi
    if [[ -f "$destination" ]] && jq -e --arg app "$app" --slurpfile record "$record" '.[$app]==$record[0]' "$destination" >/dev/null;then return 0;fi
    next=$(mktemp "${destination%/*}/.arr-capability.XXXXXX") || return 1
    if [[ -f "$destination" ]];then cp "$destination" "$next";else printf '{}' >"$next";fi
    jq --arg app "$app" --slurpfile record "$record" '.[$app]=$record[0]' "$next" >"$next.new" &&
      mv "$next.new" "$next" && mv "$next" "$destination" || { rm -f -- "$next" "$next.new";return 1; }
    if [[ "$old" != "$signature" ]] && declare -F arr_contract_changed >/dev/null;then arr_contract_changed "$record";fi
}

arr_contract_assert_current() {
    local app="$1" root="$2" key="$3" work="$4" status="$4/arr-$1-before-write.json" record version
    # Fresh version proof before issuing a write. No attempt is made to retry
    # against another root after any request could have reached the application.
    record="$work/$app-contract.json"
    [[ -s "$record" ]] || return 1
    version=$(jq -er --arg root "$root" 'select(.root==$root and .ready==true)|.applicationVersion' "$record") || return 1
    local expected actual
    expected=$(jq -c '.containerIdentity // null' "$record") || return 1
    if [[ "$expected" != null ]];then actual=$(arr_contract_identity "$app") && [[ "$actual" == "$expected" ]] || return 1;fi
    arr_contract_get "$root/system/status" "$key" "$status" &&
      jq -e --arg version "$version" '.version==$version' "$status" >/dev/null
}

arr_contract_url() {
    local app="$1" root="${2%/}" endpoint="$3" path
    case "$app:$root" in Sonarr:*/api/v3|Sonarr:*/api/v5|Radarr:*/api/v3) ;;*) return 1;;esac
    endpoint="${endpoint#/api/v3}";endpoint="${endpoint#/api/v5}"
    [[ "$endpoint" == /* && "$endpoint" != //* && "$endpoint" != *'#'* ]] || return 1
    path="${endpoint%%\?*}"
    if [[ "$app:$root" == Sonarr:*/api/v5 ]];then
        # These flags changed names in v5. Keep repeated query parameters;
        # native episodeIds arrays and queue IDs are never remapped across APIs.
        endpoint="${endpoint//includeEpisodeFile=true/includeSubresources=EpisodeFile}"
        endpoint="${endpoint//includeSeries=true/includeSubresources=Series}"
        if [[ "$path" == /queue ]];then
            endpoint="${endpoint//includeEpisode=true/includeSubresources=Episodes}"
        else endpoint="${endpoint//includeEpisode=true/includeSubresources=Episode}";fi
    fi
    printf '%s%s\n' "$root" "$endpoint"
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

arr_contract_write_allowed() {
    local app="$1" root="$2" method="$3" endpoint="${4%%\?*}"
    arr_contract_url "$app" "$root" "$endpoint" >/dev/null || return 1
    endpoint="${endpoint#/api/v3}";endpoint="${endpoint#/api/v5}"
    case "$app:$method" in
      Sonarr:PUT|Sonarr:DELETE) [[ "$endpoint" != /series/* || "$endpoint" =~ ^/series/[1-9][0-9]*$ ]] || return 1;;
      Radarr:PUT|Radarr:DELETE) [[ "$endpoint" != /movie/* || "$endpoint" == /movie/editor || "$endpoint" =~ ^/movie/[1-9][0-9]*$ ]] || return 1;;
    esac
    case "$app:$method:$endpoint" in
      Sonarr:PUT:/series/[0-9]*|Sonarr:PUT:/episode/monitor|Radarr:PUT:/movie/[0-9]*|Radarr:PUT:/movie/editor|Sonarr:DELETE:/series/[0-9]*|Radarr:DELETE:/movie/[0-9]*|Sonarr:POST:/tag|Radarr:POST:/tag|Sonarr:POST:/command|Radarr:POST:/command|Sonarr:POST:/release|Radarr:POST:/release) return 0;;
      *) return 1;;
    esac
}

arr_contract_tags_allow() {
    local object="$1" catalog="$2" denied="$3"
    jq -e --slurpfile catalog "$catalog" --argjson denied "$denied" '
      def ids: type=="array" and all(.[];type=="number" and .>0 and floor==.);
      (.tags|ids) and ($catalog[0]|type)=="array" and
      ($catalog[0]|all(.[];(.id|type)=="number" and .id>0 and .id==(.id|floor) and (.label|type)=="string" and (.label|length)>0)) and
      ($catalog[0]|([.[].id]|unique|length)==length) and
      ($denied|type)=="array" and ($denied|all(.[];type=="string" and length>0)) and
      (.tags as $ids|all($ids[];. as $id|any($catalog[0][];.id==$id))) and
      (.tags as $ids|all($catalog[0][]|select(.id as $id|$ids|index($id)!=null); .label|ascii_downcase as $label|($denied|map(ascii_downcase)|index($label))==null))' "$object" >/dev/null
}

arr_contract_protected_labels() {
    printf '%s\n' "${AUTOMATION_PROTECTED_TAG_LABELS:-[\"retirement-pending\",\"plex-deleted\",\"plex-deleted-series\",\"plex-deleted-season\",\"keep-in-arr\",\"automation-hold\",\"automation-protected\",\"protected\",\"do-not-automate\",\"manual-only\"]}"
}
# END EMBEDDED ARR API CONTRACT

# shellcheck disable=SC2034
clearLog=true
arrayStarted=true
# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="media_integrity_audit"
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
    if [[ -n "${USR_REPORT_FILE:-}" ]] && declare -F usr_report_notify >/dev/null;then
        usr_report_notify "${args[@]}" || delivery_rc=$?
    else
        "${args[@]}" || delivery_rc=$?
    fi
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
       [[ "$media_message" != 'MEDIA CLEANUP REPORT'* && "$media_message" != 'MEDIA INTEGRITY REPORT'* && "$media_message" != 'Updates in this email:'* && "$media_message" != 'MEDIA STACK WEEKLY REVIEW'* ]];then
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

# A central cleanup event remains an exact independent journal/delivery record.
# This renderer does not merge identities or infer that deferred work succeeded.
# END MEDIA NOTIFICATION PRESENTATION
# BEGIN MEDIA ENTITY NOTIFICATION
# Integrity presentation only; exact path identity and all evidence records remain
# producer-owned. A warning clearing does not prove successful media decoding.
media_entity_jq() {
cat <<'MEDIAENTITY'
def media_entity_text:
  . as $records |
  "- ["+($records[0].app // "Media")+"] "+($records[0].label // "Unidentified item")+
  (if any(.[];.status=="review") then " — NEEDS ATTENTION" elif any(.[];.status=="pending") then " — pending" else " — completed" end)+
  ($records|group_by(.scope)|map(
    . as $scope |
    (if (.[0].scope // "")!="" then "\n  "+.[0].scope else "" end)+
    "\n  Finding: "+([.[].reason|select(.!="")]|unique|join("; "))+
    "\n  Action: "+([.[].action|select(.!=null and .!="")]|unique|join(" "))+
    (if any(.[];.status!="completed") then "\n  Next step: "+([.[]|select(.status!="completed")|.next|select(.!=null and .!="")]|unique|join(" ")) else "" end)+
    (if any(.[];.status=="review") then "\n  Reference: "+([.[]|select(.status=="review")|.reference|select(.!=null and .!="")]|unique|join(", ")) else "" end))|join("\n"));

MEDIAENTITY
}
# END MEDIA ENTITY NOTIFICATION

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
# END EMBEDDED USER SCRIPTS CATALOG
# BEGIN MEDIA PLEX INVENTORY
# Read-only complete Docker inventory. Private Docker environment is never saved.
# Explicit exclusions are policy; removal/rename of a Plex instance needs no edit.
media_plex_inventory() {
    local root="${TMP_DIR:-${RUNTIME_DIR:-/tmp}}" before after inspect tmp id
    local -a ids=()
    MEDIA_PLEX_NAMES=()
    tmp=$(mktemp -d "$root/.plex-inventory.XXXXXX") || return 1
    before=$(timeout 10 docker ps -aq --no-trunc) || { rm -rf "$tmp";return 1; }
    if [[ -n "$before" ]];then
        mapfile -t ids <<<"$before"
        ((${#ids[@]}<=256)) || { rm -rf "$tmp";return 1; }
        timeout 15 docker inspect "${ids[@]}" | jq -ce '[.[]|{Id,Name,Image:.Config.Image,labels:(.Config.Labels // {}),mounts:[.Mounts[]?|{Destination,Type}]}]' >"$tmp/inventory" || { rm -rf "$tmp";return 1; }
        printf '%s\n' "$before" >"$tmp/ids"
        jq -e --rawfile ids "$tmp/ids" --argjson expected "${#ids[@]}" 'length==$expected and ([.[].Id]|unique|length)==$expected and all(.[];(.Id as $id|$ids|split("\n")|index($id)!=null) and (.Id|type)=="string" and (.Name|type)=="string" and (.Image|type)=="string")' "$tmp/inventory" >/dev/null || { rm -rf "$tmp";return 1; }
    else printf '[]' >"$tmp/inventory";fi
    after=$(timeout 10 docker ps -aq --no-trunc) || { rm -rf "$tmp";return 1; }
    [[ $(printf '%s\n' "$before"|sort) == "$(printf '%s\n' "$after"|sort)" ]] || { rm -rf "$tmp";return 1; }
    jq -r '.[]|select((.Image|test("(^|/)(plex|plexmediaserver|pms-docker)(:|@|$)";"i")) or .labels["unraid.media.plex"]=="true")|select(any(.mounts[];.Destination=="/config" and .Type=="bind"))|.Name|ltrimstr("/")' "$tmp/inventory" >"$tmp/names" || { rm -rf "$tmp";return 1; }
    while IFS= read -r id;do
        [[ "$id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || { rm -rf "$tmp";return 1; }
        local skip=false excluded
        for excluded in "${PLEX_EXCLUDED_CONTAINERS[@]}";do [[ "$id" != "$excluded" ]] || skip=true;done
        [[ "$skip" == true ]] || MEDIA_PLEX_NAMES+=("$id")
    done <"$tmp/names"
    rm -rf "$tmp"
}
# END MEDIA PLEX INVENTORY

# BEGIN MEDIA SCHEDULE POLICY
media_schedule_policy() {
    MEDIA_SCHEDULE_EMBEDDED=1 php /dev/stdin "$@" <<'MEDIA_SCHEDULE_PHP'
<?php
// Read-only schedule evidence. No eval, cron installation or application writes.
function msField(string $s,int $lo,int $hi,int $v,bool $dow=false):bool {
 $matched=false;
 if(!preg_match('/^[0-9*,\/\-]+$/D',$s))throw new RuntimeException('Unsupported cron field');
 foreach(explode(',',$s) as $part){$pieces=explode('/',$part);if(count($pieces)>2)throw new RuntimeException('Invalid cron step');$step=isset($pieces[1])?(int)$pieces[1]:1;if($step<1)throw new RuntimeException('Invalid cron step');$base=$pieces[0];
  if($base==='*'){$a=$lo;$b=$hi;}elseif(preg_match('/^(\d+)-(\d+)$/D',$base,$m)){$a=(int)$m[1];$b=(int)$m[2];}elseif(ctype_digit($base)){$a=(int)$base;$b=isset($pieces[1])?$hi:$a;}else throw new RuntimeException('Invalid cron range');
  if($a<$lo||$b>$hi||$a>$b)throw new RuntimeException('Invalid cron bounds');
  foreach($dow&&$v===0?[0,7]:[$v] as $n)if($n>=$a&&$n<=$b&&($n-$a)%$step===0)$matched=true;
 }return $matched;
}
function msMatch(array $f,DateTimeImmutable $d):bool {
 $dom=msField($f[2],1,31,(int)$d->format('j'));$dow=msField($f[4],0,7,(int)$d->format('w'),true);
 $day=$f[2]!=='*'&&$f[4]!=='*'?($dom||$dow):($dom&&$dow);
 return $day&&msField($f[0],0,59,(int)$d->format('i'))&&msField($f[1],0,23,(int)$d->format('G'))&&msField($f[3],1,12,(int)$d->format('n'));
}
function msPolicy(string $mode,array $input,int $now,string $name='media_stack_report',string $zone='Asia/Singapore',int $weekday=7,int $hour=11,int $minute=55):array {
 $tz=new DateTimeZone($zone);$d=(new DateTimeImmutable('@'.$now))->setTimezone($tz);
 if($mode==='sab'){
  $grace=$input['graceMinutes']??60;if(!is_int($grace)||$grace<0||$grace>720)throw new RuntimeException('Invalid scheduler grace policy');
  $rows=$input['config']['misc']['schedlines']??$input['schedlines']??null;
  if(!is_array($rows)||count($rows)>512)throw new RuntimeException('SAB scheduler response unavailable');$resumes=[];$pauses=0;
  foreach($rows as $line){if(!is_string($line)||strlen($line)>1024)throw new RuntimeException('Invalid SAB scheduler row');$v=preg_split('/\s+/',trim($line),5);if(($v[0]??'')==='0')continue;
   if(!in_array(trim($v[4]??''),['resume_post','pause_post'],true)){if(preg_match('/^(resume_post|pause_post)(?:\s|$)/',trim($v[4]??'')))throw new RuntimeException('Unsupported SAB post-processing arguments');continue;}
   if(count($v)!==5||$v[0]!=='1'||!ctype_digit($v[1])||!ctype_digit($v[2])||(int)$v[1]>59||(int)$v[2]>23||!preg_match('/^(?:[1-7]+|\*)$/D',$v[3]))throw new RuntimeException('Invalid SAB post-processing schedule');
   if(trim($v[4])==='pause_post'){$pauses++;continue;}
   foreach(str_split($v[3]==='*'?'1234567':$v[3]) as $day)$resumes[((int)$day-1)*1440+(int)$v[2]*60+(int)$v[1]]=true;
  }
  if(!$resumes){if($pauses)throw new RuntimeException('SAB pauses without verified resume slots');return ['schema'=>1,'valid'=>true,'mode'=>'continuous','observedAt'=>$now,'maxGapMinutes'=>0,'waitMinutes'=>$grace,'lastResumeAt'=>0,'nextResumeAt'=>0,'signature'=>hash('sha256',json_encode($rows))];}
  $slots=array_keys($resumes);sort($slots);$gap=0;foreach($slots as $i=>$v)$gap=max($gap,($slots[($i+1)%count($slots)]+($i===count($slots)-1?10080:0))-$v);
  $week=$d->modify('monday this week')->setTime(0,0)->getTimestamp();$last=0;$next=PHP_INT_MAX;
  foreach([-1,0,1] as $w)foreach($slots as $slot){$at=$week+$w*604800+$slot*60;if($at<=$now)$last=max($last,$at);else $next=min($next,$at);}
  return ['schema'=>1,'valid'=>true,'mode'=>'batched','observedAt'=>$now,'maxGapMinutes'=>$gap,'waitMinutes'=>$gap+$grace,'lastResumeAt'=>$last,'nextResumeAt'=>$next,'signature'=>hash('sha256',json_encode($slots))];
 }
 $selected=[];foreach($input as $row){if(is_array($row)&&($row['frequency']??'')==='custom'&&($row['script']??'')==='/boot/config/plugins/user.scripts/scripts/'.$name.'/script')$selected[]=$row;}
 if(count($selected)!==1)throw new RuntimeException('Enabled native script schedule unavailable/ambiguous');$cron=trim($selected[0]['custom']??'');$f=preg_split('/\s+/',$cron);if(count($f)!==5)throw new RuntimeException('Unsupported native cron');
 // Validate each field even if the current day would short-circuit matching.
 foreach([[0,0,59],[1,0,23],[2,1,31],[3,1,12],[4,0,7]] as [$i,$lo,$hi])msField($f[$i],$lo,$hi,$lo,$i===4);
 $slots=[];for($at=(int)(floor($now/60)*60+60);$at<=$now+604800;$at+=60)if(msMatch($f,(new DateTimeImmutable('@'.$at))->setTimezone($tz)))$slots[]=$at;
 if(!$slots)throw new RuntimeException('No verified native run within seven days');
 $anchor=$d->setTime($hour,$minute);$delta=($weekday-(int)$anchor->format('N')+7)%7;$anchor=$anchor->modify('+'.$delta.' days');
 if($anchor->getTimestamp()<=$now)$anchor=$anchor->modify('+7 days');
 $due=null;for($at=$anchor->getTimestamp();$at<=$anchor->getTimestamp()+604800;$at+=60)if(msMatch($f,(new DateTimeImmutable('@'.$at))->setTimezone($tz))){$due=$at;break;}
 if($due===null)throw new RuntimeException('Weekly deadline has no eligible native invocation');
 $latest=0;
 for($weekBack=0;$weekBack<=2;$weekBack++){
  $past=$d->setTime($hour,$minute)->modify('-'.(((int)$d->format('N')-$weekday+7)%7+7*$weekBack).' days');
  if($past->getTimestamp()>$now)continue;
  for($at=$past->getTimestamp();$at<=min($now,$past->getTimestamp()+604800);$at+=60)if(msMatch($f,(new DateTimeImmutable('@'.$at))->setTimezone($tz))){$latest=max($latest,$at);break;}
 }
 return ['schema'=>1,'valid'=>true,'observedAt'=>$now,'cron'=>$cron,'runsPerWeek'=>count($slots),'nextInvocationAt'=>$slots[0],'nextDue'=>$due,'latestDue'=>$latest,'signature'=>hash('sha256',"$cron|$zone|$weekday|$hour|$minute")];
}
if(realpath($_SERVER['SCRIPT_FILENAME']??'')===realpath(__FILE__)||getenv('MEDIA_SCHEDULE_EMBEDDED')==='1'){
 try{$file=$argv[2];if(is_link($file)||!is_file($file)||filesize($file)>1048576)throw new RuntimeException('Schedule input unsafe/oversized');$v=json_decode(file_get_contents($file),true,512,JSON_THROW_ON_ERROR);echo json_encode(msPolicy($argv[1],$v,(int)$argv[3],$argv[4]??'media_stack_report',$argv[5]??'Asia/Singapore',(int)($argv[6]??7),(int)($argv[7]??11),(int)($argv[8]??55)),JSON_THROW_ON_ERROR),"\n";}
 catch(Throwable $e){echo json_encode(['schema'=>1,'valid'=>false,'reason'=>$e->getMessage()]),"\n";exit(1);}
}
MEDIA_SCHEDULE_PHP
}
# END MEDIA SCHEDULE POLICY

# BEGIN SCHEDULED EXECUTION SUPERVISOR
if [[ "${BASH_SOURCE[0]}" == "$0" && $# == 0 && "${USR_OPS_SUPERVISED:-}" != "$OPS_SCRIPT_ID" ]];then
    usr_ops_supervise "$0";exit $?
fi
# END SCHEDULED EXECUTION SUPERVISOR
# Shared new-action budget. Native outcomes remain in the producer's journal.
usr_ops_arr_reserve() (
    [[ "${USR_OPS_SHARED_BUDGET_ACTIVE:-false}" == true ]] || return 0
    local action="$1" app="$2" target="$3" root="${MEDIA_ACTION_BUDGET_ROOT:-/mnt/vault/cloud/logs/script/media_health_monitor/state}" now run fd export_fd temp file
    [[ "$app" == Sonarr || "$app" == Radarr ]] || return 1
    [[ "$target" =~ ^[1-9][0-9]*$ && -d "$root" && ! -L "$root" ]] || return 1
    [[ "$root" != /mnt/vault/* ]] || mountpoint -q /mnt/vault || return 75
    file="$root/action-budget.json";[[ ! -L "$file" ]] || return 1
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 1
    flock -s -n "$export_fd" || return 75
    exec {fd}>"${MEDIA_ACTION_BUDGET_LOCK:-/run/media-automation-budget.lock}" || return 1
    flock -x -w 5 "$fd" || return 75
    now=$(date +%s);run="${MEDIA_AUTOMATION_RUN_ID:-$OPS_SCRIPT_ID:${START_TIME:-${START_EPOCH:-$$}}:$$}"
    temp=$(mktemp "$root/.action-budget.XXXXXX") || return 1
    trap 'rm -f -- "$temp"' EXIT
    if [[ -f "$file" ]];then
      jq -e '.schema==1 and (.actions|type)=="object" and all(.actions[];(.at|type)=="number" and (.run|type)=="string")' "$file" >/dev/null || return 1
      cp "$file" "$temp" || return 1
    else
      # Seed from existing issued/uncertain journals instead of resetting limits
      # when the shared contract is first installed. Known local non-dispatch is excluded.
      printf '{"schema":1,"actions":{}}\n' >"$temp"
      local source prefix seed
      for source in "$root/automation-actions.json" "$root/policy-actions.json" "$root/pack-actions.json" "${MEDIA_INTEGRITY_RECOVERY_FILE:-/mnt/vault/cloud/logs/script/media_integrity_audit/state/recovery.json}";do
        [[ -f "$source" && ! -L "$source" ]] || continue
        prefix="${source##*/}";seed="$temp.seed"
        if [[ "$prefix" == pack-actions.json ]];then
          jq --slurpfile old "$source" --argjson since "$((now-86400))" '
            reduce ($old[0].jobs[]?|select((.queueIntentAt // 0)>=$since)) as $j (.;.actions[("pack-queue:"+$j.downloadId)]={at:$j.queueIntentAt,run:"pre-contract",owner:"pack-actions.json",app:"Sonarr",target:([$j.disposalPlan.targets[].id]|min)})' "$temp" >"$seed" && mv "$seed" "$temp" || return 1
          continue
        fi
        jq --slurpfile old "$source" --arg prefix "$prefix" --argjson since "$((now-86400))" '
          reduce (($old[0].actions // {})|to_entries[]|select((.value.startedAt // .value.grabSentAt // 0)>=$since and .value.outcome!="not_dispatched" and
           (if $prefix=="recovery.json" then (.value.grabSentAt // 0)>0 else true end))) as $r
           (.;.actions[($prefix+":"+$r.key)]={at:($r.value.grabSentAt // $r.value.startedAt),run:"pre-contract",owner:$prefix,app:$r.value.app,target:($r.value.targetId // $r.value.parentId)})' "$temp" >"$seed" && mv "$seed" "$temp" || return 1
      done
    fi
    if jq -e --arg key "$action" '.actions[$key]!=null' "$temp" >/dev/null;then return 75;fi
    # Integrity repairs have a separate bounded lane; ordinary automation keeps
    # its existing limits. Both lanes retain the same durable journal/lock.
    jq -e --argjson since "$((now-86400))" --arg run "$run" --arg owner "$OPS_SCRIPT_ID" --arg action "$action" '
      def repair: .value.owner=="media_integrity_audit" or .value.owner=="recovery.json" or (.key|startswith("integrity:"));
      [.actions|to_entries[]|select(.value.at>=$since)] as $today |
      ($owner=="media_integrity_audit" and ($action|startswith("integrity:"))) as $repair |
      [$today[]|select(repair==$repair)] as $lane |
      ($today|length)<16 and ($lane|length)<(if $repair then 12 else 4 end) and
      ([$lane[]|select(.value.run==$run)]|length)<(if $repair then 4 else 2 end)' "$temp" >/dev/null || return 75
    jq --arg key "$action" --arg app "$app" --argjson target "$target" --arg run "$run" --arg owner "$OPS_SCRIPT_ID" --argjson now "$now" \
      '.actions |= with_entries(select(.value.at>=$now-30*86400)) | .actions[$key]={at:$now,run:$run,owner:$owner,app:$app,target:$target,outcome:"reserved; native journal owns dispatch/outcome"}' "$temp" >"$temp.next" && mv "$temp.next" "$temp" || return 1
    sync -f "$temp" && mv "$temp" "$file" && sync -f "$root"
)

usr_ops_arr_release_undispatched() (
    [[ "${USR_OPS_SHARED_BUDGET_ACTIVE:-false}" == true ]] || return 0
    local key="$1" root="${MEDIA_ACTION_BUDGET_ROOT:-/mnt/vault/cloud/logs/script/media_health_monitor/state}" fd export_fd temp run
    run="${MEDIA_AUTOMATION_RUN_ID:-$OPS_SCRIPT_ID:${START_TIME:-${START_EPOCH:-$$}}:$$}"
    [[ -f "$root/action-budget.json" && ! -L "$root/action-budget.json" ]] || return 1
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}";flock -s -n "$export_fd" || return 75
    exec {fd}>"${MEDIA_ACTION_BUDGET_LOCK:-/run/media-automation-budget.lock}";flock -x -w 5 "$fd" || return 75
    temp=$(mktemp "$root/.budget-release.XXXXXX") || return 1
    trap 'rm -f -- "$temp"' EXIT
    jq --arg key "$key" --arg run "$run" 'if .actions[$key].run==$run then del(.actions[$key]) else . end' "$root/action-budget.json" >"$temp" && sync -f "$temp" && mv "$temp" "$root/action-budget.json" && sync -f "$root"
)
set -uo pipefail
umask 077
# Evidence policy: successful FFprobe diagnostics are not corruption proof.
# Only matching isolated primary-video failures under normal CPU and GPU decoding
# can authorize recovery. Signals, output errors and auxiliary/recoverable
# defects never authorize replacement. Matching unchanged-file/range/toolchain
# evidence can confirm an incident. Two separate
# audit runs are required before Arr recovery eligibility. Nonfatal H.264 SEI
# user-data/reference-startup diagnostics remain advisories; unknown diagnostics
# stay unverified. Completed ranges prove decoder acceptance, not perfect visual
# playback. Unverified diagnostics never authorize replacement.
# Worker transport failures preserve the last checkpoint and never accuse media.
BAZARR_CONTAINER=""
MEDIA_HOST_ROOT=""
MEDIA_CONTAINER_ROOT="${MEDIA_CONTAINER_ROOT:-/data}"
LIBRARY_SUBDIRS=()
# Explicit exclusions remain policy, never inferred or silently broadened.
LIBRARY_EXCLUSIONS=(secure bin arr_bin net quarantine repair_hold script_sidecars プライベート ポルノコレクション)
STATE_DIR="${STATE_DIR:-/mnt/vault/cloud/logs/script/media_integrity_audit}"
STATUS_DIR="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}"
VAULT_MOUNT="/mnt/vault"
STATE_FILE="$STATE_DIR/state/state.json.gz"
PREVIOUS_STATE_FILE="$STATE_DIR/state/state.previous.json.gz"
LOG_FILE="$STATE_DIR/logs/current.log"
LOCK_FILE="${LOCK_FILE:-/run/media_integrity_audit.lock}"
NOTIFY_BIN="${NOTIFY_BIN:-/usr/local/emhttp/webGui/scripts/notify}"
MAX_RUNTIME_SECONDS=7200
# Retry safe transient blockers inside this same invocation, never another cron.
GUARD_RETRY_SECONDS=30
GUARD_WAIT_SECONDS=$MAX_RUNTIME_SECONDS
GUARD_ATTEMPTS=0
GUARD_WAITED_SECONDS=0
QUICK_PASS_MAX_SECONDS=60
# Broad coverage first. Sampling never grants full-decode/replacement proof.
GPU_SAMPLING_ENABLED=true
SAMPLE_MEDIA_SECONDS=30
SAMPLE_FILE_WALL_SECONDS=90
VIDEO_THREADS=4
DECODER_MEMORY_MIB=2048
SEGMENT_MEDIA_SECONDS=600
SEGMENT_WALL_SECONDS=600
FILE_SLICE_SECONDS=120
RECHECK_DAYS=180
SETTLE_SECONDS=600
MAX_STATE_BYTES=$((64*1024*1024))
LOG_MAX_BYTES=$((1024*1024))
NOTIFY_MAX_ITEMS=8
BACKUP_LOCK_FILES=(/tmp/backup_cache_appdata.lock /tmp/backup_media_remote.lock /run/backup_vault_remote.lock)
PLEX_CONTAINERS=()
PLEX_EXCLUDED_CONTAINERS=()
PLEX_INVENTORY_CHECKED_AT=0
ARR_BACKUP_GATE="/run/arr-appdata-coordination.lock"
STATE_EXPORT_LOCK="/run/user-script-state-export.lock"
DOCKER_MAINTENANCE_DIR="/run/docker-service-maintenance"
# Validated automatic recovery permits bounded Arr-native release selection/grab
# only after two separate runs confirm matching normal CPU/GPU primary-video failures
# on the same unchanged interval. Audio-only and incomplete checks never qualify. Original remains in place; no forced import.
AUTO_RECOVERY_ENABLED=true
SONARR_API_ROOT="${SONARR_API_ROOT:-http://192.168.50.4:8989/api/v5}"
SONARR_API_KEY="${SONARR_API_KEY:-PUT_YOUR_SONARR_API_KEY_HERE}"
RADARR_API_ROOT="${RADARR_API_ROOT:-http://192.168.50.4:7878/api/v3}"
RADARR_API_KEY="${RADARR_API_KEY:-PUT_YOUR_RADARR_API_KEY_HERE}"
INTEGRITY_LIBRARY_OWNERS='[]'
RECOVERY_FILE="$STATE_DIR/state/recovery.json"
RECOVERY_PREVIOUS_FILE="$STATE_DIR/state/recovery.previous.json"
RECOVERY_DOWNLOAD_ROOTS=()
RECOVERY_MAX_ATTEMPTS=2
RECOVERY_RETRY_SECONDS=14400
RECOVERY_MAX_NEW_PER_RUN=4
RECOVERY_MAX_NEW_PER_WEEK=36
RECOVERY_WAIT_DAYS=7
RECOVERY_ALLOW_GRAB="${RECOVERY_ALLOW_GRAB:-false}"
RECOVERY_NEW_GRABS=0
RECOVERY_MAX_SECONDS=120
RECOVERY_MAX_NEW_PER_DAY=12
RECOVERY_MAX_ACTIVE=3
PRIORITY_RUNTIME_SECONDS=1800
CONFIRMATION_DELAY_SECONDS=1800
RECOVERY_DEADLINE=0

recovery_window_open() {
    local now=$(date +%s) file="${MEDIA_SCHEDULE_RECEIPT:-/mnt/vault/cloud/logs/script/media_health_monitor/receipts/schedule-policy.json}"
    [[ -f "$file" && ! -L "$file" ]] || return 1
    jq -e --argjson now "$now" '.valid==true and .observedAt<=$now and .observedAt>=$now-1200 and
      (.mode=="continuous" or (.lastResumeAt>0 and $now>=.lastResumeAt and $now<.lastResumeAt+(.actionWindowMinutes // 10)*60))' "$file" >/dev/null
}

recovery_new_window_open() {
    recovery_window_open || return 1
    local file="${MEDIA_SCHEDULE_RECEIPT:-/mnt/vault/cloud/logs/script/media_health_monitor/receipts/schedule-policy.json}"
    jq -e --argjson now "$(date +%s)" '.mode=="continuous" or $now<.lastResumeAt+([((.actionWindowMinutes // 10)-3),0]|max)*60' "$file" >/dev/null
}

TMP_DIR="" WORKER_PID="" WORKER_TOKEN="" WORKER_FINISHED=false
RUN_REPORT_WRITTEN=false FAILURE_REASON=""
MODE=scan GUARD_REASON="" RECOVERY_NOTE="" TRANSPORT_RC=0

log() {
    local level="$1"; shift
    if [[ "${USR_RUN_LOG_STARTED:-false}" != true ]];then usr_ops_log_line "$level" MAIN "$*";return;fi
    usr_ops_log_line "$level" MAIN "$*" | tee -a "$LOG_FILE"
    usr_run_log_bound "$LOG_FILE" "$LOG_MAX_BYTES"
}

probe_lock() {
    local fd path="$1"
    [[ ! -e "$path" ]] || { exec {fd}>"$path" || return 1; flock -s -n "$fd"; local rc=$?; exec {fd}>&-; return "$rc"; }
}

# Background thumbnail/analysis transcoders are not playback. Consult live Plex
# sessions only when a transcoder process exists; unknown evidence still holds.
plex_playback_transcode_guard() {
    local container="$1" inspect="$TMP_DIR/plex-inspect.json" prefs config address request="$TMP_DIR/plex-session-request" response="$TMP_DIR/plex-sessions.xml" count
    timeout 6 docker inspect "$container" >"$inspect" 2>/dev/null || return 2
    config=$(jq -er '.[0].Mounts|map(select(.Destination=="/config" and .Type=="bind"))|select(length==1)|.[0].Source' "$inspect") || return 2
    prefs="$config/Library/Application Support/Plex Media Server/Preferences.xml"
    [[ -f "$prefs" && ! -L "$prefs" ]] || return 2
    if jq -e '.[0].HostConfig.NetworkMode=="host"' "$inspect" >/dev/null;then address=127.0.0.1
    else address=$(jq -er '[.[0].NetworkSettings.Networks[].IPAddress|select(test("^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+$"))]|select(length==1)|.[0]' "$inspect") || return 2;fi
    # Keep the token out of argv, logs and persistent state. No preferences change.
    php -r '
      libxml_use_internal_errors(true);$p=simplexml_load_file($argv[1],"SimpleXMLElement",LIBXML_NONET);
      if($p===false)exit(1);$t=(string)$p["PlexOnlineToken"];
      if(!preg_match("/^[A-Za-z0-9_-]+$/D",$t))exit(1);
      $f=fopen($argv[2],"w");if(!$f)exit(1);chmod($argv[2],0600);
      fwrite($f,"header = \"X-Plex-Token: ".$t."\"\n");fclose($f);
    ' "$prefs" "$request" 2>/dev/null || { rm -f "$request";return 2; }
    if ! curl --noproxy '*' --silent --show-error --fail --connect-timeout 3 --max-time 6 --max-filesize 1048576 --config "$request" "http://$address:32400/status/sessions" >"$response" 2>/dev/null;then rm -f "$request";return 2;fi
    rm -f "$request"
    count=$(php -r '
      libxml_use_internal_errors(true);$x=simplexml_load_file($argv[1],"SimpleXMLElement",LIBXML_NONET);
      if($x===false || $x->getName()!=="MediaContainer" || !isset($x["size"]) || !ctype_digit((string)$x["size"]) || (int)$x["size"]!==count($x->children()))exit(1);
      $n=0;foreach($x->children() as $s){$has=false;$video=[];
        $t=$s->TranscodeSession;$state=strtolower((string)$s->Player["state"]);
        $idle=(string)$t["throttled"]==="1" && isset($t["speed"]) && is_numeric((string)$t["speed"]) && (float)$t["speed"]<=0;
        if($idle && in_array($state,["paused","playing"],true))continue;
        foreach(array_merge([$s],$s->xpath(".//Media|.//Part|.//Stream|.//TranscodeSession")) as $v){
          if($v->getName()==="TranscodeSession")$has=true;
          if(isset($v["videoDecision"]))$video[]=strtolower((string)$v["videoDecision"]);
          if($v->getName()==="Stream" && (string)$v["streamType"]==="1" && isset($v["decision"]))$video[]=strtolower((string)$v["decision"]);
        }
        if(in_array("transcode",$video,true)){
          // Explicit software video does not occupy the hardware video engine.
          if((string)$t["transcodeHwRequested"]==="0" && (string)$t["transcodeHwDecoding"]==="" && (string)$t["transcodeHwEncoding"]==="")continue;
          $n++;
        }elseif($has && count($video)===0)exit(2);
      }echo $n;
    ' "$response" 2>/dev/null) || return 2
    [[ "$count" =~ ^[0-9]+$ ]] || return 2
    ((count==0)) || return 1
}

worker_control() {
    local mode="$1" threads="${2:-1}" gpu="${GPU_WORK_ALLOWED:-false}" gpu_reason="${GPU_WORK_REASON:-}"
    [[ "$WORKER_TOKEN" =~ ^[a-f0-9-]{36}$ ]] || return 1
    if [[ "$gpu" == true && -f /run/host-health-receipt.json && ! -L /run/host-health-receipt.json ]];then
        if jq -e --arg boot "$(cat /proc/sys/kernel/random/boot_id)" --argjson now "$(date +%s)" '
          .schema==1 and .bootId==$boot and .observedAt<=$now+60 and .observedAt>=$now-900 and
          any(.observations[];(.id|startswith("gpu:")) and (.severity=="warning" or .severity=="critical"))' /run/host-health-receipt.json >/dev/null;then gpu=false;gpu_reason='Host GPU health warning; CPU scan continues';fi
    fi
    timeout 6 docker exec --user 99:100 "$BAZARR_CONTAINER" python3 -c '
import json,os,sys
p="/tmp/media-integrity-audit."+sys.argv[1]+".control.json"
t=p+".new"
if sys.argv[2]=="remove":
 for file in (p,t):
  try:os.unlink(file)
  except FileNotFoundError:pass
 sys.exit(0)
fd=os.open(t,os.O_WRONLY|os.O_CREAT|os.O_TRUNC|os.O_NOFOLLOW,0o600)
with os.fdopen(fd,"w") as f:json.dump({"mode":sys.argv[2],"threads":int(sys.argv[3]),"gpuAllowed":sys.argv[4]=="true","gpuReason":sys.argv[5]},f)
os.replace(t,p)
' "$WORKER_TOKEN" "$mode" "$threads" "$gpu" "$gpu_reason" >/dev/null 2>&1
}

# Read host counters only; never benchmark or scan library media here.
integrity_resource_pressure() {
    local mem cpu io total idle busy
    RESOURCE_PRESSURE=normal
    mem=$(awk '/^MemAvailable:/{a=$2}/^MemTotal:/{t=$2}END{if(t>0)print 100*a/t;else print -1}' /proc/meminfo)
    if awk -v m="$mem" 'BEGIN{exit !(m>=0 && m<5)}';then RESOURCE_PRESSURE=pause;return;fi
    read -r cpu total idle < <(awk '/^cpu /{t=0;for(i=2;i<=9;i++)t+=$i;printf "cpu %.0f %.0f\n",t,$5+$6;exit}' /proc/stat)
    if [[ "${INTEGRITY_CPU_TOTAL:-}" =~ ^[0-9]+$ ]] && (( total>INTEGRITY_CPU_TOTAL ));then
        busy=$((100*(total-INTEGRITY_CPU_TOTAL-idle+INTEGRITY_CPU_IDLE)/(total-INTEGRITY_CPU_TOTAL)))
        if ((busy>=97));then RESOURCE_PRESSURE=pause
        elif ((busy>=80));then RESOURCE_PRESSURE=reduced;fi
    fi
    INTEGRITY_CPU_TOTAL=$total;INTEGRITY_CPU_IDLE=$idle
    if [[ -r /proc/pressure/io ]];then
        io=$(awk '/^full /{for(i=2;i<=NF;i++)if($i~/^avg10=/){sub(/^avg10=/,"",$i);print $i;exit}}' /proc/pressure/io)
        if awk -v n="${io:-0}" 'BEGIN{exit !(n>=20)}';then RESOURCE_PRESSURE=pause
        elif [[ "$RESOURCE_PRESSURE" == normal ]] && awk -v n="${io:-0}" 'BEGIN{exit !(n>=5)}';then RESOURCE_PRESSURE=reduced;fi
    fi
    if [[ "$RESOURCE_PRESSURE" == normal ]] && awk -v m="$mem" 'BEGIN{exit !(m>=0 && m<10)}';then RESOURCE_PRESSURE=reduced;fi
}

workload_guard() {
    local info values active position lock lease now processes container
    GUARD_REASON="";WORKLOAD_THROTTLED=false;GPU_WORK_ALLOWED=true;GPU_WORK_REASON=""
    mountpoint -q /mnt/user && mountpoint -q "$VAULT_MOUNT" || { GUARD_REASON='Required user/vault mount unavailable'; return 1; }
    [[ -d "$MEDIA_HOST_ROOT" && ! -L "$MEDIA_HOST_ROOT" ]] || { GUARD_REASON='Media root unavailable or symlinked'; return 1; }
    for lock in "$ARR_BACKUP_GATE" "${BACKUP_LOCK_FILES[@]}"; do
        if ! probe_lock "$lock";then
            # Appdata can stop the decoder container; remote reads only compete
            # for resources and therefore reduce audit speed instead of vetoing it.
            case "$lock" in "$ARR_BACKUP_GATE"|/tmp/backup_cache_appdata.lock)
                GUARD_REASON="Backup/maintenance lock active: ${lock##*/}";return 1;;
              *) WORKLOAD_THROTTLED=true;;esac
        fi
    done
    if pgrep -f '(^|/)(mover|mover\.old)([[:space:]]|$)|mover\.php' >/dev/null; then GUARD_REASON='Unraid Mover is active'; return 1; fi
    values=$(timeout 5 /usr/local/sbin/mdcmd status 2>/dev/null) || { GUARD_REASON='Array/parity state unavailable'; return 1; }
    grep -q '^mdState=STARTED$' <<<"$values" || { GUARD_REASON='Array not started'; return 1; }
    active=$(awk -F= '$1=="mdResync" {print $2}' <<<"$values")
    position=$(awk -F= '$1=="mdResyncPos" {print $2}' <<<"$values")
    [[ "$active" =~ ^[0-9]+$ && "$position" =~ ^[0-9]+$ ]] || { GUARD_REASON='Parity fields unverified'; return 1; }
    if (( active>0 && position>0 )); then GUARD_REASON='Active parity/check/rebuild I/O'; return 1; fi
    now=$(date +%s)
    for lease in "$DOCKER_MAINTENANCE_DIR/$BAZARR_CONTAINER"*.json; do
        [[ -e "$lease" ]] || continue
        if ! jq -e --argjson now "$now" '(.expires|type)=="number" and .expires<=$now' "$lease" >/dev/null 2>&1; then
            GUARD_REASON='Bazarr maintenance lease active/unverified'; return 1
        fi
    done
    info=$(timeout 8 docker inspect "$BAZARR_CONTAINER" 2>/dev/null) || { GUARD_REASON='Bazarr inspection unavailable'; return 1; }
    if ! jq -e --arg source "$MEDIA_HOST_ROOT" --arg dest "$MEDIA_CONTAINER_ROOT" \
        'length==1 and .[0].State.Running==true and any(.[0].Mounts[]; .Type=="bind" and .Source==$source and .Destination==$dest)' <<<"$info" >/dev/null; then
        GUARD_REASON='Bazarr stopped or exact media bind mount unverified'; return 1
    fi
    if (( $(date +%s)-PLEX_INVENTORY_CHECKED_AT>=60 ));then
        if media_plex_inventory;then PLEX_CONTAINERS=("${MEDIA_PLEX_NAMES[@]}");PLEX_INVENTORY_CHECKED_AT=$(date +%s)
        else WORKLOAD_THROTTLED=true;GPU_WORK_ALLOWED=false;GPU_WORK_REASON='Plex inventory unavailable; CPU scan continues';fi
    fi
    for container in "${PLEX_CONTAINERS[@]}"; do
        if [[ $(timeout 6 docker inspect --format '{{.State.Running}}' "$container" 2>/dev/null) == false ]]; then continue;fi
        processes=$(timeout 6 docker top "$container" -eo pid,comm 2>/dev/null) || { WORKLOAD_THROTTLED=true;GPU_WORK_ALLOWED=false;GPU_WORK_REASON="Plex workload evidence unavailable; CPU scan continues";continue; }
        if grep -Eq '[[:space:]]Plex Transcoder([[:space:]]|$)' <<<"$processes";then
            local playback_rc=0
            plex_playback_transcode_guard "$container" || playback_rc=$?
            if ((playback_rc==1));then WORKLOAD_THROTTLED=true;GPU_WORK_ALLOWED=false;GPU_WORK_REASON="Active Plex hardware-video work; audit yields GPU and continues on CPU"
            elif ((playback_rc!=0));then WORKLOAD_THROTTLED=true;GPU_WORK_ALLOWED=false;GPU_WORK_REASON="Plex session evidence unavailable; CPU scan continues";fi
            if ((playback_rc==0)) && [[ "${PLEX_BACKGROUND_REPORTED:-}" != *"|$container|"* ]];then
                log INFO "Plex transcoder has no active hardware-video contention: $container; live sessions show no playback transcoding; audit retains low CPU/I/O priority"
                PLEX_BACKGROUND_REPORTED="${PLEX_BACKGROUND_REPORTED:-}|$container|"
            fi
        fi
    done
    integrity_resource_pressure
    if [[ "$RESOURCE_PRESSURE" == pause ]];then GUARD_REASON='Host CPU/memory/storage pressure';return 1;fi
    [[ "$RESOURCE_PRESSURE" != reduced ]] || WORKLOAD_THROTTLED=true
}

wait_for_scan_slot() {
    local deadline=$(( $(date +%s)+GUARD_WAIT_SECONDS )) remaining
    [[ "$MODE" == scan ]] || { workload_guard;return $?; }
    while ! workload_guard;do
        GUARD_ATTEMPTS=$((GUARD_ATTEMPTS+1))
        case "$GUARD_REASON" in
          'Backup/maintenance lock active:'*|'Unraid Mover is active'|'Active parity/check/rebuild I/O'|'Bazarr maintenance lease active/unverified'|'Host CPU/memory/storage pressure') ;;
          *) return 1;;
        esac
        remaining=$((invocation_started+MAX_RUNTIME_SECONDS-$(date +%s)))
        if (( $(date +%s)>=deadline || remaining<120 ));then return 1;fi
        if ((GUARD_ATTEMPTS==1 || GUARD_ATTEMPTS%10==0)) || [[ "${PREVIOUS_WAIT_REASON:-}" != "$GUARD_REASON" ]];then
            log INFO "Scan paused within invocation: $GUARD_REASON; retry=$GUARD_ATTEMPTS; remaining budget=${remaining}s"
            PREVIOUS_WAIT_REASON="$GUARD_REASON"
        fi
        sleep "$GUARD_RETRY_SECONDS"
        GUARD_WAITED_SECONDS=$((GUARD_WAITED_SECONDS+GUARD_RETRY_SECONDS))
        app_update_requested integrity && { GUARD_REASON='Coordinated application update requested during wait';return 1; }
    done
    return 0
}

cancel_worker() {
    [[ -n "$WORKER_TOKEN" && "$WORKER_FINISHED" != true ]] || return 0
    timeout 8 docker exec --user 99:100 "$BAZARR_CONTAINER" python3 -c '
import json,os,signal,sys
key=sys.argv[1];path="/tmp/media-integrity-audit."+key+".json"
try:
 fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
 with os.fdopen(fd) as f: d=json.load(f)
 pid=int(d["pid"])
 if d["token"]==key and key.encode() in open(f"/proc/{pid}/cmdline","rb").read().split(b"\0") and open(f"/proc/{pid}/stat").read().split()[21]==d["start"]:
  os.kill(pid,signal.SIGTERM)
except (FileNotFoundError,ProcessLookupError):pass
' "$WORKER_TOKEN" >/dev/null 2>&1 || true
}

cleanup() {
    integrity_baseline_release
    cancel_worker
    [[ -z "$WORKER_PID" ]] || { kill "$WORKER_PID" 2>/dev/null || true; wait "$WORKER_PID" 2>/dev/null || true; }
    [[ -z "$TMP_DIR" || "$TMP_DIR" != /tmp/media-integrity-audit.* ]] || rm -rf -- "$TMP_DIR"
}

# If startup/storage/reporting fails before the normal grouped report can be
# written, still emit a bounded operational alert. Never invent healthy state
# or create a shadow vault/log tree. Explicit cancellation stays quiet.
finish() {
    local rc=$? marker
    trap - EXIT
    cleanup
    if ((rc!=0 && rc!=130 && rc!=143)) && [[ "$RUN_REPORT_WRITTEN" != true ]]; then
        marker="/tmp/media-integrity-preflight-$(date +%F).notified"
        printf 'Media integrity audit failed before normal reporting: %s (exit %s)\n' "${FAILURE_REASON:-${GUARD_REASON:-Startup or report persistence failed}}" "$rc" >&2
        if [[ ! -e "$marker" && -x "$NOTIFY_BIN" ]] && command -v timeout >/dev/null; then
            if media_ops_notify timeout 30 "$NOTIFY_BIN" -i alert -s 'Media Integrity Audit' -d 'Audit could not complete normal reporting' \
              -m "Failure: ${FAILURE_REASON:-${GUARD_REASON:-Startup or persistent reporting failed}} (exit $rc).
No unverified scan/recovery was marked healthy. Existing recovery originals, intent records and deletion-sync holds remain protected. Correct the missing command/storage/configuration or reporting failure before the next run; review the User Scripts console for the failing operation."; then : >"$marker";fi
        fi
    fi
    exit "$rc"
}

load_state() {
    local file="$STATE_FILE"
    [[ ! -L "$file" && ! -L "$PREVIOUS_STATE_FILE" ]] || return 1
    if [[ ! -f "$file" ]]; then
        if [[ -f "$PREVIOUS_STATE_FILE" ]]; then file="$PREVIOUS_STATE_FILE";RECOVERY_NOTE='Current state missing; using previous validated checkpoint'
        else printf '{"schema":1,"files":{}}\n' >"$TMP_DIR/state.json";return 0; fi
    fi
    if ! unpack_state "$file"; then
        [[ "$file" != "$PREVIOUS_STATE_FILE" && -f "$PREVIOUS_STATE_FILE" ]] && unpack_state "$PREVIOUS_STATE_FILE" || return 1
        file="$PREVIOUS_STATE_FILE";RECOVERY_NOTE='Current state invalid; resumed previous validated checkpoint; recent work may repeat'
    fi
    # The publisher rotates the immediately preceding validated checkpoint.
    # Loading state does not rewrite that rollback copy.
    return 0
}

unpack_state() {
    local file="$1" bytes
    (( $(stat -c %s "$file")<=MAX_STATE_BYTES )) || return 1
    if ! timeout 15 gzip -dc -- "$file" 2>/dev/null | head -c "$((MAX_STATE_BYTES+1))" >"$TMP_DIR/state.json"; then return 1; fi
    ae_document_valid "$TMP_DIR/state.json" || return 1
    bytes=$(stat -c %s "$TMP_DIR/state.json")
    (( bytes<=MAX_STATE_BYTES )) && jq -e '
      .schema==1 and (.files|type)=="object" and (.files|length)<=200000 and
      (.hostRoot==null or ((.hostRoot|type)=="string" and (.hostRoot|startswith("/")))) and
      all(.files|to_entries[];
        (.key|type)=="string" and (.key|contains("/")) and (.key|test("//|/$|^$")|not) and (.key|test("(^/|(^|/)\\.\\.?(/|$))")|not) and
        (.value|type)=="object" and (.value.identity|type)=="array" and (.value.identity|length)==5 and
        all(.value.identity[];type=="string" or type=="number") and
        all(.value|to_entries[]|select(.key=="offset" or .key=="probeAt" or .key=="verifiedAt" or .key=="notBefore" or .key=="chunkSeconds" or .key=="duration");(.value|type)=="number" and .value>=0 and (.value|isfinite)) and
        (.value.duration==null or (.value.duration>0 and .value.duration<=604800 and (.value.offset // 0)<=.value.duration+0.05)) and
        all([.value.issue,.value.auditIssue][]; .==null or ((.id|type)=="string" and (.kind|type)=="string" and
          (.failedRange==null or ((.failedRange.start|type)=="number" and (.failedRange.end|type)=="number" and .failedRange.start>=0 and .failedRange.end>.failedRange.start and .failedRange.end<=604800 and (.failedRange.start|isfinite) and (.failedRange.end|isfinite))))) and
        (.value.issue==null or ((.value.issue|type)=="object" and (.value.issue.id|type)=="string" and (.value.issue.kind|type)=="string")))
      ' "$TMP_DIR/state.json" >/dev/null
}

save_checkpoint() {
    local event="$1"
    printf '%s\n' "$event" | jq -er .payload >"$TMP_DIR/checkpoint.base64" || return 1
    printf '%s\n' "$event" | jq .stats >"$TMP_DIR/checkpoint.stats.json" || return 1
    commit_checkpoint "$TMP_DIR/checkpoint.base64" "$TMP_DIR/checkpoint.stats.json"
}

commit_checkpoint() {
    local payload="$1" stats="$2" temp fd
    temp=$(mktemp "$STATE_DIR/.state.XXXXXX") || return 1
    if ! base64 -d "$payload" >"$temp" || ! gzip -t "$temp"; then rm -f "$temp";return 1;fi
    # Validate bounded decompressed JSON before touching either durable copy.
    local validation
    validation=$(mktemp -d /tmp/media-integrity-checkpoint.XXXXXX) || { rm -f "$temp";return 1; }
    if ! ( TMP_DIR="$validation";unpack_state "$temp" ) || ! jq -e 'type=="object"' "$stats" >/dev/null; then
        rm -rf "$validation";rm -f "$temp";return 1
    fi
    local old_valid=false
    if [[ -f "$STATE_FILE" ]] && ( TMP_DIR="$validation";unpack_state "$STATE_FILE" );then old_valid=true;fi
    rm -rf "$validation"
    if ! timeout 10 sync -f "$temp";then rm -f "$temp";return 1;fi
    exec {fd}>"$STATE_EXPORT_LOCK" || { rm -f "$temp";return 1; }
    if ! flock -s -w 5 "$fd"; then exec {fd}>&-;rm -f "$temp";return 75;fi
    if [[ -L "$STATE_FILE" || -L "$PREVIOUS_STATE_FILE" ]];then exec {fd}>&-;rm -f "$temp";return 1;fi
    # Rename the immutable previous current file rather than writing a second
    # copy of the whole queue. If publication is interrupted, load_state resumes
    # the previous validated file; export readers are excluded by their lock.
    if [[ "$old_valid" == true ]] && ! mv -f "$STATE_FILE" "$PREVIOUS_STATE_FILE";then exec {fd}>&-;rm -f "$temp";return 1;fi
    local rc=0
    if ! mv -f "$temp" "$STATE_FILE";then
        [[ ! -f "$PREVIOUS_STATE_FILE" ]] || mv -f "$PREVIOUS_STATE_FILE" "$STATE_FILE"
        rm -f "$temp";rc=1
    fi
    exec {fd}>&-
    ((rc==0)) || return "$rc"
    timeout 10 sync -f "$STATE_FILE" || return 1
    cp "$stats" "$TMP_DIR/stats.json"

}

integrity_notify() {
    local released=false rc=0
    if [[ -n "${INTEGRITY_REPORT_EXPORT_FD:-}" ]];then exec {INTEGRITY_REPORT_EXPORT_FD}>&-;released=true;fi
    media_ops_notify "$@" || rc=$?
    if [[ "$released" == true ]];then
      exec {INTEGRITY_REPORT_EXPORT_FD}>"$STATE_EXPORT_LOCK" || { INTEGRITY_REPORT_EXPORT_LOST=true;return 75; }
      flock -s -w 20 "$INTEGRITY_REPORT_EXPORT_FD" || { exec {INTEGRITY_REPORT_EXPORT_FD}>&-;INTEGRITY_REPORT_EXPORT_LOST=true;return 75; }
    fi
    return "$rc"
}

# Read actual saved decode timestamps across broad and targeted producers.
# Report generation, inventory and benchmarking never create decode freshness.
integrity_saved_decode_at() {
    local file now;now=$(date +%s)
    for file in "$STATUS_DIR/media_integrity_audit.json" "$STATUS_DIR/media_integrity_priority.json";do
      [[ -f "$file" && ! -L "$file" ]] || continue
      (( $(stat -c %s "$file")<=8388608 )) || continue
      jq -r --argjson now "$now" 'select(.schema==1 and .evidenceSchema==2)|
        [(.lastDecodeProgressAt // 0),
         (if (.mode=="scan" or .mode=="priority" or .mode=="recover") and .status!="FAILED" and (.stats.mediaSecondsDecoded // 0)>0
          then (.progress.lastActivity.decoded.epoch // 0) else 0 end)]|
        map(select(type=="number" and .>=0 and .<=$now))|max // 0' "$file" 2>/dev/null || continue
    done | awk 'BEGIN{latest=0} /^[0-9]+$/{if($1>latest)latest=$1} END{printf "%.0f\n",latest}'
}

write_report() {
    if [[ "$STATUS_DIR" == /mnt/vault/cloud/logs/script/user_scripts_status ]];then
      case "${BASH_SOURCE[0]}" in /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) ;; *) printf 'Production integrity reporting requires the installed User Script; use private fixture roots for validation.\n' >&2;return 1;;esac
    fi
    local rc=0
    exec {INTEGRITY_REPORT_EXPORT_FD}>"$STATE_EXPORT_LOCK" || return 1
    if ! flock -s -w 30 "$INTEGRITY_REPORT_EXPORT_FD";then exec {INTEGRITY_REPORT_EXPORT_FD}>&-;return 1;fi
    render_report "$@" || rc=$?
    [[ -z "${INTEGRITY_REPORT_EXPORT_FD:-}" ]] || exec {INTEGRITY_REPORT_EXPORT_FD}>&-
    return "$rc"
}

# Summarise saved identities/progress only. No find/stat/read of library media.
# Folder counts describe parents containing tracked media, not empty directories.
coverage_summary() {
    local libraries
    libraries=$(printf '%s\n' "${LIBRARY_SUBDIRS[@]}" | jq -Rsc 'split("\n")|map(select(length>0))') || return 1
    jq -n --slurpfile state "$TMP_DIR/state.json" --slurpfile stats "$TMP_DIR/stats.json" \
      --arg root "$MEDIA_HOST_ROOT" --argjson libraries "$libraries" --argjson now "$(date +%s)" --argjson days "$RECHECK_DAYS" '
      def tally:
        reduce .[] as $r ({total:0,verified:0,partial:0,metadataOnly:0,attemptedUnverified:0,untouched:0,deferred:0,blocked:0,periodicDue:0,workRemaining:0,sampledCurrent:0};
          .total+=1 | .[$r.bucket]+=1 | .sampledCurrent+=(if $r.sampleCurrent then 1 else 0 end) | .deferred+=(if $r.deferred then 1 else 0 end) |
          .blocked+=(if $r.blocked then 1 else 0 end) | .periodicDue+=(if $r.periodicDue then 1 else 0 end) |
          .workRemaining+=(if $r.bucket!="verified" or $r.periodicDue then 1 else 0 end)) |
        .awaitingVerification=(.total-.verified)|.sampleRemaining=(.total-.sampledCurrent);
      [$state[0].files|to_entries[]|.key as $path|.value as $f|
        (($f.verifiedAt // 0)>0 and $f.coverage=="all_planned_segments_decoded" and $f.verificationPolicy==2 and $f.issue==null and $f.auditIssue==null and ($f.replacementPending // false)==false) as $verified |
        {sampleCurrent:((($f.sample.verifiedAt // 0)>0 and $now-$f.sample.verifiedAt<$days*86400 or ($verified and $now-$f.verifiedAt<$days*86400)) and $f.issue==null and $f.auditIssue==null and ($f.replacementPending // false)==false),path:$path,library:($path|split("/")[0]),directory:($path|split("/")|.[0:-1]|join("/")),
         bucket:(if $verified then "verified" elif ($f.offset // 0)>0 then "partial" elif ($f.probeAt // 0)>0 then "metadataOnly" elif ($f.lastAttemptAt // 0)>0 or ($f.verifiedAt // 0)>0 or ($f.previousVerifiedAt // 0)>0 then "attemptedUnverified" else "untouched" end),
         deferred:(($f.notBefore // 0)>$now),blocked:($f.issue!=null or $f.auditIssue!=null),lastAttemptAt:($f.lastAttemptAt // 0),
         periodicDue:($f.cycleLane=="old" or (($f.verifiedAt // 0)>0 and $now-$f.verifiedAt>=$days*86400))}] as $rows |
      ($rows|tally) as $overall |
      [$libraries[] as $library | {name:$library,counts:([$rows[]|select(.library==$library)]|tally),
        inventory:($stats[0].inventoryByLibrary[$library] // {status:(if $stats[0].inventoryComplete==true then "complete" else "not_recorded" end),files:null})}] as $byLibrary |
      [$rows|group_by(.directory)[]|{path:.[0].directory,counts:(tally),lastAttemptAt:(map(.lastAttemptAt)|max)}|
        .status=(if .counts.verified==.counts.total and .counts.periodicDue==0 then "complete" elif .counts.untouched==.counts.total then "untouched" else "in_progress" end)] as $folders |
      {schema:1,capacity:($state[0].capacity // {status:"collecting",samples:0,unknownDurations:null,attention:false}),mediaRoot:($state[0].hostRoot // $root),overall:$overall,libraries:$byLibrary,lastActivity:($state[0].lastActivity // {}),
       run:{startedAt:($stats[0].startedAt // null),finishedAt:($stats[0].finishedAt // null),mode:($stats[0].mode // "not_recorded"),
        uniqueFilesAttempted:($stats[0].uniqueFilesAttempted // null),uniqueFilesOpened:($stats[0].uniqueFilesOpened // null),uniqueMetadataPassed:($stats[0].uniqueMetadataPassed // null),
        uniqueFilesDecoded:($stats[0].uniqueFilesDecoded // null),uniqueFilesPartiallyDecoded:($stats[0].uniqueFilesPartiallyDecoded // null),uniqueFilesCompleted:($stats[0].uniqueFilesCompleted // null),sampleFilesPassed:($stats[0].sampleFilesPassed // 0),sampleRangesPassed:($stats[0].sampleRangesPassed // 0)},
       directories:{sampleComplete:([$folders[]|select(.counts.sampleRemaining==0)]|length),samplePending:([$folders[]|select(.counts.sampleRemaining>0)]|length),total:($folders|length),complete:([$folders[]|select(.status=="complete")]|length),inProgress:([$folders[]|select(.status=="in_progress")]|length),
        untouched:([$folders[]|select(.status=="untouched")]|length),blocked:([$folders[]|select(.counts.blocked>0)]|length),deferred:([$folders[]|select(.counts.deferred>0)]|length),
        pending:([$folders[]|select(.counts.workRemaining>0)]|length),
        recent:([$folders[]|select(.lastAttemptAt>0)]|sort_by(-.lastAttemptAt,.path)|.[0:3]),
        samplePendingExamples:([$folders[]|select(.counts.sampleRemaining>0)]|sort_by(.lastAttemptAt,.path)|.[0:3]),
        pendingExamples:([$folders[]|select(.counts.workRemaining>0)]|sort_by(.lastAttemptAt,.path)|.[0:3]),
        blockedExamples:([$folders[]|select(.counts.blocked>0)]|sort_by(.path)|.[0:3])}} |
      def shown:if .==null then "not recorded" else tostring end;
      def counts_line:
        "total="+(.total|tostring)+"; sample checks current="+(.sampledCurrent|tostring)+"; awaiting samples="+(.sampleRemaining|tostring)+"; fully verified="+(.verified|tostring)+"; partial decode="+(.partial|tostring)+"; metadata only="+(.metadataOnly|tostring)+
        "; attempted/unverified="+(.attemptedUnverified|tostring)+"; untouched="+(.untouched|tostring)+"; work remaining="+(.workRemaining|tostring)+
        "; deferred="+(.deferred|tostring)+"; blocked="+(.blocked|tostring)+"; periodic due="+(.periodicDue|tostring);
      def activity_line($label;$record):
        $label+": "+(if $record==null then "not yet recorded" else ($record.path|.[0:350])+" | "+($record.kind|gsub("_";" "))+" | "+($record.epoch|strftime("%Y-%m-%d %H:%M UTC"))+
          (if $record.kind=="full_cycle_passed" or $record.kind=="complete" then " | full current cycle completed" else " | next saved offset="+(($record.nextOffset // 0)|tostring)+" s"+(if $record.duration!=null then " of "+($record.duration|tostring)+" s" else "" end) end) end);
      def folder_line($label):$label+": "+.path[0:240]+" | "+.status+" | verified="+(.counts.verified|tostring)+"/"+(.counts.total|tostring)+"; partial="+(.counts.partial|tostring)+"; untouched="+(.counts.untouched|tostring)+"; blocked="+(.counts.blocked|tostring)+"; periodic due="+(.counts.periodicDue|tostring)+"; remaining="+(.counts.workRemaining|tostring);
      .body=(["", "Progress and coverage (saved state; no additional media reads):",
        "Media root: "+.mediaRoot+"; libraries="+([.libraries[].name]|join(", ")),"Last reported run: "+(if .run.startedAt!=null then (.run.startedAt|strftime("%Y-%m-%d %H:%M UTC")) else "not recorded" end)+"; mode="+.run.mode,
        "Unique files this run: attempted="+(.run.uniqueFilesAttempted|shown)+"; opened="+(.run.uniqueFilesOpened|shown)+"; metadata passed="+(.run.uniqueMetadataPassed|shown)+
        "; with passed decode ranges="+(.run.uniqueFilesDecoded|shown)+"; partially decoded="+(.run.uniqueFilesPartiallyDecoded|shown)+"; fully verified="+(.run.uniqueFilesCompleted|shown),
        "Overall files: "+(.overall|counts_line),
        "Deferred, blocked and periodic-due counts overlap coverage categories. Work remaining counts each file once.",
        "Measured capacity: "+.capacity.status+"; representative runs="+(.capacity.samples|tostring)+"/3 minimum; cadence follows the enabled User Scripts schedule; two-hour runtime budget.",
        (if (.capacity.status|startswith("sampling")) then "Measured sample capacity: "+(if .capacity.measuredSampleFilesPerWeek!=null then (.capacity.measuredSampleFilesPerWeek|floor|tostring)+" files/week from recent regular runs" else "collecting representative regular runs" end)+". Sampled positions and full decoding are separate evidence."
         else "Known-duration backlog estimate: "+(if .capacity.knownBacklogDaysLowerBound!=null then ((.capacity.knownBacklogDaysLowerBound|ceil)|tostring)+" days or more at measured net progress" else "not yet available" end)+"; pending files with unknown duration="+(.capacity.unknownDurations|shown)+". This is not a full-library completion promise." end),
        "Per-library saved coverage:"]+
        [.libraries[]|"- "+.name+": inventory="+(.inventory.status|gsub("_";" "))+"; "+(.counts|counts_line)]+
        [activity_line("Last attempted file";.lastActivity.attempt),activity_line("Last successful check";.lastActivity.success),activity_line("Last passed decode";.lastActivity.decoded),
        "Media-containing folders: total="+(.directories.total|tostring)+"; complete="+(.directories.complete|tostring)+"; in progress="+(.directories.inProgress|tostring)+"; untouched="+(.directories.untouched|tostring)+
        "; pending="+(.directories.pending|tostring)+"; blocked="+(.directories.blocked|tostring)+"; deferred="+(.directories.deferred|tostring)+". Inventory completion does not mean decoding completion; empty/excluded folders are not counted."]+
        [.directories.recent[]|folder_line("Recent folder")]+[.directories.pendingExamples[]|folder_line("Pending folder example")]+[.directories.blockedExamples[]|folder_line("Blocked folder example")]+[""]|join("\n"))
      ' >"$TMP_DIR/coverage-summary.json"
}

# One evidence gate is used by reports, new grabs, retries and bad-import rechecks.
# A clean normal decode of an overlapping interval vetoes replacement until a
# complete healthy cycle or a physical file-version change supersedes it.
integrity_corruption_jq() {
    cat <<'JQ'
def integrity_corruption:
 . as $f | $f.issue as $i |
 $f.auditIssue==null and $i.kind=="decode_error" and $i.proofVersion==7 and $i.origin=="decode" and
 $i.confirmationMethod=="dual-normal-video-v2" and $i.confirmed==true and ($i.confirmedRuns // 0)>=2 and
 $i.identity==$f.identity and ($i.confirmationKey|type)=="string" and ($i.cleanRechecks // 0)==0 and
 ($f.replacementVetoOverflow // false)==false and
 (($f.replacementVetoes // [])|type)=="array" and
 all(($f.replacementVetoes // [])[]; .identity!=$f.identity or
   ((.start|type)=="number" and (.end|type)=="number" and .end>.start and
    (($i.failedRange.end // 0)<=.start or ($i.failedRange.start // 0)>=.end))) and
 any($i.streamEvidence[]?;.primary==true and .type=="video" and .dualNormalFailed==true and .kind=="decode_error" and .exit>0);
JQ
}

render_report() {
    local status="$1" reason="$2" now temp body importance=normal previous="" signature attention=false sent=0
    now=$(date +%s)
    if [[ -f "$STATE_FILE" ]] && ! unpack_state "$STATE_FILE";then
        status=FAILED;reason='Current checkpoint invalid; prior validated evidence retained; no healthy result inferred'
        unpack_state "$PREVIOUS_STATE_FILE" || printf '{"schema":1,"files":{}}' >"$TMP_DIR/state.json"
    fi
    jq -e '.schema==1 and (.files|type)=="object"' "$TMP_DIR/state.json" >/dev/null 2>&1 || printf '{"schema":1,"files":{}}' >"$TMP_DIR/state.json"
    [[ -f "$TMP_DIR/stats.json" ]] || printf '{}' >"$TMP_DIR/stats.json"
    if recovery_valid;then cp "$RECOVERY_FILE" "$TMP_DIR/recovery-report.json";else printf '{"schema":1,"workflow":"arr-native","actions":{}}' >"$TMP_DIR/recovery-report.json";fi
    if [[ -f "$STATE_DIR/state/notified.json" ]];then cp "$STATE_DIR/state/notified.json" "$TMP_DIR/delivery.json";else printf '{}' >"$TMP_DIR/delivery.json";fi
    coverage_summary || return 1
    temp=$(mktemp "$STATE_DIR/.report.XXXXXX") || return 1
    jq --argjson guardWait "$GUARD_WAITED_SECONDS" -n --slurpfile state "$TMP_DIR/state.json" --slurpfile stats "$TMP_DIR/stats.json" --slurpfile journal "$TMP_DIR/recovery-report.json" --slurpfile receipt "$TMP_DIR/delivery.json" --slurpfile progress "$TMP_DIR/coverage-summary.json" \
      --argjson enabled "$AUTO_RECOVERY_ENABLED" --argjson now "$now" --argjson max "$NOTIFY_MAX_ITEMS" --arg status "$status" --arg reason "$reason" --arg mode "$MODE" --arg note "$RECOVERY_NOTE" "$(media_entity_jq)$(integrity_corruption_jq)"'
      def integrity_media($p): ($p|split("/")) as $a | {key:("path:"+($a[:2]|join("/"))),app:"Media integrity",label:($a[1] // $p),scope:($a[2:]|join("/"))};
      def replacement_candidate: (.issueSlot // "issue")!="auditIssue" and (.value|integrity_corruption);
      [$state[0].files|to_entries[]|. as $file|["issue","auditIssue"][] as $slot|select($file.value[$slot]!=null)|
        $file+{issueSlot:$slot,value:($file.value+{issue:($file.value[$slot]|
          if .kind=="intermittent_error" or (.kind=="unverified_timeout" and .confirmed!=true) then .alertable=false else . end)})}] as $rawIssues |
      ($rawIssues|map(.notificationPriority=(if replacement_candidate then 0 elif .value.issue.kind=="read_error" then 1 elif .value.issue.alertable!=false then 2 else 3 end))|sort_by(.notificationPriority,(if (.value.issue.id as $id|($receipt[0].displayedFindingIds // []|index($id))==null) then 0 else 1 end),(.value.issue.firstSeen // 0),.key)) as $issues |
      [$issues[]|select(replacement_candidate)] as $candidates |
      [$issues[]|select(.value.issue.alertable!=false)|select(.value.issue.kind!="decode_error" or (.value|del(.auditIssue)|integrity_corruption))] as $actionable |
      [$actionable[]|select(.value.issue.kind=="unverified_tool_or_resource")] as $resourceIssues |
      [$actionable[]|select(.value.issue.kind!="unverified_tool_or_resource")] as $individual |
      ([$individual|group_by(.notificationPriority)[]|.[0]]|.[0:$max]) as $reserved |
      (($reserved+[$individual[]|select(.value.issue.id as $id|([$reserved[].value.issue.id]|index($id))==null)])|.[0:$max]|sort_by(.notificationPriority,.key)) as $displayed |
      [$journal[0].actions|to_entries[]|.notice=(.key+":"+.value.status+":"+.value.reason+(if .value.status=="verifying" and (.value.verificationDeadlineAt // 0)>0 and $now>=.value.verificationDeadlineAt then ":native_retention_elapsed" elif .value.status=="verifying" and (.value.verificationDeadlineAt // 0)>0 and $now>=.value.verificationDeadlineAt-21600 then ":native_retention_at_risk" else "" end)) |
        if .value.status=="verifying" and $now>=(.value.verificationTargetAt // 9999999999) then
          .value.reason += (if (.value.verificationDeadlineAt // 0)>0 and $now>=.value.verificationDeadlineAt then " Native retention deadline elapsed; prior-file availability is not guaranteed." else " Six-hour verification goal missed; priority checks continue. No new repairs are admitted until this verification backlog clears." end)
        else . end] as $jobs |
      [$jobs[]|select(.value.status=="required" or .value.status=="downloading" or .value.status=="blocked" or .value.status=="review" or .value.status=="recovered" or .value.status=="cancelled" or .value.status=="resolved" or .value.status=="retry_wait" or
        (.value.status=="verifying" and $now>=(.value.verificationAttentionAt // ((.value.importedAt // .value.startedAt)+86400))))|
        select(.notice as $k|($receipt[0].recoveryEvents // []|index($k))==null)] as $notices |
      [$jobs[]|select(.value.status=="required" or .value.status=="blocked" or .value.status=="review" or .value.status=="retry_wait" or (.value.status=="verifying" and $now>=(.value.verificationAttentionAt // ((.value.importedAt // .value.startedAt)+86400))))] as $attention |
      (if $status=="FAILED" then "FAILED" elif $state[0].replacementCircuit.active==true or ($actionable|length)>0 or ($attention|length)>0 or $note!="" or $progress[0].capacity.attention==true or $stats[0].gpuStatus=="unavailable" then "WARNING" else $status end) as $effective |
      {schema:1,name:"media_integrity_audit",progress:($progress[0]|del(.body)),status:$effective,epoch:$now,mode:$mode,recoveryEnabled:$enabled,stats:$stats[0],
       coverage:{sampledCurrent:$progress[0].overall.sampledCurrent,sampleRemaining:$progress[0].overall.sampleRemaining,knownFiles:$progress[0].overall.total,fullyVerified:$progress[0].overall.verified,
        pendingVerification:$progress[0].overall.awaitingVerification,
        oldestPendingObservedAt:([$state[0].files[]|select((.verifiedAt // 0)==0)|.observedAt // empty]|min),
        pendingAgeUnknown:([$state[0].files[]|select((.verifiedAt // 0)==0 and (.observedAt // 0)==0)]|length)},
       coverageStatus:(if ($progress[0].overall.awaitingVerification // 0)>0 then "INCOMPLETE" else "CURRENT_CYCLE_COMPLETE" end),
       auditAttention:($state[0].replacementCircuit.active==true or $stats[0].gpuStatus=="unavailable" or $progress[0].capacity.attention==true or $note!="" or ($stats[0].inventoryErrors // 0)>0 or ($mode=="scan" and $stats[0].inventoryComplete==false and ($stats[0].targeted // false)!=true)),recoveryActions:($jobs|length),recoveryAttention:($attention|length),replacementCandidates:($candidates|length),activeFindings:($issues|length),actionableFindings:($actionable|length),recoveries:([$jobs[]|select(.value.status=="recovered")]|length),
       findingKeys:[$actionable|sort_by(.value.issue.id)[]|.value.issue.id+":"+.value.issue.kind+":"+(.value.issue.confirmed|tostring)+":"+((.value.issue.confirmedRuns // 0)>=2|tostring)],
       recoveryAttentionKeys:[$attention[].notice],displayedFindingIds:[$displayed[].value.issue.id],noticeKeys:[$notices[:$max][].notice],
       summary:("Media integrity: "+$effective+"; findings="+($issues|length|tostring)+"; replacement candidates="+($candidates|length|tostring)+"; replacement updates="+($notices|length|tostring)+"; sample checks current="+($progress[0].overall.sampledCurrent|tostring)+"/"+($progress[0].overall.total|tostring)),
       emailBody:(["MEDIA INTEGRITY REPORT — "+$effective+"; confirmed replacement candidates="+($candidates|length|tostring)+"; other actionable findings="+(($actionable|length)-($candidates|length)|tostring),
        "Run: "+$mode+"; "+$reason,
        "Automatic replacement: "+(if $enabled then "enabled with exact-target safeguards" else "disabled; originals retained" end)+". This audit does not move/delete library media."]+
        (if $note!="" then ["Needs attention: "+$note[0:300]] else [] end)+
        (if $state[0].replacementCircuit.active==true then ["Needs attention: "+$state[0].replacementCircuit.reason+". Existing replacements continue verification; original media retained."] else [] end)+
        (if $stats[0].gpuStatus=="unavailable" then ["Needs attention: Intel GPU unavailable; CPU sampling continues. "+($stats[0].gpuReason // "Driver/device initialization could not be verified"|gsub("[\\r\\n]+";" ")|.[0:280])] else [] end)+
        (if ($resourceIssues|length)>0 then ["\nVerifier resource checks — "+($resourceIssues|length|tostring)+" file(s) awaiting verification",
          "Finding: Decoder tools could not complete within available resources. Corruption remains unconfirmed.",
          "Action: Bounded retries use one thread and up to 4/8 GiB address space when memory and runtime allow. Media retained.",
          "Affected: "+([$resourceIssues[]|integrity_media(.key).label]|unique|.[0:$max]|join("; ")),
          "Next step: Scheduled verification retries automatically; review the verifier only if resource failures persist. Per-file evidence is in the attachment."] else [] end)+
        (([$notices[:$max][]|integrity_media(.value.path)+{status:(if .value.status=="recovered" or .value.status=="resolved" then "completed" elif .value.status=="blocked" or .value.status=="review" then "review" else "pending" end),
          reason:("Replacement: "+(.value.status|gsub("_";" "))),action:.value.reason[0:300],files:"This audit does not move library files; native Arr recycling is not asserted without proof.",
          next:(if .value.status=="recovered" or .value.status=="resolved" then "No further action for this verified outcome." elif .value.status=="blocked" or .value.status=="review" then "Review the replacement blocker; library media remains protected." else "Await native import and full replacement verification." end),reference:("integrity:"+.key)}]+
        [$displayed[]|. as $finding|select($finding.value.issue.kind!="decode_error" or all($jobs[];.value.path!=$finding.key or (.value.status|IN("downloading","verifying","recovered","resolved")|not)))|integrity_media(.key)+{status:(if replacement_candidate then (if $enabled then "pending" else "review" end) elif .value.issue.kind=="decode_error" then "pending" else "review" end),reason:((if replacement_candidate then "Confirmed primary-video corruption" else (.value.issue.kind|gsub("_";" ")) end)+"; confirming runs="+((.value.issue.confirmedRuns // 0)|tostring)+"; "+((.value.issue.evidence // "")|gsub("\\n";" ")|.[0:200])),
          action:(if replacement_candidate then "Corruption confirmed; replacement still requires the recovery setting and exact Arr safeguards." else "Finding retained; no replacement authorized by this check." end),
          next:(if replacement_candidate then (if $enabled then "Follow the guarded replacement workflow." else "Review confirmed corruption before enabling recovery." end) elif .value.issue.kind=="read_error" then "Check storage, mount and drive health." elif .value.issue.kind=="decode_error" then "Await an independent confirming scan." else "Review the verifier/container/stream evidence; this finding alone does not authorize replacement." end),reference:.value.issue.id}])|group_by(.key)|sort_by([if any(.[];.status=="review" and (.action|startswith("Corruption confirmed"))) then 0 elif any(.[];.status=="review") then 1 elif any(.[];.status=="pending") then 2 else 3 end,.[0].key])|map(media_entity_text))+
        ["", "PROGRESS",
         "Files inspected this run: "+(($stats[0].uniqueFilesAttempted // $progress[0].run.uniqueFilesAttempted // 0)|tostring)+"; samples passed="+(($stats[0].sampleFilesPassed // 0)|tostring)+"; fully verified="+(($stats[0].cyclesCompleted // 0)|tostring)+".",
         "Coverage: samples current="+($progress[0].overall.sampledCurrent|tostring)+"/"+($progress[0].overall.total|tostring)+"; full verification remaining="+($progress[0].overall.awaitingVerification|tostring)+". Samples do not certify the whole file.",
         "Decoder checks: GPU video="+(($stats[0].gpuVideoRangesPassed // 0)|tostring)+"; CPU="+((($stats[0].cpuSamplesPassed // 0)+($stats[0].cpuDeepRangesPassed // 0))|tostring)+"; CPU audio="+(($stats[0].cpuAudioRangesPassed // 0)|tostring)+"; GPU-to-CPU video retries="+(($stats[0].gpuFallbacks // 0)|tostring)+".",
         "Last checked: "+(($progress[0].lastActivity.attempt.path // "No decoder work this invocation")|.[0:180]),
         "Work allocation (seconds): imports="+(($stats[0].laneWallSeconds.imports // 0|round)|tostring)+"; replacements="+(($stats[0].laneWallSeconds.replacement // 0|round)|tostring)+"; library="+(($stats[0].laneWallSeconds.baseline // 0|round)|tostring)+"; investigation="+(($stats[0].laneWallSeconds.investigation // 0|round)|tostring),
        "New imports awaiting sampling: "+(($stats[0].importPriority.pending // 0)|tostring)+"; oldest wait="+((($stats[0].importPriority.oldestAgeSeconds // 0)/60|floor)|tostring)+" minute(s)",
        "GPU run: hardware video ranges="+(($stats[0].gpuRunSummary.hardwareVideoRanges // 0)|tostring)+"; software fallbacks="+(($stats[0].gpuRunSummary.softwareFallbacks // 0)|tostring)+"; sample workers="+(($stats[0].sampleWorkers // 1)|tostring),
        "File handling: Arr owns native replacement/recycling. This script never moves or deletes library media.",
         "Individual findings shown="+($displayed|length|tostring)+"; grouped resource findings="+($resourceIssues|length|tostring)+"; replacement updates="+([$notices[:$max][]]|length|tostring)+". Details: attached report."]|join("\n")),
       body:(["Replacement actions and results:"]+
       [$notices[:$max][]|"- "+.value.app+" | "+.value.path+" | "+.value.status+
        "\n  Incident: integrity:"+.key+"\n  Action/evidence: "+.value.reason+"\n  Target IDs: "+(.value.targets|tostring)+"; original file ID: "+(.value.fileId|tostring)+
        "\n  Selected release: "+(.value.selected.title // "none; original retained")+"; download ID: "+(.value.downloadId // "none")+
        "\n  Replacement files: "+((.value.replacementFiles // []|map({path,fileId}))|tostring)+
        "\n  Attempts: "+((.value.attempts // []|length)|tostring)+"; retry no earlier than epoch: "+((.value.retryAt // 0)|tostring)+
        "\n  Configured native recycling retention days: "+((.value.binRetentionDays // "unknown")|tostring)+"; verification deadline: "+(if (.value.verificationDeadlineAt // 0)>0 then (.value.verificationDeadlineAt|strftime("%Y-%m-%d %H:%M UTC")) else "no timed native cleanup verified" end)+
        "\n  Last API diagnostic: "+((.value.lastError // {})|tostring)+"\n  Recent transitions: "+((.value.events[-5:] // []|map(.status+": "+.reason))|join("; "))]+
       ["", "Current actionable findings (replacement/storage issues first):", "Showing "+([$actionable[0:$max][]]|length|tostring)+" of "+($actionable|length|tostring)+" actionable findings; "+((($actionable|length)-$max)|if .>0 then tostring else "0" end)+" omitted. Quiet pending verification="+(($issues|length)-($actionable|length)|tostring)+"; all remain in saved state."]+
       [$actionable[0:$max][]|"- "+.key+" | "+.value.issue.kind+"\n  Finding ID: "+.value.issue.id+"; separate confirming runs: "+((.value.issue.confirmedRuns // 0)|tostring)+
        "\n  Stream checks: "+((.value.issue.streamEvidence // []|map("#"+((.index // "unknown")|tostring)+" "+(.type // "stream")+" ("+(.codec // "unknown codec")+"; "+(if .primary then "primary" else "additional" end)+"): "+.kind+"; exit="+(.exit|tostring)+"; range="+(if .complete then "completed" else "not completed" end)))|join("; "))+"\n  Evidence: "+((.value.issue.evidence // "")|gsub("[\r\n]+";" ")|.[0:650])+"\n  Next action: "+
        (if replacement_candidate then "Primary-video failure confirmed by matching normal CPU/GPU checks in two separate runs. Replacement eligible only after exact Arr safety checks. "+(if $enabled then "Exact-rule selection is bounded; see job outcome." else "Recovery disabled; review evidence before enabling automation." end)
         elif .value.issue.kind=="recoverable_media_defect" then "Strict check failed but normal stream checks completed. Possible recoverable defect; review required, no automatic replacement." elif .value.issue.kind=="auxiliary_track_error" then "Failure is confined to an additional track. Main selected streams were checked separately; no automatic replacement." elif .value.issue.kind=="decode_error" then "Suspected decode failure; another independent matching observation is required. No replacement authorized." elif .value.issue.kind=="read_error" then "Storage read failed. Check the array, drive or mount before retrying; downloading another copy is not authorized." elif .value.issue.alertable==false then "Verification pending; this limitation does not establish media damage. Original retained; later checks resume without authorizing replacement." else "Audit could not verify this range. Review access, container, tool or resource evidence; no replacement authorized." end)]+
       ["", "Full verification requires all planned decode ranges; a download/import event alone does not prove integrity. Native bin retention continues independently. Verification targets six hours after import, shortened for smaller native retention; missed goals alert while native retention continues independently. No rollback is guaranteed. --recovery-status includes bounded transition history."]|join("\n"))}' >"$temp" || return 1
    if [[ "${INTEGRITY_ADMISSION_ONLY:-false}" == true ]];then
        jq '.admissionDeferred=true|.auditAttention=false' "$temp" >"$temp.next" && mv "$temp.next" "$temp" || return 1
    fi
    # Compact current progress, followed by distinct file/stream evidence.
    # Keep the full bounded findings: report publication never byte-cuts a record.
    jq -r '.emailBody+"\n\nDETAILED FINDING AND REPLACEMENT EVIDENCE\n"+
      .body' "$temp" >"$STATE_DIR/reports/latest-report.txt.new" &&
      mv "$STATE_DIR/reports/latest-report.txt.new" "$STATE_DIR/reports/latest-report.txt" || return 1
    usr_report_format_file "$STATE_DIR/reports/latest-report.txt" || printf 'Report formatting unavailable; original report retained.\n' >&2
    body=$(jq -r .emailBody "$temp") || return 1
    signature=$(jq -c '{status,findingKeys,recoveryAttentionKeys,capacityKey:(if .progress.capacity.attention==true then .progress.capacity.status else null end),replacementCircuit:(.stats.replacementCircuit.active // false),gpuUnavailable:(.stats.gpuStatus=="unavailable"),note:$note,reason:$reason}' --arg note "$RECOVERY_NOTE" --arg reason "$( [[ "$status" != FAILED ]] || printf '%s' "$reason" )" "$temp"|sha256sum|awk '{print $1}')
    previous=$(jq -r '.signature // ""' "$TMP_DIR/delivery.json")
    jq -e '.auditAttention==true or .actionableFindings>0 or .recoveryAttention>0 or .status=="FAILED" or (.status=="WARNING" and .activeFindings==0)'  "$temp" >/dev/null && attention=true
    if [[ "$MODE" != inventory && "${INTEGRITY_ADMISSION_ONLY:-false}" != true ]] && { jq -e '.noticeKeys|length>0' "$temp" >/dev/null || [[ "$attention" == true && ( "$signature" != "$previous" ) ]]; };then
        [[ "$attention" != true ]] || importance=warning;[[ "$status" != FAILED ]] || importance=alert
        jq -n --arg body "$body" --arg signature "$signature" --argjson epoch "$now" '{schema:1,body:$body,signature:$signature,epoch:$epoch}' >"$STATE_DIR/state/pending-notification.json.new" && mv "$STATE_DIR/state/pending-notification.json.new" "$STATE_DIR/state/pending-notification.json" || return 1
        if [[ -x "$NOTIFY_BIN" ]] && USR_REPORT_FILE="$STATE_DIR/reports/latest-report.txt" integrity_notify timeout 30 "$NOTIFY_BIN" -i "$importance" -s 'Media Integrity Audit' -d "$(jq -r .summary "$temp")" -m "$body";then
            jq --arg signature "$signature" --argjson sentAt "$now" --slurpfile report "$temp" '.signature=$signature | .sentAt=$sentAt | .recoveryEvents=((.recoveryEvents // [])+$report[0].noticeKeys|unique|.[-512:]) | .displayedFindingIds=$report[0].displayedFindingIds' "$TMP_DIR/delivery.json" >"$STATE_DIR/state/notified.json.new" && mv "$STATE_DIR/state/notified.json.new" "$STATE_DIR/state/notified.json" || return 1
            rm -f "$STATE_DIR/state/pending-notification.json";sent=1
        else log WARNING 'Grouped integrity notification failed; delivery remains pending';fi
    elif [[ "$attention" == false ]];then rm -f "$STATE_DIR/state/pending-notification.json";fi
    [[ "${INTEGRITY_REPORT_EXPORT_LOST:-false}" != true ]] || return 75
    local PREVIOUS_DEFERRED_SINCE=0 PREVIOUS_DEFERRALS=0
    if [[ -f "$STATUS_DIR/media_integrity_audit.json" ]];then
      PREVIOUS_DEFERRED_SINCE=$(jq -r '.deferredSince // 0' "$STATUS_DIR/media_integrity_audit.json")
      PREVIOUS_DEFERRALS=$(jq -r '.consecutiveDeferrals // 0' "$STATUS_DIR/media_integrity_audit.json")
    fi
    local completed=0 installed="$now" first="$now"
    if [[ -f "$STATUS_DIR/media_integrity_audit.json" ]];then
        completed=$(jq -r '.lastCompletedScanAt // 0' "$STATUS_DIR/media_integrity_audit.json");installed=$(jq -r '.installedAt // .epoch' "$STATUS_DIR/media_integrity_audit.json");first=$(jq -r '.firstScheduledAt // .epoch' "$STATUS_DIR/media_integrity_audit.json")
    fi
    decode_progress=$(integrity_saved_decode_at)
    if [[ "$MODE" == scan && "$WORKER_FINISHED" == true && "$status" != FAILED && "$status" != DEFERRED ]] && jq -e '.inventoryComplete==true and (.validationOnly // false)==false' "$TMP_DIR/stats.json" >/dev/null;then completed="$now";fi
    local progress_completed=0
    [[ ! -f "$STATUS_DIR/media_integrity_audit.json" ]] || progress_completed=$(jq -r '.lastProgressScanAt // 0' "$STATUS_DIR/media_integrity_audit.json")
    if [[ "$MODE" == scan && "$WORKER_FINISHED" == true && "$status" != FAILED ]] && jq -e '.inventoryComplete==true and ((.segmentsPassed // 0)>0 or (.sampleRangesPassed // 0)>0 or (.quickPassed // 0)>0)' "$TMP_DIR/stats.json" >/dev/null;then progress_completed="$now";fi
    local stalled=0
    [[ ! -f "$STATUS_DIR/media_integrity_audit.json" ]] || stalled=$(jq -r '.stalledCompletedRuns // 0' "$STATUS_DIR/media_integrity_audit.json")
    if [[ "$MODE" == scan && "$WORKER_FINISHED" == true && "$status" != DEFERRED && "$status" != FAILED ]];then
      if jq -e '.coverage.pendingVerification>0 and (.stats.segmentsPassed // 0)==0 and (.stats.sampleRangesPassed // 0)==0 and (.stats.cyclesCompleted // 0)==0 and (.stats.quickPassed // 0)==0' "$temp" >/dev/null;then stalled=$((stalled+1));else stalled=0;fi
    fi
    jq --argjson stalled "$stalled" '.stalledCompletedRuns=$stalled' "$temp" >"$temp.next" && mv "$temp.next" "$temp" || return 1
    local delivery=suppressed;((sent==0)) || delivery=sent;[[ ! -f "$STATE_DIR/state/pending-notification.json" ]] || delivery=failed
    local current_schedule
    current_schedule=$(usr_scripts_schedule_evidence media_integrity_audit) || current_schedule='{"verified":false}'
    local destination="$STATUS_DIR/media_integrity_audit.json" real_scan=0 decode_progress=0 inventory_at=0
    if [[ -f "$destination" ]];then
      real_scan=$(jq -r '.lastRealScanAt // 0' "$destination");decode_progress=$(jq -r '.lastDecodeProgressAt // 0' "$destination");inventory_at=$(jq -r '.lastInventoryCompletedAt // 0' "$destination")
    fi
    if [[ "$MODE" == scan && "$WORKER_FINISHED" == true && "$status" != FAILED && "$status" != DEFERRED ]] && jq -e '(.validationOnly // false)==false' "$TMP_DIR/stats.json" >/dev/null;then
      real_scan="$now"
      jq -e '.inventoryComplete==true' "$TMP_DIR/stats.json" >/dev/null && inventory_at="$now"
    fi
    if [[ ( "$MODE" == scan || "$MODE" == priority || "$MODE" == recover ) && "$WORKER_FINISHED" == true && "$status" != FAILED && "$status" != DEFERRED ]] &&
       jq -e '(.mediaSecondsDecoded // 0)>0 or (.segmentsPassed // 0)>0' "$TMP_DIR/stats.json" >/dev/null;then
      local actual_decode
      actual_decode=$(jq -r --argjson now "$now" '.lastActivity.decoded.epoch // $now' "$TMP_DIR/state.json")
      if [[ "$actual_decode" =~ ^[0-9]+$ ]] && ((actual_decode<=now && actual_decode>decode_progress));then decode_progress=$actual_decode;fi
    fi
    [[ "$MODE" != tick ]] || destination="$STATUS_DIR/media_integrity_recovery.json"
    [[ "$MODE" != priority ]] || destination="$STATUS_DIR/media_integrity_priority.json"
    jq --argjson real "$real_scan" --argjson decoded "$decode_progress" --argjson inventory "$inventory_at" --argjson schedule "$current_schedule" --arg notification "$delivery" --arg version "$SCRIPT_VERSION" --argjson progress "$progress_completed" --argjson completed "$completed" --argjson installed "$installed" --argjson first "$first" '.+{evidenceSchema:2,lastRealScanAt:$real,lastDecodeProgressAt:$decoded,lastInventoryCompletedAt:$inventory,notification:$notification,scriptVersion:$version,schedule:$schedule,lastCompletedScanAt:$completed,lastProgressScanAt:$progress,installedAt:$installed,firstScheduledAt:$first}' "$temp" >"$destination.new" && mv "$destination.new" "$destination" || return 1

    local pending_since=0 deferred_count=0
    if [[ "$status" == DEFERRED ]];then
      pending_since=$(jq -r '.deferredSince // 0' "$destination")
      [[ "$pending_since" != 0 ]] || pending_since=$now
      deferred_count=$(jq -r '.consecutiveDeferrals // 0' "$destination")
      # Prior receipt was replaced above; preserve counters captured at report entry.
      pending_since=${PREVIOUS_DEFERRED_SINCE:-$pending_since};((pending_since>0)) || pending_since=$now
      deferred_count=$(( ${PREVIOUS_DEFERRALS:-0}+1 ))
    fi
    jq --arg blocker "$reason" --argjson since "$pending_since" --argjson count "$deferred_count" --argjson attempts "$GUARD_ATTEMPTS" --argjson waited "$GUARD_WAITED_SECONDS" '.+{blocker:$blocker,deferredSince:$since,consecutiveDeferrals:$count,guardAttempts:$attempts,guardWaitSeconds:$waited}' "$destination" >"$destination.next" && mv "$destination.next" "$destination" || return 1
    RUN_REPORT_WRITTEN=true;log INFO "$(jq -r .summary "$temp")";rm -f "$temp"
}

# Arr-native recovery never moves/unlinks library media, deletes file records,
# changes monitoring, forces imports or purges bins. Only POST /release is allowed.
recovery_valid() { recovery_document_valid "$RECOVERY_FILE"; }
recovery_document_valid() {
    local document="$1"
    [[ -f "$document" && ! -L "$document" ]] || return 1
    jq -e '.schema==1 and .workflow=="arr-native" and (.actions|type)=="object" and all(.actions|to_entries[];
      (.key|test("^[a-f0-9]{64}$")) and (.value.app=="Sonarr" or .value.app=="Radarr") and
      (.value.parentId|type)=="number" and .value.parentId>0 and (.value.fileId|type)=="number" and .value.fileId>0 and
      (.value.path|type)=="string" and (.value.path|startswith("/")|not) and all(.value.path|split("/")[];.!="" and .!="." and .!="..") and
      (.value.identity|type)=="array" and (.value.identity|length)==5 and all(.value.identity[];type=="string" and test("^[0-9]+$")) and
      (.value.targets|type)=="array" and (.value.targets|length)>0 and all(.value.targets[];type=="number" and .>0) and
      (.value.status as $s|["required","selected","grab_intent","downloading","imported","verifying","recovered","blocked","review","cancelled","resolved","retry_wait"]|index($s))!=null and
      (.value.events|type)=="array" and (.value.events|length)<=32)' "$document" >/dev/null
}
recovery_update() {
    local filter="$1" tmp fd previous="${RECOVERY_FILE%.json}.previous.json";shift
    tmp=$(mktemp "$STATE_DIR/.recovery.XXXXXX") || return 1
    jq "$@" "$filter" "$RECOVERY_FILE" >"$tmp" || { rm -f "$tmp";return 1; }
    # Journal only meaningful transitions, capped per action; polling/progress
    # timestamps never create an unbounded event stream or new notification.
    jq --slurpfile old "$RECOVERY_FILE" --argjson now "$(date +%s)" '.actions |= with_entries(
      .key as $id | if ($old[0].actions[$id].status!="" and ($old[0].actions[$id].status!=.value.status or $old[0].actions[$id].reason!=.value.reason)) then
       .value.events=((.value.events // [])+[{at:$now,status:.value.status,reason:.value.reason}]|.[-32:]) else . end)' "$tmp" >"$tmp.events" && mv "$tmp.events" "$tmp" || return 1
    recovery_document_valid "$tmp" || { rm -f "$tmp";return 1; }
    if jq -e --slurpfile next "$tmp" '.==$next[0]' "$RECOVERY_FILE" >/dev/null;then rm -f "$tmp";return 0;fi
    exec {fd}>"$STATE_EXPORT_LOCK" || return 1
    flock -s -w 5 "$fd" && recovery_valid && cp "$RECOVERY_FILE" "$previous.new" && sync -f "$previous.new" && mv -f "$previous.new" "$previous" && sync -f "$tmp" && mv -f "$tmp" "$RECOVERY_FILE" && sync -f "$RECOVERY_FILE"
    local rc=$?;exec {fd}>&-;rm -f "$tmp";return "$rc"
}
recovery_set() {
    recovery_update 'if .actions[$id].status==$status and .actions[$id].reason==$reason then . else .actions[$id].status=$status | .actions[$id].reason=$reason | .actions[$id].updatedAt=$now end' \
      --arg id "$1" --arg status "$2" --arg reason "$3" --argjson now "$(date +%s)"
}
# Retry idempotent reads only. Requests and diagnostics never include API keys.
recovery_api() {
    local method="$1" endpoint="$2" output="$3" payload="${4:-}" rc=0 attempt limit=1 remaining seconds args=() request_url app
    RECOVERY_HTTP=000;RECOVERY_LAST_OPERATION="$method $endpoint";RECOVERY_LAST_EXIT=0
    app=Radarr;[[ "$RECOVERY_ROOT" != "${SONARR_API_ROOT%/}" ]] || app=Sonarr
    # Connection discovery sets the explicit application even when its selected
    # compatibility root differs from the configured initial hint.
    app="${RECOVERY_APP:-$app}"
    request_url=$(arr_contract_url "$app" "$RECOVERY_ROOT" "$endpoint") || return 1
    if [[ "$method" != GET ]];then
        arr_contract_write_allowed "$app" "$RECOVERY_ROOT" "$method" "$endpoint" &&
          arr_contract_assert_current "$app" "$RECOVERY_ROOT" "$RECOVERY_KEY" "$TMP_DIR" || { RECOVERY_LAST_EXIT=75;return 75; }
    fi
    [[ "$method" == GET || ( "$method" == POST && "$endpoint" == /release ) ]] || return 2
    [[ "$method" != GET ]] || limit=2
    [[ "$method" != POST ]] || args+=(--header 'Content-Type: application/json' --data-binary "@$payload")
    for ((attempt=1;attempt<=limit;attempt++));do
        seconds=10;[[ "$endpoint" != /release\?* ]] || seconds=30
        if ((RECOVERY_DEADLINE>0));then remaining=$((RECOVERY_DEADLINE-$(date +%s)));((remaining>0)) || { RECOVERY_LAST_EXIT=124;return 124; };((remaining>=seconds)) || seconds=$remaining;fi
        rc=0
        RECOVERY_HTTP=$(curl --silent --show-error --retry 0 --connect-timeout 4 --max-time "$seconds" --max-filesize 67108864 \
          --request "$method" --header "X-Api-Key: $RECOVERY_KEY" --output "$output" --write-out '%{http_code}' \
          "${args[@]}" "$request_url" 2>"$TMP_DIR/recovery-curl.error") || rc=$?
        RECOVERY_LAST_EXIT=$rc
        if ((rc==0)) && [[ "$RECOVERY_HTTP" == 2?? || ( "$method" == GET && "$RECOVERY_HTTP" == 404 ) ]];then
            [[ "$method" != GET || "$RECOVERY_HTTP" == 404 ]] || arr_contract_validate "$app" "$endpoint" "$output" || return 1
            return 0
        fi
        [[ "$method" == GET && ( "$rc" == 28 || "$rc" == 7 || "$rc" == 6 || "$RECOVERY_HTTP" == 429 || "$RECOVERY_HTTP" == 502 || "$RECOVERY_HTTP" == 503 || "$RECOVERY_HTTP" == 504 ) ]] || break
        ((attempt>=limit)) || sleep 1
    done
    return 1
}
recovery_api_diagnostic() {
    local id="$1" detail="$2"
    recovery_update '.actions[$id].lastError={at:$now,detail:$detail,operation:$operation,http:$http,exit:$exit}' --arg id "$id" --arg detail "$detail" \
      --arg operation "${RECOVERY_LAST_OPERATION:-native response validation}" --arg http "${RECOVERY_HTTP:-000}" --argjson exit "${RECOVERY_LAST_EXIT:-0}" --argjson now "$(date +%s)"
}
recovery_connection() {
    case "$1" in Sonarr) RECOVERY_ROOT="$SONARR_API_ROOT";RECOVERY_KEY="$SONARR_API_KEY";;Radarr) RECOVERY_ROOT="$RADARR_API_ROOT";RECOVERY_KEY="$RADARR_API_KEY";;*) return 1;;esac
    [[ -n "$RECOVERY_KEY" && "$RECOVERY_KEY" != PUT_YOUR_* && "$RECOVERY_ROOT" =~ ^https?://[^[:space:]]+/api/v[0-9]+$ ]] || return 1
    local record="$TMP_DIR/$1-contract.json" base="${RECOVERY_ROOT%/api/v*}"
    RECOVERY_APP="$1"
    arr_contract_cached "$1" "$base" "$RECOVERY_KEY" "$TMP_DIR" "$record" || return 1
    RECOVERY_ROOT=$(jq -er .root "$record") || return 1
    arr_contract_record "$record" "$STATE_DIR/state/arr-api-capabilities.json"
}
recovery_tags_allow() {
    local object="$1" catalog="$TMP_DIR/recovery-control-tags.json"
    jq -e '(.tags|type)=="array" and (.tags|length)==0' "$object" >/dev/null && return 0
    recovery_api GET /tag "$catalog" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
    arr_contract_tags_allow "$object" "$catalog" "$(arr_contract_protected_labels)"
}
recovery_file_tool() {
    [[ "$1" == identity ]] || return 2
    timeout 10 docker exec --user 99:100 "$BAZARR_CONTAINER" python3 -c '
import json,os,stat,sys
root,rel=sys.argv[1:];p=os.path.join(root,rel)
if not rel or rel.startswith("/") or any(v in ("",".","..") for v in rel.split("/")) or os.path.realpath(p)!=p:raise ValueError("unsafe/symlinked media path")
s=os.stat(p,follow_symlinks=False)
if not stat.S_ISREG(s.st_mode):raise ValueError("not regular media")
print(json.dumps([str(v) for v in (s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns)]))
' "$MEDIA_CONTAINER_ROOT" "$2" </dev/null
}
recovery_quiet_app() {
    local parent="$1" kind="$2" exact="${3:-[]}" queue="$TMP_DIR/recovery-queue.json" commands="$TMP_DIR/recovery-commands.json" health="$TMP_DIR/recovery-health.json"
    recovery_api GET '/health' "$health" && [[ "$RECOVERY_HTTP" == 200 ]] && jq -e '
      type=="array" and all(.[]; (.type // ""|ascii_downcase) as $level |
        $level!="error" and (if $level=="warning" then (.source // ""|test("Indexer|ImportList|Update|Recycl";"i")) else ["notice","info"]|index($level)!=null end))' "$health" >/dev/null || return 1
    recovery_api GET '/queue?page=1&pageSize=1000&includeUnknownSeriesItems=true&includeUnknownMovieItems=true' "$queue" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
    jq -e --arg field "$kind" --argjson parent "$parent" --argjson exact "$exact" '
      (.records|type)=="array" and (.totalRecords|type)=="number" and .totalRecords==(.records|length)
      and all(.records[]; (.episodeId // .episode.id // 0) as $episode |
        (.[$field] // 0)>0 and (.[$field]!=$parent or
        ($field=="seriesId" and $episode>0 and ($exact|index($episode))==null)))' "$queue" >/dev/null || return 1
    recovery_api GET '/command' "$commands" && [[ "$RECOVERY_HTTP" == 200 ]] && jq -e --arg field "$kind" --argjson parent "$parent" '
      def routine: (.name // .body.name // ""|ascii_downcase) as $n |
        ["checkhealth","rsssync","refreshmonitoreddownloads","applicationupdatecheck","messagingcleanup","trimlog","housekeeping","episodesearch","moviessearch","moviesearch","seasonsearch","seriessearch","missingepisodesearch","cutoffunmetepisodesearch","missingmoviessearch","cutoffunmetmoviessearch"]|index($n)!=null;
      type=="array" and all(.[]; ((.status // ""|ascii_downcase) as $s|["completed","failed","cancelled","aborted"]|index($s)!=null) or routine or
        ((.body[$field] // .[$field] // 0)>0 and (.body[$field] // .[$field])!=$parent))' "$commands" >/dev/null
}

recovery_platform_ready() {
    local version
    version=$(sed -n 's/^version="\([^"]*\)"/\1/p' /etc/unraid-version 2>/dev/null) || return 1
    [[ "$version" == 7.* ]]
}
integrity_scope_allows() {
    local path="$1" scope
    [[ "$path" != /* && "$path" != *'/../'* && "$path" != ../* ]] || return 1
    for scope in "${LIBRARY_SUBDIRS[@]}";do [[ "$path" != "$scope/"* ]] || return 0;done
    return 1
}
integrity_native_relative() {
    local app="$1" path="$2"
    jq -ner --arg app "${app,,}" --arg path "$path" --arg root "$MEDIA_HOST_ROOT" --argjson owners "$INTEGRITY_LIBRARY_OWNERS" '
      [$owners[]|select(.source==$app)|select(.native as $n|$path|startswith($n+"/"))]|sort_by(.native|length)|reverse|
      .[0] as $owner|select($owner!=null)|$owner.host+($path|ltrimstr($owner.native))|ltrimstr($root+"/")'
}
recovery_base_plan() {
    local candidate="$1" output="$2" app relative expected catalog parent files targets file_id parent_id path
    printf '[]\n' >"$TMP_DIR/recovery-linked.json"
    relative=$(jq -r .key "$candidate"); expected="$TMP_DIR/recovery-expected.json"
    jq '.value.identity' "$candidate" >"$expected"
    recovery_capacity_ready "$(jq -r '.[2]' "$expected")" || return 1
    integrity_scope_allows "$relative" || return 1
    local owner
    owner=$(jq -cne --arg host "$MEDIA_HOST_ROOT/$relative" --argjson owners "$INTEGRITY_LIBRARY_OWNERS" '
      [$owners[]|select(.host as $root|$host|startswith($root+"/"))]|select(length>0)|
      select((map(.source)|unique|length)==1)|sort_by(.host|length)|last') || return 1
    case "$(jq -r .source <<<"$owner")" in sonarr) app=Sonarr;;radarr) app=Radarr;;*) return 1;;esac
    path=$(jq -nr --arg host "$MEDIA_HOST_ROOT/$relative" --argjson owner "$owner" '$owner.native+($host|ltrimstr($owner.host))') || return 1
    recovery_connection "$app" || return 1
    catalog="$TMP_DIR/recovery-catalog.json"; files="$TMP_DIR/recovery-files.json"; targets="$TMP_DIR/recovery-targets.json"
    if [[ "$app" == Sonarr ]]; then
        recovery_api GET /series "$catalog" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
        jq --arg path "$path" '[.[]|select(.monitored==true) | . as $parent | select($path|startswith($parent.path+"/"))]' "$catalog" >"$TMP_DIR/recovery-parent.json" || return 1
        [[ $(jq length "$TMP_DIR/recovery-parent.json") == 1 ]] || return 1
        parent_id=$(jq -r '.[0].id' "$TMP_DIR/recovery-parent.json")
        recovery_api GET "/episodefile?seriesId=$parent_id" "$files" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
        jq --arg path "$path" '[.[]|select(.path==$path)]' "$files" >"$TMP_DIR/recovery-match.json" || return 1
        [[ $(jq length "$TMP_DIR/recovery-match.json") == 1 ]] || return 1
        file_id=$(jq -r '.[0].id' "$TMP_DIR/recovery-match.json")
        recovery_api GET "/episode?seriesId=$parent_id" "$targets" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
        jq --argjson file "$file_id" --argjson parent "$parent_id" '[.[]|select(.episodeFileId==$file and .seriesId==$parent)]' "$targets" >"$TMP_DIR/recovery-linked.json" || return 1
        jq -e 'length>0 and all(.[]; .monitored==true and .hasFile==true and .id>0)' "$TMP_DIR/recovery-linked.json" >/dev/null || return 1
        jq -e --slurpfile parent "$TMP_DIR/recovery-parent.json" 'all(.[]; .seasonNumber as $n | any($parent[0][0].seasons[]; .seasonNumber==$n and .monitored==true))' "$TMP_DIR/recovery-linked.json" >/dev/null || return 1
        jq '[.[].id]|sort|unique' "$TMP_DIR/recovery-linked.json" >"$targets.ids"
    else
        recovery_api GET /movie "$catalog" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
        jq --arg path "$path" '[.[]|select(.monitored==true and .hasFile==true and .movieFile.path==$path and .movieFileId==.movieFile.id)]' "$catalog" >"$TMP_DIR/recovery-match.json" || return 1
        [[ $(jq length "$TMP_DIR/recovery-match.json") == 1 ]] || return 1
        parent_id=$(jq -r '.[0].id' "$TMP_DIR/recovery-match.json");file_id=$(jq -r '.[0].movieFileId' "$TMP_DIR/recovery-match.json")
        jq '[.[0].id]' "$TMP_DIR/recovery-match.json" >"$targets.ids"
    fi
    [[ "$file_id" =~ ^[1-9][0-9]*$ && "$parent_id" =~ ^[1-9][0-9]*$ ]] || return 1
    recovery_quiet_app "$parent_id" "$([[ "$app" == Sonarr ]] && printf seriesId || printf movieId)" "$(cat "$targets.ids")" || return 1
    recovery_file_tool identity "$relative" >"$TMP_DIR/recovery-identity.json" || return 1
    jq -e --slurpfile expected "$expected" '.==$expected[0]' "$TMP_DIR/recovery-identity.json" >/dev/null || return 1
    jq -n --arg apiRoot "$RECOVERY_ROOT" --arg app "$app" --arg path "$relative" --arg apiPath "$path" --argjson parent "$parent_id" --argjson file "$file_id" \
      --slurpfile candidate "$candidate" --slurpfile ids "$targets.ids" --argjson now "$(date +%s)" \
      '{app:$app,apiRoot:$apiRoot,path:$path,apiPath:$apiPath,parentId:$parent,fileId:$file,targets:$ids[0],identity:$candidate[0].value.identity,
        finding:$candidate[0].value.issue,status:"prepared",startedAt:$now,updatedAt:$now,reason:"Exact monitored Arr file/targets and unchanged decoder identity verified"}' >"$output"
}
recovery_runtime_matches() {
    local current
    current=$(timeout 12 docker exec --user 99:100 "$BAZARR_CONTAINER" sh -c 'ffmpeg -version | sed -n "1p"; ffprobe -version | sed -n "1p"') || return 1
    jq -e --arg toolset "$current" '.toolset==$toolset' "$TMP_DIR/state.json" >/dev/null
}

recovery_select_release() {
    timeout 12 docker exec -i --user 99:100 "$BAZARR_CONTAINER" python3 -c '
import json,re,sys
x=json.load(sys.stdin);j=x['\''job'\''];profile=j['\''profile'\''];old=j['\''originalMedia'\''];app=j['\''app'\'']
# Preserve native profile ordering, including grouped qualities. Unknown quality
# IDs, source metadata, rejection formats and episode mappings fail closed.
weights={}
for i,g in enumerate(profile['\''items'\'']):
 for q in ([g.get('\''quality'\'')] if not g.get('\''items'\'') else [v.get('\''quality'\'') for v in g['\''items'\'']]):
  if q and g.get('\''allowed'\'') is True:weights[q['\''id'\'']]=i
oldq=old['\''quality'\'']['\''quality'\'']['\''id'\''];minimum=profile['\''minFormatScore'\''];previous=old.get('\''customFormatScore'\'')
if oldq not in weights or not isinstance(previous,int):raise ValueError('\''original quality/format score unavailable'\'')
selected=[]
for r in x['\''releases'\'']:
 try:
  release=r['\''release'\''] if app=='\''Sonarr'\'' else r
  decision=r['\''decision'\''] if app=='\''Sonarr'\'' else r
  parsed=r['\''parsedInfo'\''] if app=='\''Sonarr'\'' else r
  q=parsed['\''quality'\''];qid=q['\''quality'\'']['\''id'\''];score=r['\''customFormatScore'\'']
  if release.get('\''protocol'\'','\'''\'').lower()!='\''usenet'\'' or not isinstance(release.get('\''guid'\''),str) or not release['\''guid'\''] or not isinstance(release.get('\''indexerId'\''),int) or release['\''indexerId'\'']<=0:continue
  if not isinstance(release.get('\''title'\''),str) or not release['\''title'\''] or release.get('\''size'\'',0)<=0 or r.get('\''downloadAllowed'\'') is not True or decision.get('\''temporarilyRejected'\'') is not False:continue
  if qid not in weights or weights[qid]<weights[oldq] or not isinstance(score,int) or score<minimum:continue
  if weights[qid]==weights[oldq] and score<previous:continue
  revision=lambda z:(z.get('\''real'\'',0),z.get('\''version'\'',1),bool(z.get('\''isRepack'\'',False)))
  if qid==oldq and revision(q.get('\''revision'\'',{}))<revision(old['\''quality'\''].get('\''revision'\'',{})):continue
  if old.get('\''languages'\'') and sorted(v['\''id'\''] for v in r.get('\''languages'\'',[]))!=sorted(v['\''id'\''] for v in old['\''languages'\'']):continue
  if any(v.get('\''guid'\'')==release['\''guid'\''] or re.sub(r'\''[\s._-]+'\'', '\'' '\'', (v.get('\''title'\'') or '\'''\'').casefold()).strip()==re.sub(r'\''[\s._-]+'\'', '\'' '\'', release['\''title'\''].casefold()).strip() for v in j.get('\''failedReleases'\'',[])):continue
  if re.sub(r'\''[\s._-]+'\'', '\'' '\'', release['\''title'\''].casefold()).strip()==re.sub(r'\''[\s._-]+'\'', '\'' '\'', (old.get('\''sceneName'\'') or '\'''\'').casefold()).strip() or (r.get('\''history'\'') or {}).get('\''grabbed'\''):continue
  reasons=decision.get('\''rejections'\'')
  if not isinstance(reasons,list):continue
  if reasons or decision.get('\''approved'\'') is not True:continue
  if app=='\''Sonarr'\'':
   mapped=r['\''mappedEpisodeInfo'\'']
   if r.get('\''mappedSeriesId'\'')!=j['\''parentId'\''] or sorted(v['\''id'\''] for v in mapped)!=sorted(j['\''targets'\'']) or parsed.get('\''fullSeason'\'') is not False:continue
   expected={v['\''id'\'']:(v['\''seasonNumber'\''],v['\''episodeNumber'\'']) for v in j['\''targetDetails'\'']}
   if any(expected[v['\''id'\'']]!=(v['\''seasonNumber'\''],v['\''episodeNumber'\'']) for v in mapped):continue
   payload={'\''guid'\'':release['\''guid'\''],'\''indexerId'\'':release['\''indexerId'\''],'\''searchInfo'\'':{'\''episodeId'\'':j['\''targets'\''][0]}}
  else:
   if r.get('\''mappedMovieId'\'')!=j['\''parentId'\''] or r.get('\''movieRequested'\'') is not True:continue
   if old.get('\''edition'\'') and r.get('\''edition'\'')!=old['\''edition'\'']:continue
   payload={'\''guid'\'':release['\''guid'\''],'\''indexerId'\'':release['\''indexerId'\''],'\''movieId'\'':j['\''parentId'\'']}
  selected.append({'\''title'\'':release['\''title'\''],'\''guid'\'':release['\''guid'\''],'\''indexerId'\'':release['\''indexerId'\''],'\''size'\'':release['\''size'\''],'\''quality'\'':q,'\''score'\'':score,'\''rejections'\'':reasons,'\''payload'\'':payload,'\''rank'\'':r.get('\''releaseWeight'\'',1000000)})
 except (KeyError,TypeError,ValueError):continue
selected.sort(key=lambda v:v['\''rank'\''])
print(json.dumps(selected[0] if selected else None))
'
}
recovery_host_health_ready() {
    local receipt="${INTEGRITY_HOST_HEALTH_RECEIPT:-/run/host-health-receipt.json}" now boot
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id) || return 1
    [[ -f "$receipt" && ! -L "$receipt" ]] || return 1
    jq -e --arg boot "$boot" --argjson now "$now" '
      .schema==1 and .bootId==$boot and (.observedAt|type)=="number" and
      .observedAt<=$now+60 and .observedAt>=$now-900 and (.observations|type)=="array" and
      any(.observations[];.id=="memory" and .severity=="ok") and
      any(.observations[];.id=="mount:/mnt/user" and .severity=="ok") and
      any(.observations[];.id=="monitor:disk-state" and .severity=="ok") and
      any(.observations[];(.id|startswith("gpu:")) and .severity=="ok") and
      all(.observations[]; (.id|type)=="string" and (.severity|type)=="string") and
      all(.observations[]; ((.id|test("^(gpu:|memory|edac:|mce:|disk:|disk-state:|storage:|array:|btrfs:|zfs:|mount:|cpu:|monitor:disk-state)")) and
        (.severity=="critical" or ((.id|startswith("gpu:")) and .severity=="warning")))|not)' "$receipt" >/dev/null
}

recovery_plan() {
    recovery_host_health_ready || { RECOVERY_NOTE="Replacement held: fresh host storage/memory/GPU health evidence required; original retained";return 1; }
    local candidate="$1" output="$2" base="$TMP_DIR/native-base.json" owner="$TMP_DIR/native-owner.json" media="$TMP_DIR/native-original.json" profile="$TMP_DIR/native-profile.json" app parent file kind pid
    recovery_base_plan "$candidate" "$base" || return 1
    app=$(jq -r .app "$base");parent=$(jq -r .parentId "$base");file=$(jq -r .fileId "$base")
    kind=movie;[[ "$app" != Sonarr ]] || kind=series
    recovery_api GET "/$kind/$parent" "$owner" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
    jq -e --argjson parent "$parent" '.id==$parent and .monitored==true and (.qualityProfileId|type)=="number"' "$owner" >/dev/null || return 1
    recovery_tags_allow "$owner" || return 1
    if [[ "$app" == Radarr ]];then
        jq -e --argjson file "$file" '.hasFile==true and .movieFileId==$file' "$owner" >/dev/null || return 1
    else
        local target current="$TMP_DIR/native-current-target.json"
        while read -r target;do
            recovery_api GET "/episode/$target" "$current" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
            jq -e --argjson id "$target" --argjson parent "$parent" --argjson file "$file" '.id==$id and .seriesId==$parent and .monitored==true and .hasFile==true and .episodeFileId==$file' "$current" >/dev/null || return 1
        done < <(jq -r '.targets[]' "$base")
        jq -e --slurpfile owner "$owner" 'all(.[];.seasonNumber as $season|any($owner[0].seasons[];.seasonNumber==$season and .monitored==true))' "$TMP_DIR/recovery-linked.json" >/dev/null || return 1
    fi
    kind=moviefile;[[ "$app" != Sonarr ]] || kind=episodefile
    recovery_api GET "/$kind/$file" "$media" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
    jq -e --slurpfile job "$base" '.id==$job[0].fileId and .path==$job[0].apiPath and (.customFormatScore|type)=="number"' "$media" >/dev/null || return 1
    pid=$(jq -r .qualityProfileId "$owner")
    recovery_api GET "/qualityprofile/$pid" "$profile" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
    jq -e --argjson pid "$pid" '.id==$pid and (.items|type)=="array" and (.minFormatScore|type)=="number"' "$profile" >/dev/null || return 1
    jq --slurpfile owner "$owner" --slurpfile media "$media" --slurpfile profile "$profile" --slurpfile details "$TMP_DIR/recovery-linked.json" \
      '.workflow="arr-native" | .status="required" | .reason="Confirmed unchanged decoder failure; replacement required. Original remains in its library location and native monitoring is unchanged." |
       .externalId=(if .app=="Sonarr" then $owner[0].tvdbId else $owner[0].tmdbId end) | .profile=$profile[0] | .originalMedia=($media[0]|{id,path,quality,customFormatScore,languages,edition,sceneName}) |
       .targetDetails=(if .app=="Sonarr" then [$details[0][]|{id,seriesId,seasonNumber,episodeNumber}] else [] end) | .events=[]' "$base" >"$output" || return 1
    jq -e '.externalId>0' "$output" >/dev/null
}
# Bound complete pagination. Duplicate IDs or changing totals fail closed.
recovery_history() {
    local job="$1" output="$2" download="${3:-}" query page count total=-1 loaded=0 expected part="$TMP_DIR/history-page.json" rows="$TMP_DIR/history-rows.jsonl"
    if [[ -n "$download" ]];then query="downloadId=$download";elif [[ $(jq -r .app "$job") == Sonarr ]];then query="episodeId=$(jq -r '.targets[0]' "$job")";else query="movieIds=$(jq -r .parentId "$job")";fi
    : >"$rows"
    for ((page=1;page<=10;page++));do
        recovery_api GET "/history?page=$page&pageSize=200&sortKey=date&sortDirection=descending&$query" "$part" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
        jq -e '(.records|type)=="array" and (.totalRecords|type)=="number" and .totalRecords>=0 and all(.records[];(.id|type)=="number" and .id>0)' "$part" >/dev/null || return 1
        expected=$(jq .totalRecords "$part");count=$(jq '.records|length' "$part")
        ((expected<=2000 && (total<0 || expected==total))) || return 1;total=$expected
        jq -c '.records[]' "$part" >>"$rows" || return 1;loaded=$((loaded+count))
        ((loaded<total)) || break;((count>0)) || return 1
    done
    jq -s --argjson total "$total" 'unique_by(.id)|select(length==$total)|{totalRecords:$total,records:.}' "$rows" >"$output" || return 1
    jq -e --arg download "$download" '.totalRecords==(.records|length) and (if $download!="" then all(.records[];.downloadId==$download) else true end)' "$output" >/dev/null
}
recovery_correlate() {
    local id="$1" job="$2" history="$TMP_DIR/native-history.json" download selected="$TMP_DIR/native-grabs.json"
    recovery_history "$job" "$history" || return 1
    jq --slurpfile j "$job" '[.records[]|select(.eventType=="grabbed" and .sourceTitle==$j[0].selected.title and .data.guid==$j[0].selected.guid and
      (if $j[0].app=="Sonarr" then .seriesId==$j[0].parentId and .episodeId==$j[0].targets[0] else .movieId==$j[0].parentId end) and
      (.id as $id|($j[0].baselineGrabs|index($id))==null))|.downloadId]|unique' "$history" >"$selected" || return 1
    [[ $(jq length "$selected") == 1 ]] || return 1
    download=$(jq -r '.[0]' "$selected");[[ "$download" =~ ^[A-Za-z0-9_-]+$ ]] || return 1
    recovery_history "$job" "$history" "$download" || return 1
    jq -e --slurpfile j "$job" --arg download "$download" '[.records[]|select(.eventType=="grabbed")] as $g |
      ($g|length)>0 and all($g[];.downloadId==$download and .sourceTitle==$j[0].selected.title and .data.guid==$j[0].selected.guid and
      (if $j[0].app=="Sonarr" then .seriesId==$j[0].parentId else .movieId==$j[0].parentId end)) and
      (if $j[0].app=="Sonarr" then ([$g[].episodeId]|sort|unique)==($j[0].targets|sort) else true end)' "$history" >/dev/null || return 1
    recovery_update '.actions[$id].downloadId=$download | if (.actions[$id].attempts // []|length)>0 then .actions[$id].attempts[-1].downloadId=$download | .actions[$id].attempts[-1].outcome="grab_verified" else . end' --arg id "$id" --arg download "$download" || return 1
    recovery_set "$id" downloading 'Selected release correlated through exact native grab history and download ID; original retained while Arr downloads/imports. No repeated grab.'
}
recovery_followup() {
    local id="$1" job="$2" app parent target kind endpoint current file path added history="$TMP_DIR/native-import-history.json" refs="$TMP_DIR/native-current.json" rows="$TMP_DIR/native-paths.jsonl" valid=true
    app=$(jq -r .app "$job");parent=$(jq -r .parentId "$job")
    if [[ "$app" == Sonarr ]];then kind=episode;endpoint=episodefile;else kind=movie;endpoint=moviefile;fi
    local queue="$TMP_DIR/native-followup-queue.json" progress="$TMP_DIR/native-progress.json"
    recovery_api GET '/queue?page=1&pageSize=1000&includeUnknownSeriesItems=true&includeUnknownMovieItems=true' "$queue" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
    jq -e '(.records|type)=="array" and .totalRecords==(.records|length)' "$queue" >/dev/null || return 1
    jq --slurpfile j "$job" '[.records[]|select((.downloadId // ""|ascii_downcase)==($j[0].downloadId|ascii_downcase))|{status,trackedDownloadState,trackedDownloadStatus,sizeleft,statusMessages}]' "$queue" >"$progress" || return 1
    recovery_update 'if (.actions[$id].nativeQueue // []|map({status,trackedDownloadState,trackedDownloadStatus,sizeleft,statusMessages}))==($p[0]|map({status,trackedDownloadState,trackedDownloadStatus,sizeleft,statusMessages})) and $now-(.actions[$id].progressSavedAt // 0)<900 then . else .actions[$id].progressSavedAt=$now | .actions[$id].lastProgressAt=$now | .actions[$id].nativeQueue=$p[0] | .actions[$id].downloadCompletedAt=(if any($p[0][];.status=="completed") then (.actions[$id].downloadCompletedAt // $now) else .actions[$id].downloadCompletedAt end) end' --arg id "$id" --slurpfile p "$progress" --argjson now "$(date +%s)" || return 1
    recovery_history "$job" "$history" "$(jq -r .downloadId "$job")" || return 1
    if jq -e 'any(.records[];.eventType=="downloadFailed" or .eventType=="downloadIgnored")' "$history" >/dev/null;then
        if recovery_prepare_retry "$id" "$job" "$history";then return 0;fi
        recovery_set "$id" review 'Native download failed/ignored; automatic alternative was not authorized. Requires exact archive-failure evidence, unchanged monitored original and fewer than two attempts. Storage/manual/unknown failures stay protected; no blocklist or forced import.';return 0;fi
    local owner="$TMP_DIR/native-followup-owner.json" parent_kind=movie
    [[ "$app" != Sonarr ]] || parent_kind=series
    recovery_api GET "/$parent_kind/$parent" "$owner" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
    jq -e --slurpfile j "$job" '.id==$j[0].parentId and (if $j[0].app=="Sonarr" then .tvdbId else .tmdbId end)==$j[0].externalId' "$owner" >/dev/null || return 1
    if jq -e '.monitored==false' "$owner" >/dev/null;then
        if recovery_observe_external "$id" "$job";then return 0;fi
    fi
    : >"$rows"
    while read -r target;do
        recovery_api GET "/$kind/$target" "$refs" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
        jq -e --argjson target "$target" --argjson parent "$parent" --arg app "$app" '.id==$target and .hasFile==true and (if $app=="Sonarr" then .seriesId==$parent else .id==$parent end)' "$refs" >/dev/null || { valid=false;break; }
        file=$(jq -r --arg app "$app" 'if $app=="Sonarr" then .episodeFileId else .movieFileId end' "$refs")
        if [[ "$file" == "$(jq -r .fileId "$job")" ]] && jq -e '.monitored==false' "$refs" >/dev/null;then recovery_observe_external "$id" "$job";return $?;fi
        [[ "$file" =~ ^[1-9][0-9]*$ && "$file" != "$(jq -r .fileId "$job")" ]] || { valid=false;break; }
        recovery_api GET "/$endpoint/$file" "$refs" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
        jq -e --argjson file "$file" --argjson parent "$parent" --arg app "$app" '.id==$file and (if $app=="Sonarr" then .seriesId==$parent else .movieId==$parent end)' "$refs" >/dev/null || return 1
        path=$(integrity_native_relative "$app" "$(jq -r '.path // ""' "$refs")") || return 1;integrity_scope_allows "$path" || return 1
        added=$(date -d "$(jq -r '.dateAdded // ""' "$refs")" +%s 2>/dev/null) || return 1
        ((added>=$(jq -r .startedAt "$job"))) || return 1
        jq -e --slurpfile j "$job" --argjson file "$file" --argjson target "$target" --arg path "$root/$path" 'any(.records[];.eventType=="downloadFolderImported" and .downloadId==$j[0].downloadId and
          (.data.fileId|tonumber?)==$file and .data.importedPath==$path and (if $j[0].app=="Sonarr" then .seriesId==$j[0].parentId and .episodeId==$target else .movieId==$target end))' "$history" >/dev/null || return 1
        recovery_file_tool identity "$path" >"$TMP_DIR/native-current-identity.json" || return 1
        jq -e --slurpfile j "$job" '.[0:4]!=$j[0].identity[0:4]' "$TMP_DIR/native-current-identity.json" >/dev/null || return 1
        jq -cn --arg path "$path" --argjson file "$file" --argjson added "$added" --slurpfile identity "$TMP_DIR/native-current-identity.json" '{path:$path,fileId:$file,identity:$identity[0],importedAt:$added}' >>"$rows"
    done < <(jq -r '.targets[]' "$job")
    if [[ "$valid" != true ]];then
        local completed progress_at batch_deadline
        completed=$(jq -r --arg id "$id" '.actions[$id].downloadCompletedAt // 0' "$RECOVERY_FILE")
        progress_at=$(jq -r --arg id "$id" '.actions[$id].lastProgressAt // .actions[$id].grabSentAt // .actions[$id].startedAt' "$RECOVERY_FILE")
        # Native maximum admission gap plus two hours of import grace, anchored
        # to completion (never to the moving poll time). Unknown timing does not
        # authorise another download, forced import or a fabricated deadline.
        local schedule="${MEDIA_SCHEDULE_RECEIPT:-/mnt/vault/cloud/logs/script/media_health_monitor/receipts/schedule-policy.json}" gap
        batch_deadline=0
        if [[ -f "$schedule" && ! -L "$schedule" ]] && jq -e --argjson now "$(date +%s)" '.valid==true and .observedAt>=$now-1200 and (.maxGapMinutes|type)=="number"' "$schedule" >/dev/null;then
            gap=$(jq -r .maxGapMinutes "$schedule");batch_deadline=$((completed+gap*60+7200))
        fi
        if ((completed>0 && batch_deadline>0 && $(date +%s)>batch_deadline));then
            recovery_set "$id" review 'Replacement completed but import is still unverified after the native admission allowance plus two-hour grace. Payload/original retained; inspect exact native import reasons.'
        elif ((completed==0 && $(date +%s)-progress_at>43200));then
            recovery_set "$id" review 'Replacement download has no observed native progress for twelve hours. No additional grab or destructive action was taken.'
        fi
        if (( $(date +%s)-$(jq -r .startedAt "$job")>RECOVERY_WAIT_DAYS*86400 ));then recovery_set "$id" review 'Replacement not imported by the recovery deadline. No original was moved/deleted by this script; inspect the exact native download/import outcome.';fi
        if jq -e 'any(.[];.trackedDownloadStatus=="warning" or .trackedDownloadStatus=="error")' "$progress" >/dev/null;then
            recovery_set "$id" review "Native replacement queue needs attention: $(jq -c '[.[].statusMessages[]?.messages[]?]|unique' "$progress" | head -c 1000). No forced import or extra grab."
        fi
        return 0
    fi
    recovery_update '.actions[$id].replacementPaths=[$rows[].path] | .actions[$id].replacementFiles=$rows | .actions[$id].importedAt=([$rows[].importedAt]|min)' --arg id "$id" --slurpfile rows "$rows" || return 1
    if recovery_rebase_bad_import "$id" "$job" "$rows";then return 0;fi
    recovery_retention "$id" "$job" || return 1
    if jq -e --slurpfile rows "$rows" --slurpfile j "$job" 'all($rows[];. as $r|$r.path as $p| .identity as $i|
       $state[0].files[$p] as $f|$f!=null and $f.identity==$i and $f.issue==null and $f.auditIssue==null and $f.verificationPolicy==2 and $f.coverage=="all_planned_segments_decoded" and ($f.verifiedAt // 0)>=$j[0].startedAt)' \
       --slurpfile state "$TMP_DIR/state.json" -n >/dev/null;then
        recovery_update '.actions[$id].replacementVerifiedAt=$now | .actions[$id].resolutionSource="native" | .actions[$id].lastError=null' --arg id "$id" --argjson now "$(date +%s)" || return 1
        recovery_set "$id" recovered 'Replacement completed: exact native download/import/file IDs and current filesystem version passed all-stream decode ranges and required software checks. Arr performed replacement and owns original recycling; script performed no media move/delete.'
    else
        recovery_update '.actions[$id].importedAt=(.actions[$id].importedAt // $now)' --arg id "$id" --argjson now "$(date +%s)" || return 1
        recovery_set "$id" verifying 'Arr imported the exact replacement. Priority resumable integrity verification pending; original recycling is owned by Arr. Native bin retention continues during verification.'
    fi
}
# Selected-release capacity includes packed/unpacked download space plus an
# import copy. Shared filesystem budgets are combined instead of double-counted.
recovery_capacity_ready() {
    local bytes="$1" selected="${2:-false}" path device available need library_device="" reserve=$((10*1024*1024*1024))
    local -a paths=("$MEDIA_HOST_ROOT")
    local -A required=() free=()
    [[ "$bytes" =~ ^[1-9][0-9]*$ ]] || return 1
    [[ "$selected" != true ]] || paths+=("${RECOVERY_DOWNLOAD_ROOTS[@]}")
    for path in "${paths[@]}";do
        [[ "$path" == "$MEDIA_HOST_ROOT" || "$path" == "$MEDIA_HOST_ROOT/"* ]] && [[ -d "$path" && ! -L "$path" ]] || return 1
        device=$(stat -c %d -- "$path") || return 1
        available=$(df -PB1 -- "$path"|awk 'NR==2 {print $4}') || return 1
        [[ "$available" =~ ^[0-9]+$ ]] || return 1
        need=$bytes;[[ "$path" == "$MEDIA_HOST_ROOT" ]] || need=$((bytes*2))
        if [[ "$path" == "$MEDIA_HOST_ROOT" ]];then library_device=$device
        elif ((need>${required[$device]:-0}));then required[$device]=$need;fi
        if [[ -z "${free[$device]+set}" ]] || ((available<free[$device]));then free[$device]=$available;fi
    done
    required[$library_device]=$(( ${required[$library_device]:-0}+bytes ))
    for device in "${!required[@]}";do
        # Ten percent allows for native size estimates/filesystem overhead.
        ((free[$device]>=required[$device]+required[$device]/10+reserve)) || return 1
    done
}
# An imported replacement can itself be defective. Rebase only after fresh,
# independent software confirmation and exact native ownership; never delete it.
recovery_rebase_bad_import() {
    local id="$1" job="$2" rows="$3" candidate="$TMP_DIR/bad-import-candidate.json" fresh="$TMP_DIR/bad-import-plan.json" now
    jq -e --argjson max "$RECOVERY_MAX_ATTEMPTS" '(.attempts // []|length)<$max' "$job" >/dev/null || return 1
    # Multi-file episodes must not be split into ambiguous second recovery jobs.
    jq -e 'length==1' "$rows" >/dev/null || return 1
    now=$(date +%s)
    jq -n --slurpfile rows "$rows" --slurpfile state "$TMP_DIR/state.json" --argjson cutoff "$((now-48*3600))" "$(integrity_corruption_jq)"'
      $rows[0][0] as $r|$state[0].files[$r.path] as $f|
      select($f.identity==$r.identity and ($f|integrity_corruption) and $f.issue.lastSeen>=$cutoff)|
      {key:$r.path,value:$f}' >"$candidate" || return 1
    [[ -s "$candidate" ]] || return 1
    recovery_plan "$candidate" "$fresh" || return 1
    jq -e --slurpfile rows "$rows" --slurpfile old "$job" 'select(.fileId==$rows[0][0].fileId and .identity==$rows[0][0].identity)|{app,parentId,targets,externalId,profile}==($old[0]|{app,parentId,targets,externalId,profile})' "$fresh" >/dev/null || return 1
    recovery_update '.actions[$id] as $old |
      .actions[$id]=($new[0]+{attempts:$old.attempts,
       failedReleases:(($old.failedReleases // [])+[{guid:$old.selected.guid,title:$old.selected.title}]),
       priorVersions:((($old.priorVersions // [])+[{fileId:$old.fileId,identity:$old.identity,path:$old.path,selected:$old.selected,downloadId:$old.downloadId}])|.[-2:]),
       events:$old.events,retryAt:$retry,status:"retry_wait",selected:null,downloadId:null,selectionAt:0})' --arg id "$id" --slurpfile new "$fresh" --argjson retry "$((now+RECOVERY_RETRY_SECONDS))" || return 1
    recovery_set "$id" retry_wait 'Imported replacement independently failed two controlled confirmation runs. Exact current ownership/profile reconfirmed; one alternative may be selected after the four-hour cooldown. Failed release excluded; current library media retained for Arr-native replacement.'
}

recovery_retention() {
    local id="$1" job="$2" cfg="$TMP_DIR/native-retention.json" endpoint=/config/mediamanagement now days imported deadline attention
    now=$(date +%s)
    if (( now-$(jq -r '.binPolicyCheckedAt // 0' "$job")>=43200 ));then
        [[ "$RECOVERY_ROOT" != */v5 ]] || endpoint=/settings/mediamanagement
        recovery_api GET "$endpoint" "$cfg" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
        jq -e '(.recycleBin|type)=="string" and (.recycleBin|startswith("/")) and (.recycleBinCleanupDays|type)=="number" and .recycleBinCleanupDays>=0 and .recycleBinCleanupDays==(.recycleBinCleanupDays|floor)' "$cfg" >/dev/null || return 1
        recovery_update '.actions[$id].binRetentionDays=$c[0].recycleBinCleanupDays | .actions[$id].binPolicyCheckedAt=$now' --arg id "$id" --slurpfile c "$cfg" --argjson now "$now" || return 1
    fi
    days=$(jq -r --arg id "$id" '.actions[$id].binRetentionDays // 0' "$RECOVERY_FILE")
    imported=$(jq -r --arg id "$id" '.actions[$id].importedAt // 0' "$RECOVERY_FILE")
    if ((imported>0 && days>0));then
        deadline=$((imported+days*86400));attention=$((deadline-(days*86400/2<43200 ? days*86400/2 : 43200)))
    else deadline=0;attention=$(( (imported>0 ? imported : now)+86400 ));fi
    local goal=$(( (imported>0 ? imported : now)+21600 ))
    ((deadline==0 || goal<deadline)) || goal=$((imported+(deadline-imported)/4))
    attention=$goal
    recovery_update '.actions[$id].verificationTargetAt=$goal | .actions[$id].verificationDeadlineAt=$deadline | .actions[$id].verificationAttentionAt=$attention' --argjson goal "$goal" --arg id "$id" --argjson deadline "$deadline" --argjson attention "$attention"
}
# Read current native/physical identities independently of the selected download.
# Full audit proof can close externally fixed media without claiming our grab
# caused the fix. Native unmonitoring cancels only while the original still exists.
recovery_observe_external() {
    local id="$1" job="$2" refs="$TMP_DIR/external-target.json" owner="$TMP_DIR/external-owner.json" rows="$TMP_DIR/external-rows.jsonl" app parent kind endpoint parent_kind target file path added old_same=true monitored=true all_verified=true
    app=$(jq -r .app "$job");parent=$(jq -r .parentId "$job")
    if [[ "$app" == Sonarr ]];then kind=episode;endpoint=episodefile;parent_kind=series;else kind=movie;endpoint=moviefile;parent_kind=movie;fi
    recovery_api GET "/$parent_kind/$parent" "$owner" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
    jq -e --slurpfile j "$job" '.id==$j[0].parentId and (if $j[0].app=="Sonarr" then .tvdbId else .tmdbId end)==$j[0].externalId' "$owner" >/dev/null || return 1
    jq -e '.monitored==true' "$owner" >/dev/null || monitored=false
    : >"$rows"
    while read -r target;do
        recovery_api GET "/$kind/$target" "$refs" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
        jq -e --argjson target "$target" --argjson parent "$parent" --arg app "$app" '.id==$target and .hasFile==true and (if $app=="Sonarr" then .seriesId==$parent else .id==$parent end)' "$refs" >/dev/null || return 1
        jq -e '.monitored==true' "$refs" >/dev/null || monitored=false
        file=$(jq -r --arg app "$app" 'if $app=="Sonarr" then .episodeFileId else .movieFileId end' "$refs")
        [[ "$file" =~ ^[1-9][0-9]*$ ]] || return 1
        recovery_api GET "/$endpoint/$file" "$refs" && [[ "$RECOVERY_HTTP" == 200 ]] || return 1
        jq -e --argjson file "$file" --argjson parent "$parent" --arg app "$app" '.id==$file and (if $app=="Sonarr" then .seriesId==$parent else .movieId==$parent end)' "$refs" >/dev/null || return 1
        path=$(integrity_native_relative "$app" "$(jq -r '.path // ""' "$refs")") || return 1;integrity_scope_allows "$path" || return 1
        added=$(date -d "$(jq -r '.dateAdded // ""' "$refs")" +%s 2>/dev/null) || added=0
        recovery_file_tool identity "$path" >"$TMP_DIR/external-identity.json" || return 1
        jq -cn --arg path "$path" --argjson file "$file" --argjson added "$added" --slurpfile i "$TMP_DIR/external-identity.json" '{path:$path,fileId:$file,identity:$i[0],importedAt:$added}' >>"$rows"
        [[ "$file" == "$(jq -r .fileId "$job")" ]] && jq -e --slurpfile j "$job" '.==$j[0].identity' "$TMP_DIR/external-identity.json" >/dev/null || old_same=false
        jq -e --arg path "$path" --slurpfile i "$TMP_DIR/external-identity.json" --slurpfile j "$job" '.files[$path] as $f|$f.identity==$i[0] and $f.issue==null and $f.auditIssue==null and $f.verificationPolicy==2 and $f.coverage=="all_planned_segments_decoded" and ($f.verifiedAt // 0)>=$j[0].startedAt and $f.coverage=="all_planned_segments_decoded"' "$TMP_DIR/state.json" >/dev/null || all_verified=false
    done < <(jq -r '.targets[]' "$job")
    if [[ "$old_same" == true && "$monitored" == false ]];then
        recovery_set "$id" cancelled 'Recovery cancelled: native monitoring is now off while the exact original remains present. Monitoring/user intent preserved; no replacement or deletion performed.';return $?
    fi
    if [[ "$all_verified" == true ]];then
        recovery_update '.actions[$id].replacementFiles=$rows | .actions[$id].replacementPaths=[$rows[].path] | .actions[$id].replacementVerifiedAt=$now | .actions[$id].resolutionSource="external" | .actions[$id].lastError=null' --arg id "$id" --slurpfile rows "$rows" --argjson now "$(date +%s)" || return 1
        if [[ "$old_same" == true ]];then recovery_set "$id" resolved 'Recovery no longer required: the unchanged current original completed all planned decode ranges successfully. No replacement attributed to this script.'
        else recovery_set "$id" recovered 'External recovery verified: exact current Arr/external IDs and physical replacement completed all planned decode ranges. Recovery guards released; replacement was not attributed to this script.';fi
        return $?
    fi
    if [[ "$old_same" == true ]];then
        if jq -e --slurpfile rows "$rows" 'all($rows[];.path as $p|$state[0].files[$p].issue==null)' --slurpfile state "$TMP_DIR/state.json" -n >/dev/null;then
            recovery_update '.actions[$id].replacementFiles=$rows | .actions[$id].replacementPaths=[$rows[].path] | .actions[$id].resolutionSource="recheck"' --arg id "$id" --slurpfile rows "$rows" || return 1
            recovery_set "$id" verifying 'Original warning cleared on focused rechecks; a complete current-file decode cycle is still required. No replacement attributed or media changed.';return $?
        fi
        return 1
    fi
    recovery_update '.actions[$id].replacementFiles=$rows | .actions[$id].replacementPaths=[$rows[].path] | .actions[$id].resolutionSource="external" | .actions[$id].importedAt=([$rows[].importedAt|select(.>0)]|min // $now)' --arg id "$id" --slurpfile rows "$rows" --argjson now "$(date +%s)" || return 1
    recovery_retention "$id" "$job" || return 1
    recovery_set "$id" verifying 'External/current replacement detected by exact Arr and physical identities. Attribution is unproven; priority full verification pending. No download replay or monitoring override.'
}
# An alternative is permitted only for an exact, proven native archive/download
# failure, with unchanged monitored original, cooldown, fresh evidence and budgets.
recovery_prepare_retry() {
    local id="$1" job="$2" history="$3" message original="$TMP_DIR/retry-original.json" candidate="$TMP_DIR/retry-candidate.json" now
    now=$(date +%s)
    jq -e --slurpfile j "$job" '[.records[]|select(.eventType=="downloadFailed")] as $fail|($fail|length)>0 and all(.records[];.eventType!="downloadIgnored" and .eventType!="downloadFolderImported") and
      all($fail[];.downloadId==$j[0].downloadId and (if $j[0].app=="Sonarr" then .seriesId==$j[0].parentId and (.episodeId as $e|$j[0].targets|index($e))!=null else .movieId==$j[0].parentId end)) and
      (if $j[0].app=="Sonarr" then ([$fail[].episodeId]|sort|unique)==($j[0].targets|sort) else true end)' "$history" >/dev/null || return 1
    message=$(jq -r '[.records[]|select(.eventType=="downloadFailed")|.data.message // ""]|join("; ")' "$history")
    [[ "$message" =~ [Cc][Rr][Cc]|[Cc]hecksum|[Uu]npack|[Rr]epair|[Mm]issing\ articles|[Ee]ncrypted|[Pp]assword|[Dd]amaged\ archive ]] || return 1
    grep -Eiq 'permission|denied|space|disk|I/O|input/output|manually|ignored|cancel' <<<"$message" && return 1
    jq -e --argjson limit "$RECOVERY_MAX_ATTEMPTS" '(.attempts // []|length)<$limit and .selected.guid!=null' "$job" >/dev/null || return 1
    jq '{key:.path,value:{identity,issue:.finding}}' "$job" >"$candidate"
    recovery_plan "$candidate" "$original" || return 1
    jq -e --slurpfile j "$job" '{identity,fileId,parentId,targets,externalId,profile}==($j[0]|{identity,fileId,parentId,targets,externalId,profile})' "$original" >/dev/null || return 1
    recovery_update '.actions[$id].attempts=(if (.actions[$id].attempts // []|length)==0 then [{at:.actions[$id].grabSentAt,guid:.actions[$id].selected.guid,title:.actions[$id].selected.title,downloadId:.actions[$id].downloadId}] else .actions[$id].attempts end) | .actions[$id].attempts[-1].outcome="native_download_failed" | .actions[$id].failedReleases=((.actions[$id].failedReleases // [])+[{guid:.actions[$id].selected.guid,title:.actions[$id].selected.title}]) |
      .actions[$id].retryAt=$retry | .actions[$id].selected=null | .actions[$id].downloadId=null | .actions[$id].selectionAt=0' --arg id "$id" --argjson retry "$((now+RECOVERY_RETRY_SECONDS))" || return 1
    recovery_set "$id" retry_wait "Verified native download failure: ${message:0:500}. Original unchanged; one alternative may be selected after the four-hour cooldown, fresh evidence and shared budgets. Failed release excluded."
}

# Fair, deadline-aware targeted work. Three replacement slots plus one stale
# evidence slot when needed; timestamps come from actual decoder work, not polls.
recovery_schedule() {
    jq -n --slurpfile j "$RECOVERY_FILE" --slurpfile state "$TMP_DIR/state.json" --argjson now "$(date +%s)" --argjson delay "$CONFIRMATION_DELAY_SECONDS" '
      [$j[0].actions|to_entries[]|select(.value.status=="verifying")|. as $job|
       .value.replacementPaths[]? as $path|{path:$path,deadline:($job.value.verificationTargetAt // $job.value.verificationDeadlineAt // 0),attempt:($state[0].files[$path].lastAttemptAt // 0)}]|
      unique_by(.path)|sort_by((if .deadline>0 then .deadline else 9999999999 end),.attempt) as $replacements |
      [$state[0].files|to_entries[]|select(.value.issue.kind=="decode_error" and .value.issue.identity==.value.identity and
        (.value.issue.lastSeen // 0)<=$now-$delay and
        ((.value.issue.confirmedRuns // 0)<2 or (.value.issue.lastSeen // 0)<$now-86400))|
        {path:.key,attempt:(.value.lastAttemptAt // 0),range:.value.issue.failedRange}]|sort_by(.attempt) as $evidence |
      {recheckAfter:([$j[0].actions[]|select(.status=="verifying" and .resolutionSource=="recheck")|. as $job|.replacementPaths[]?|{key:.,value:$job.startedAt}]|from_entries),
       evidencePaths:[$evidence[:4][].path],confirmationRanges:([$evidence[:4][]|{key:.path,value:.range}]|from_entries),
       witnessOffsets:([$j[0].actions[]|select(.status=="verifying")|. as $job|.replacementPaths[]?|{key:.,value:[($job.finding.failedRange.start // $job.finding.offset // 0)]}]|from_entries),
       priorityDeadlines:([$replacements[]|{key:.path,value:.deadline}]|from_entries),
       paths:([$replacements[:8][].path]+[$evidence[:4][].path]|unique)}' >"$TMP_DIR/recovery-schedule.json" || return 1
    local scope;scope=$(printf '%s\n' "${LIBRARY_SUBDIRS[@]}"|jq -Rsc 'split("\n")|map(select(length>0))')
    jq --argjson scope "$scope" '.paths|=map(. as $p|select(any($scope[];. as $s|$p|startswith($s+"/"))))|.evidencePaths|=map(. as $p|select(any($scope[];. as $s|$p|startswith($s+"/"))))' "$TMP_DIR/recovery-schedule.json" >"$TMP_DIR/recovery-schedule.next" && mv "$TMP_DIR/recovery-schedule.next" "$TMP_DIR/recovery-schedule.json"
}

# Requests may prioritize a read-only decode. They are neither a fault report
# nor evidence for Arr replacement. Match the current file before admission.
formula1_audit_requests() {
    local queue="${FORMULA1_AUDIT_REQUEST_DIR:-}" request key value media identity requested relative file now recorded
    local count=0
    [[ -n "$queue" && -d "$queue" && ! -L "$queue" ]] || { printf '{}\n'; return 0; }
    now=$(date +%s)
    for request in "$queue"/*.request; do
        [[ -f "$request" && ! -L "$request" ]] || continue
        [[ $(stat -c %s -- "$request") -le 4096 ]] || continue
        media="" identity="" requested=""
        while IFS='=' read -r key value; do
            case "$key" in media) media="$value";; identity) identity="$value";; requested) requested="$value";; esac
        done < "$request"
        [[ "$media" == /data/formula1/* && ! "$media" =~ [[:cntrl:]] && "$requested" =~ ^[0-9]{10}$ ]] || continue
        (( requested <= now && requested >= now-2592000 )) || continue
        relative="${media#/data/}"
        integrity_scope_allows "$relative" || continue
        file="$MEDIA_HOST_ROOT/$relative"
        [[ -f "$file" && ! -L "$file" && $(realpath -e -- "$file") == "$file" ]] || continue
        [[ -n "$identity" && $(TZ=UTC stat -c '%i:%s:%y:%z' -- "$file") == "$identity" ]] || continue
        recorded=$(jq -r --arg path "$relative" '.files[$path].verifiedAt // 0 | floor' "$TMP_DIR/state.json") || continue
        (( recorded < requested )) || continue
        jq -cn --arg path "$relative" --argjson time "$requested" '{key:$path,value:$time}'
        count=$((count+1))
        (( count < 12 )) || break
    done | jq -s 'from_entries'
}

recovery_resume() (
    if [[ "${ARR_MUTATION_COORDINATION_ACTIVE:-false}" != true ]];then recovery_resume_core "$@";return $?;fi
    local coordinated_app fd
    coordinated_app=$(jq -r --arg id "$1" '.actions[$id].app' "$RECOVERY_FILE") || return 1
    case "$coordinated_app" in Sonarr|Radarr) ;;*) return 1;;esac
    exec {fd}>"${ARR_MUTATION_LOCK_DIR:-/run}/arr-mutations-$coordinated_app.lock" || return 1
    flock -n "$fd" || { printf '%s recovery deferred: another coordinated script owns Arr changes\n' "$coordinated_app" >&2;return 0; }
    recovery_resume_core "$@"
)

recovery_admission_ready() {
    if [[ -f "$TMP_DIR/state.json" ]] && jq -e 'has("replacementCircuit") and ((.replacementCircuit|type)!="object" or (.replacementCircuit.active|type)!="boolean" or .replacementCircuit.active==true)' "$TMP_DIR/state.json" >/dev/null;then
        RECOVERY_NOTE='New replacements paused: matching decoder failures after a toolchain change. Existing replacements continue verification; original media retained.'
        return 1
    fi
    jq -e --argjson now "$(date +%s)" --argjson active "$RECOVERY_MAX_ACTIVE" --argjson daily "$RECOVERY_MAX_NEW_PER_DAY" '
      ([.actions[]|select(.status=="grab_intent" or .status=="downloading" or .status=="imported" or .status=="verifying" or (.status=="review" and (.downloadId // "")!=""))]|length)<$active and
      ([.actions[]|if (.attempts // []|length)>0 then .attempts[]|select(.at>=$now-86400) else select((.grabSentAt // 0)>=$now-86400) end]|length)<$daily and
      all(.actions[]; .status!="verifying" or (.verificationTargetAt // ($now+1))>$now)' "$RECOVERY_FILE" >/dev/null
}
recovery_resume_core() {
    local id="$1" job="$TMP_DIR/native-job.json" status response="$TMP_DIR/native-response.json" query selected="$TMP_DIR/native-selected.json" fresh="$TMP_DIR/native-fresh.json" candidate="$TMP_DIR/native-candidate.json" history="$TMP_DIR/native-baseline.json" ready
    jq --arg id "$id" '.actions[$id]' "$RECOVERY_FILE" >"$job" || return 1
    if ! integrity_scope_allows "$(jq -r .path "$job")";then
        recovery_update '.actions[$id].scopeHold=true | .actions[$id].scopeHoldReason="Current verified library scope excludes this path; no native action or recovery is inferred"' --arg id "$id" || return 1
        return 0
    fi
    recovery_update 'if .actions[$id].scopeHold==true then .actions[$id]|=del(.scopeHold,.scopeHoldReason) else . end' --arg id "$id" || return 1
    status=$(jq -r .status "$job");[[ "$status" != recovered && "$status" != cancelled && "$status" != resolved ]] || return 0
    recovery_connection "$(jq -r .app "$job")" || return 1
    if [[ "$status" == grab_intent || "$status" == review ]] && jq -e '.selected!=null and .grabSentAt>0 and (.downloadId // "")==""' "$job" >/dev/null;then
        recovery_correlate "$id" "$job" || { if recovery_observe_external "$id" "$job";then return 0;fi;recovery_set "$id" review 'Grab outcome uncertain: exact native download identity not established. Request not replayed; original remains in place.';return 0; }
        jq --arg id "$id" '.actions[$id]' "$RECOVERY_FILE" >"$job";status=downloading
    fi
    if [[ $(jq -r '.resolutionSource // ""' "$job") == recheck ]] && recovery_observe_external "$id" "$job";then return 0;fi
    if jq -e '(.downloadId // "")!=""' "$job" >/dev/null;then
        if recovery_followup "$id" "$job";then return 0;fi
        recovery_api_diagnostic "$id" 'Native download/import correlation unavailable; checking exact current media without attributing the replacement' || return 1
        recovery_observe_external "$id" "$job";return $?
    fi
    if recovery_observe_external "$id" "$job";then return 0;fi
    [[ "$status" != retry_wait ]] || (( $(date +%s)>=$(jq -r '.retryAt // 0' "$job") )) || return 0
    [[ "$status" == required || "$status" == selected || "$status" == blocked || "$status" == retry_wait ]] || return 0
    [[ "$RECOVERY_ALLOW_GRAB" == true ]] && recovery_new_window_open || return 0
    jq -e --slurpfile j "$job" --argjson cutoff "$(( $(date +%s)-48*3600 ))" "$(integrity_corruption_jq)"'
      .files[$j[0].path] as $f | $f.identity==$j[0].identity and ($f|integrity_corruption) and $f.issue.lastSeen>=$cutoff' "$TMP_DIR/state.json" >/dev/null || { recovery_set "$id" blocked 'Fresh matching normal CPU/GPU primary-video proof required, without a clean-decoder veto or unresolved audit limitation; original retained';return 0; }

    local last
    last=$(jq -r '.selectionAt // 0' "$job");(( $(date +%s)-last>=RECOVERY_RETRY_SECONDS )) || return 0
    jq '{key:.path,value:{identity,issue:.finding}}' "$job" >"$candidate"
    recovery_plan "$candidate" "$fresh" || { recovery_set "$id" blocked 'Original ownership/identity/monitoring/profile/health no longer qualifies. Original unchanged; no grab.';return 0; }
    jq -e --slurpfile j "$job" '{app,parentId,fileId,identity,targets,externalId,profile}==($j[0]|{app,parentId,fileId,identity,targets,externalId,profile})' "$fresh" >/dev/null || { recovery_set "$id" blocked 'Profile or exact original identity changed; no grab. Reconfirm evidence under current rules.';return 0; }
    query="movieId=$(jq -r .parentId "$job")";[[ $(jq -r .app "$job") != Sonarr ]] || query="episodeId=$(jq -r '.targets[0]' "$job")"
    recovery_update '.actions[$id].selectionAt=$now' --arg id "$id" --argjson now "$(date +%s)" || return 1
    recovery_api GET "/release?$query" "$response" && [[ "$RECOVERY_HTTP" == 200 ]] && jq -e 'type=="array"' "$response" >/dev/null || { recovery_set "$id" blocked 'Native interactive release search unavailable; original retained; selection retries in later verified native admission windows.';return 0; }
    jq -n --slurpfile job "$job" --slurpfile releases "$response" '{job:$job[0],releases:$releases[0]}' | recovery_select_release >"$selected" || return 1
    jq -e 'type=="object"' "$selected" >/dev/null || { recovery_set "$id" blocked 'No native-approved, automatically importable alternative satisfies profile/language/identity safeguards; equivalent-quality repair needs a separate approved import exception. Original retained; no fallback deletion or forced import.';return 0; }
    recovery_capacity_ready "$(jq -r .size "$selected")" true || { recovery_set "$id" blocked 'Selected replacement exceeds download/destination filesystem budget or a configured download mount is unavailable. Original retained; no grab.';return 0; }
    recovery_retention "$id" "$job" || { recovery_api_diagnostic "$id" 'Native recycling retention could not be validated';return 1; }
    recovery_update '.actions[$id].selected=$selected[0]' --arg id "$id" --slurpfile selected "$selected" || return 1
    recovery_set "$id" selected 'Native-approved importable alternative selected; no rejection or profile/identity rule is bypassed.' || return 1
    # Search may take time. Re-read quiet native state and exact original again
    # before the sole mutation. No app-wide configuration/monitoring override.
    recovery_runtime_matches && recovery_new_window_open && workload_guard && recovery_plan "$candidate" "$fresh" || return 0
    jq -e --slurpfile j "$job" '{parentId,fileId,identity,targets,externalId,profile}==($j[0]|{parentId,fileId,identity,targets,externalId,profile})' "$fresh" >/dev/null || return 1
    ((RECOVERY_NEW_GRABS<RECOVERY_MAX_NEW_PER_RUN)) && recovery_admission_ready || { recovery_set "$id" blocked 'Recovery admission held: active jobs, rolling daily budget or overdue verification; original retained';return 0; }
    jq -e --argjson cutoff "$(( $(date +%s)-7*86400 ))" --argjson limit "$RECOVERY_MAX_NEW_PER_WEEK" '[.actions[]|if (.attempts // []|length)>0 then .attempts[]|select(.at>=$cutoff) else select((.grabSentAt // 0)>=$cutoff) end]|length<$limit' "$RECOVERY_FILE" >/dev/null || return 0
    recovery_history "$job" "$history" || return 1
    usr_ops_arr_reserve "integrity:$id:$(jq -r '.attempts // []|length' "$job")" "$(jq -r '.app' "$job")" "$(jq -r '.targets[0]' "$job")" || { RECOVERY_NOTE='Shared media action budget reached or unavailable; replacement deferred; original retained';return 0; }
    recovery_update '.actions[$id].baselineGrabs=[$h[0].records[]|select(.eventType=="grabbed")|.id] | .actions[$id].grabSentAt=$now | .actions[$id].attempts=((.actions[$id].attempts // [])+[{at:$now,guid:.actions[$id].selected.guid,title:.actions[$id].selected.title,indexerId:.actions[$id].selected.indexerId,outcome:"intent"}])' --arg id "$id" --argjson now "$(date +%s)" --slurpfile h "$history" || return 1
    RECOVERY_NEW_GRABS=$((RECOVERY_NEW_GRABS+1))
    recovery_set "$id" grab_intent 'Release grab intent saved before one POST /release. Original remains in library; uncertain outcomes will not be replayed.' || return 1
    jq '.payload' "$selected" >"$TMP_DIR/native-grab-payload.json"
    local dispatch_rc=0
    if recovery_window_open;then
        recovery_api POST /release "$response" "$TMP_DIR/native-grab-payload.json" || dispatch_rc=$?
    else dispatch_rc=75;fi
    if ((dispatch_rc==75));then
        usr_ops_arr_release_undispatched "integrity:$id:$(jq -r '.attempts // []|length' "$job")" || true
        RECOVERY_NEW_GRABS=$((RECOVERY_NEW_GRABS-1))
        recovery_update '.actions[$id].grabSentAt=null|(.actions[$id].attempts|=.[0:-1])|.actions[$id].selectionAt=0|.actions[$id].selected=null' --arg id "$id" || return 1
        recovery_set "$id" blocked 'Application contract/version or action window changed before dispatch; no release request sent. Fresh proof will reevaluate the replacement in an approved window.'
        return $?
    fi
    jq --arg id "$id" '.actions[$id]' "$RECOVERY_FILE" >"$job"
    recovery_correlate "$id" "$job" || recovery_set "$id" review 'Grab sent once; exact native download identity not yet established. No replay; follow-up reads history before further action.'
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

# BEGIN INTEGRITY IMPORT PRIORITY
# Import receipts enqueue read-only sampling, never Arr mutation authority.
# Native file/parent/target IDs and path are re-read before dispatch admission.
integrity_import_refresh() {
    local receipts="${INTEGRITY_IMPORT_RECEIPTS:-/mnt/vault/cloud/logs/script/media_health_monitor/receipts/import-receipts.json}"
    local queue="$STATE_DIR/state/import-priority.json" rows="$TMP_DIR/import-candidates.json" prior="$TMP_DIR/import-prior.json"
    local now deadline saved_deadline="$RECOVERY_DEADLINE" row app parent target file imported key relative native kind checked=0 fd
    [[ -f "$receipts" && ! -L "$receipts" && $(stat -c %s "$receipts") -le 8388608 && ! -L "$queue" ]] || return 0
    now=$(date +%s);deadline=$((now+8));RECOVERY_DEADLINE=$deadline
    if [[ -e "$queue" ]];then
      (( $(stat -c %s "$queue")<=8388608 )) || { RECOVERY_DEADLINE=$saved_deadline;return 1; }
      jq -e '.schema==1 and (.requests|type)=="object"' "$queue" >/dev/null || { RECOVERY_DEADLINE=$saved_deadline;return 1; }
      cp "$queue" "$prior" || return 1
    else printf '{"schema":1,"requests":{}}\n' >"$prior";fi
    jq '[.files[]|select((.sample.verifiedAt // 0)>0 and (.importSource.fileId // 0)>0 and (.importSampleVerifiedAt // 0)>=(.importSource.importedAt // 1))|{key:(.importSource.app+":"+(.importSource.fileId|tostring)),value:true}]|from_entries' "$TMP_DIR/state.json" >"$TMP_DIR/import-completed.json" || return 1
    jq -n --argjson owners "$INTEGRITY_LIBRARY_OWNERS" --slurpfile done "$TMP_DIR/import-completed.json" --slurpfile receipts "$receipts" --slurpfile state "$TMP_DIR/state.json" --slurpfile prior "$prior" --argjson now "$now" '
      def pos:type=="number" and .>0 and floor==.;
      select($receipts[0].version==1 and ($receipts[0].receipts|type)=="object")|
      [$receipts[0].receipts[]|select(.conflict==false and (.app=="Sonarr" or .app=="Radarr"))|.app as $app|.downloadId as $download|
       .targets[]|select((.fileId|pos) and (.parentId|pos) and (.targetId|pos) and (.importedAt|pos) and .importedAt<=$now and .importedAt>=$now-14*86400 and (.pathAtImport|type)=="string")|
       .+{app:$app,downloadId:$download,key:($app+":"+(.fileId|tostring))}]|
      unique_by(.key)|map(select($done[0][.key]!=true and $prior[0].requests[.key].status!="superseded")|. as $r|select(any($owners[];.source==($r.app|ascii_downcase) and (.native as $n|$r.pathAtImport|startswith($n+"/")))))|map(.+{lastCheckedAt:($prior[0].requests[.key].lastCheckedAt // 0)})|sort_by(.lastCheckedAt,(-.importedAt))|{candidateCount:length,oldestAt:(map(.importedAt)|min // 0),rows:.[0:64]}' >"$rows" || { RECOVERY_DEADLINE=$saved_deadline;return 1; }
    # Retained queue entries expire into normal-library coverage, never recovery.
    jq --slurpfile done "$TMP_DIR/import-completed.json" --slurpfile rows "$rows" --argjson now "$now" '.observedAt=$now|.candidateCount=$rows[0].candidateCount|.oldestAt=$rows[0].oldestAt|.requests|=with_entries(select(.value.importedAt>=$now-14*86400 and $done[0][.key]!=true))' "$prior" >"$prior.next" && mv "$prior.next" "$prior" || return 1
    while IFS= read -r row;do
      ((checked<8 && $(date +%s)<deadline)) || break
      app=$(jq -r .app <<<"$row");key=$(jq -r .key <<<"$row");native=$(jq -r .pathAtImport <<<"$row")
      relative=$(integrity_native_relative "$app" "$native") || continue
      integrity_scope_allows "$relative" || continue
      # Successful current-source samples are already durable; receipt polling
      # must not re-open media or repeatedly call APIs for completed imports.
      if jq -e --arg path "$relative" --argjson row "$row" '.files[$path] as $f|$f.importSource.fileId==$row.fileId and ($f.importSampleVerifiedAt // 0)>=$row.importedAt and ($f.sample.verifiedAt // 0)>0' "$TMP_DIR/state.json" >/dev/null;then
        jq --arg key "$key" 'del(.requests[$key])' "$prior" >"$prior.next" && mv "$prior.next" "$prior";continue
      fi
      if jq -e --arg key "$key" --argjson now "$now" '(.requests[$key].lastCheckedAt // 0)>$now-300' "$prior" >/dev/null;then continue;fi
      checked=$((checked+1));parent=$(jq -r .parentId <<<"$row");target=$(jq -r .targetId <<<"$row");file=$(jq -r .fileId <<<"$row");imported=$(jq -r .importedAt <<<"$row")
      local state=pending reason='Native import check pending' response="$TMP_DIR/import-native.json" object="$TMP_DIR/import-target.json"
      if recovery_connection "$app";then
        if [[ "$app" == Sonarr ]];then kind=episode;else kind=movie;fi
        if recovery_api GET "/$kind/$target" "$object" && [[ "$RECOVERY_HTTP" == 200 ]] &&
           jq -e --argjson target "$target" --argjson file "$file" --argjson parent "$parent" --arg app "$app" '.id==$target and (if $app=="Sonarr" then .seriesId==$parent and .episodeFileId==$file else .id==$parent and .movieFileId==$file end)' "$object" >/dev/null &&
           recovery_api GET "/${kind}file/$file" "$response" && [[ "$RECOVERY_HTTP" == 200 ]] &&
           jq -e --argjson file "$file" --argjson parent "$parent" --arg app "$app" '.id==$file and (.path|type)=="string" and (if $app=="Sonarr" then .seriesId==$parent else .movieId==$parent end)' "$response" >/dev/null;then
          native=$(jq -r .path "$response")
          relative=$(integrity_native_relative "$app" "$native") || continue
          integrity_scope_allows "$relative" || continue
          state=ready;reason='Exact current native target/file/path verified; sampling only'
        else
          reason='Native identity unavailable; import retained without decoding or replacement'
          if [[ "$RECOVERY_HTTP" == 404 ]] || { [[ -f "$object" ]] && jq -e --argjson target "$target" --argjson file "$file" --arg app "$app" '.id==$target and (if $app=="Sonarr" then (.episodeFileId|type)=="number" and .episodeFileId!=$file else (.movieFileId|type)=="number" and .movieFileId!=$file end)' "$object" >/dev/null; };then
            state=superseded;reason='Exact native target/file no longer current; no sampling or recovery inferred'
          fi
        fi
      fi
      jq --arg key "$key" --arg path "$relative" --arg status "$state" --arg reason "$reason" --argjson row "$row" --argjson now "$now" '.requests[$key]=$row+{path:$path,status:$status,reason:$reason,lastCheckedAt:$now}' "$prior" >"$prior.next" && mv "$prior.next" "$prior" || return 1
    done < <(jq -c '.rows[]' "$rows")
    RECOVERY_DEADLINE=$saved_deadline
    exec {fd}>"$STATE_EXPORT_LOCK" || return 1
    flock -s -w 2 "$fd" || { exec {fd}>&-;return 0; }
    jq '.requests|= (to_entries|sort_by((if .value.status=="ready" then 0 elif .value.status=="pending" then 1 else 2 end),(-.value.importedAt))|.[0:2000]|from_entries)' "$prior" >"$prior.next" && mv "$prior.next" "$prior" || { exec {fd}>&-;return 1; }
    chmod 600 "$prior";mv "$prior" "$queue";local rc=$?;exec {fd}>&-;return "$rc"
}

integrity_import_plan() {
    local queue="$STATE_DIR/state/import-priority.json" now;now=$(date +%s)
    printf '{}\n' >"$TMP_DIR/new-imports.json"
    [[ -f "$queue" && ! -L "$queue" ]] || return 0
    jq -e '.schema==1 and (.requests|type)=="object"' "$queue" >/dev/null || return 1
    jq --argjson now "$now" '[.requests[]|select(.status=="ready" and .lastCheckedAt<=$now and .lastCheckedAt>=$now-900)]|sort_by(.importedAt)|.[0:8]|map({key:.path,value:{app,fileId,parentId,targetId,importedAt,downloadId}})|from_entries' "$queue" >"$TMP_DIR/new-imports.json" || return 1
    jq '{pending:(.candidateCount // 0),oldestAt:(.oldestAt // 0)}' "$queue" >"$TMP_DIR/import-queue-summary.json" || return 1
    jq --slurpfile summary "$TMP_DIR/import-queue-summary.json" --slurpfile imports "$TMP_DIR/new-imports.json" '.importQueueSummary=$summary[0]|.deepPriority=.paths|.newImports=$imports[0]|.paths=(.paths+($imports[0]|keys)|unique)' "$TMP_DIR/recovery-schedule.json" >"$TMP_DIR/recovery-schedule.next" && mv "$TMP_DIR/recovery-schedule.next" "$TMP_DIR/recovery-schedule.json"
}
# END INTEGRITY IMPORT PRIORITY

# BEGIN INTEGRITY BASELINE ADMISSION
# shellcheck shell=bash
# Scheduled baseline reservation; transient /run evidence, never another scheduler.
BASELINE_ADMISSION_WAIT_SECONDS=${BASELINE_ADMISSION_WAIT_SECONDS:-1920}
BASELINE_ADMISSION_REQUEST=${BASELINE_ADMISSION_REQUEST:-/run/media-integrity-baseline-request.json}
BASELINE_ADMISSION_LOCK=${BASELINE_ADMISSION_LOCK:-/run/media-integrity-baseline-admission.lock}
BASELINE_ADMISSION_OWNED=false
BASELINE_ADMISSION_FD=''

integrity_process_start() {
    local row
    IFS= read -r row <"/proc/$1/stat" || return 1
    row=${row##*) };set -- $row
    printf '%s\n' "${20}"
}
integrity_baseline_pending() {
    local pid token boot expiry now gate
    [[ -f "$BASELINE_ADMISSION_REQUEST" && ! -L "$BASELINE_ADMISSION_REQUEST" && ! -L "$BASELINE_ADMISSION_LOCK" ]] || return 1
    [[ $(stat -c %u "$BASELINE_ADMISSION_REQUEST") == "$EUID" ]] || return 1
    (( $(stat -c %s "$BASELINE_ADMISSION_REQUEST")<=4096 )) || return 1
    read -r pid token boot expiry < <(jq -er 'select(.schema==1 and .role=="media_integrity_audit" and .mode=="baseline")|[.pid,.start,.boot,.expires]|@tsv' "$BASELINE_ADMISSION_REQUEST") || return 1
    [[ "$pid" =~ ^[1-9][0-9]*$ && "$expiry" =~ ^[0-9]+$ ]] || return 1
    now=$(date +%s)
    (( expiry>now && expiry<=now+2040 )) || return 1
    [[ "$boot" == "$(cat /proc/sys/kernel/random/boot_id)" && "$token" == "$(integrity_process_start "$pid" 2>/dev/null)" ]] || return 1
    kill -0 "$pid" 2>/dev/null || return 1
    exec {gate}>"$BASELINE_ADMISSION_LOCK" || return 1
    if flock -n "$gate";then exec {gate}>&-;return 1;fi
    exec {gate}>&-
}
integrity_baseline_release() {
    if [[ "$BASELINE_ADMISSION_OWNED" == true ]];then
        if [[ -f "$BASELINE_ADMISSION_REQUEST" && ! -L "$BASELINE_ADMISSION_REQUEST" ]] && jq -e --argjson pid "$BASHPID" '.pid==$pid' "$BASELINE_ADMISSION_REQUEST" >/dev/null 2>&1;then
            rm -f -- "$BASELINE_ADMISSION_REQUEST"
        fi
        BASELINE_ADMISSION_OWNED=false
    fi
    if [[ -n "$BASELINE_ADMISSION_FD" ]];then exec {BASELINE_ADMISSION_FD}>&-;BASELINE_ADMISSION_FD='';fi
}
integrity_baseline_acquire() {
    local start now token temp owner_pid=$BASHPID
    [[ "$BASELINE_ADMISSION_WAIT_SECONDS" =~ ^[1-9][0-9]*$ ]] && ((BASELINE_ADMISSION_WAIT_SECONDS<=1920)) || return 2
    [[ ! -L "$BASELINE_ADMISSION_REQUEST" && ! -L "$BASELINE_ADMISSION_LOCK" ]] || return 2
    exec {BASELINE_ADMISSION_FD}>"$BASELINE_ADMISSION_LOCK" || return 2
    if ! flock -n "$BASELINE_ADMISSION_FD";then integrity_baseline_release;return 76;fi
    start=$(date +%s);token=$(integrity_process_start "$owner_pid") || { integrity_baseline_release;return 2; }
    temp=$(mktemp "${BASELINE_ADMISSION_REQUEST}.XXXXXX") || { integrity_baseline_release;return 2; }
    if ! jq -n --argjson pid "$owner_pid" --arg start "$token" --arg boot "$(cat /proc/sys/kernel/random/boot_id)" --argjson expires "$((start+BASELINE_ADMISSION_WAIT_SECONDS+5))" \
        '{schema:1,role:"media_integrity_audit",mode:"baseline",pid:$pid,start:$start,boot:$boot,expires:$expires}' >"$temp" || ! mv -f -- "$temp" "$BASELINE_ADMISSION_REQUEST";then
        rm -f -- "$temp";integrity_baseline_release;return 2
    fi
    BASELINE_ADMISSION_OWNED=true
    while ! flock -n 9;do
        now=$(date +%s)
        if ((now-start>=BASELINE_ADMISSION_WAIT_SECONDS));then integrity_baseline_release;return 75;fi
        if (((now-start)%30<2));then printf 'Baseline admission waiting for active integrity worker; elapsed=%ss, limit=%ss (within run deadline).\n' "$((now-start))" "$BASELINE_ADMISSION_WAIT_SECONDS";fi
        sleep 2
    done
    printf 'Baseline admission acquired after %ss; existing worker completed without interruption.\n' "$(( $(date +%s)-start ))"
    integrity_baseline_release
}
# END INTEGRITY BASELINE ADMISSION

# BEGIN INTEGRITY PRIORITY DISPATCH
# A cheap dispatcher invoked by the existing five-minute monitor. No cron entry.
priority_dispatch() (
    integrity_baseline_pending && return 0
    [[ -d "$STATE_DIR" && ! -L "$STATE_DIR" && -f "$STATE_FILE" && ! -L "$STATE_FILE" ]] || return 0
    [[ "$STATE_DIR" != /mnt/vault/* ]] || mountpoint -q "$VAULT_MOUNT" || return 0
    recovery_valid || return 1
    local script="${BASH_SOURCE[0]}" now work allow="${PRIORITY_DISPATCH_ALLOW_GRAB:-$RECOVERY_ALLOW_GRAB}" fd last=0
    [[ "$AUTO_RECOVERY_ENABLED" == true ]] || allow=false
    [[ -f "$script" && ! -L "$script" ]] || return 1
    now=$(date +%s)
    exec {fd}>"${PRIORITY_DISPATCH_LOCK:-/run/media-integrity-priority-dispatch.lock}" || return 1
    flock -n "$fd" || return 0
    if [[ "${1:-}" != owned ]] && ! flock -n "$LOCK_FILE" true;then return 0;fi
    [[ ! -L "$STATE_DIR/state/priority-dispatch.json" && ! -L "$STATE_DIR/logs/priority-worker.log" ]] || return 1
    if [[ -f "$STATE_DIR/state/priority-dispatch.json" ]];then
      last=$(jq -er '.launchedAt|select(type=="number")' "$STATE_DIR/state/priority-dispatch.json") || return 1
      ((now-last>=300)) || return 0
    fi
    work=$(mktemp -d /tmp/integrity-priority-plan.XXXXXX) || return 1
    trap 'rm -rf -- "$work"' EXIT
    ( TMP_DIR="$work";unpack_state "$STATE_FILE" ) || return 1
    local imports="$STATE_DIR/state/import-priority.json"
    [[ -f "$imports" && ! -L "$imports" ]] || { imports="$work/imports.json";printf '{"schema":1,"requests":{}}' >"$imports"; }
    jq -e -n --slurpfile imports "$imports" --slurpfile state "$work/state.json" --slurpfile jobs "$RECOVERY_FILE" --argjson now "$now" --argjson settle "$SETTLE_SECONDS" --argjson delay "$CONFIRMATION_DELAY_SECONDS" --argjson grab "$( [[ "$allow" == true ]] && recovery_new_window_open && printf true || printf false )" '
      any($imports[0].requests[]?;. as $r|.status=="ready" and .lastCheckedAt<=$now and .lastCheckedAt>=$now-900 and .importedAt<=$now-$settle and ($state[0].files[$r.path].notBefore // 0)<=$now) or
      any($jobs[0].actions[];.status=="verifying") or
      any($state[0].files[];.issue.kind=="decode_error" and .issue.identity==.identity and
        (.issue.lastSeen // 0)<=$now-$delay and ((.issue.confirmedRuns // 0)<2 or (.issue.lastSeen // 0)<$now-86400)) or
      ($grab and (any($jobs[0].actions[];.status=="required" or .status=="selected" or .status=="blocked" or .status=="retry_wait") or
        any($state[0].files[];.issue.kind=="decode_error" and .issue.confirmed==true and (.issue.confirmedRuns // 0)>=2 and (.issue.lastSeen // 0)>=$now-48*3600)))' >/dev/null || return 0
    if [[ -f "$STATE_DIR/logs/priority-worker.log" ]] && (( $(stat -c %s "$STATE_DIR/logs/priority-worker.log")>=1048576 ));then
      mv -f "$STATE_DIR/logs/priority-worker.log" "$STATE_DIR/logs/priority-worker.log.1" || return 1
    fi
    jq -n --argjson now "$now" '{schema:1,launchedAt:$now,reason:"Confirmation or retention-priority recovery work; no extra cron"}' >"$work/dispatch"
    mv -f "$work/dispatch" "$STATE_DIR/state/priority-dispatch.json" || return 1
    # Do not inherit the API monitor's locks/export descriptors into a long job.
    # Wait for this short tick to release its own integrity lock before entry.
    (
      local item number
      for item in /proc/"$BASHPID"/fd/*;do
        number=${item##*/};[[ "$number" =~ ^[0-9]+$ ]] || continue
        ((number<=2)) || eval "exec ${number}>&-"
      done
      export RECOVERY_ALLOW_GRAB="$allow"
      exec nohup setsid /bin/bash -c '
        exec {gate}>"$2";flock -w 15 "$gate" || exit 0
        exec {gate}>&-
        exec /bin/bash "$1" --priority-work
      ' integrity-priority "$script" "$LOCK_FILE"
    ) </dev/null >>"$STATE_DIR/logs/priority-worker.log" 2>&1 &
)
# END INTEGRITY PRIORITY DISPATCH

# SECTION: Replacement workflow
# Reconcile native Arr evidence before admitting eligible recovery work.
recovery_process() {
    [[ "$AUTO_RECOVERY_ENABLED" == true ]] || return 0
    recovery_platform_ready && recovery_valid || { RECOVERY_NOTE='Recovery platform/journal unavailable; no mutation allowed';return 1; }
    recovery_update '.actions |= with_entries(select((.value.status!="recovered" and .value.status!="resolved" and .value.status!="cancelled") or (.value.replacementVerifiedAt // .value.updatedAt // .value.startedAt // 0)>=$cutoff))' --argjson cutoff "$(( $(date +%s)-365*86400 ))" || return 1
    RECOVERY_DEADLINE=$(( $(date +%s)+RECOVERY_MAX_SECONDS ))
    local fd hold id row count=0 rc=0 candidate="$TMP_DIR/native-candidate-plan.json" plan="$TMP_DIR/native-new-plan.json" now
    exec {fd}>"$ARR_BACKUP_GATE" || return 1;flock -s -n "$fd" || { exec {fd}>&-;return 0; }
    if app_update_requested integrity;then exec {fd}>&-;return 0;fi
    exec {hold}>/tmp/arr_metadata_quarantine.lock || { exec {fd}>&-;return 1; };flock -n "$hold" || { exec {fd}>&-;exec {hold}>&-;return 0; }
    RECOVERY_NEW_GRABS=0
    while read -r id;do (( $(date +%s)<RECOVERY_DEADLINE )) || break;recovery_update ' if $now-(.actions[$id].checkedAt // 0)>=900 then .actions[$id].checkedAt=$now else . end ' --arg id "$id" --argjson now "$(date +%s)" || break;if ! recovery_resume "$id";then
        if ! jq -e --arg id "$id" --argjson cutoff "$(( $(date +%s)-120 ))" '(.actions[$id].lastError.at // 0)>=$cutoff' "$RECOVERY_FILE" >/dev/null;then recovery_api_diagnostic "$id" 'Bounded native API or identity/history evidence step incomplete' || true;fi
        rc=1
    fi;done < <(jq -r '.actions|to_entries|sort_by(.value.checkedAt // 0)|.[]|select(.value.status!="recovered" and .value.status!="resolved" and .value.status!="cancelled")|.key' "$RECOVERY_FILE"|sed -n '1,12p')
    now=$(date +%s)
    if [[ "$RECOVERY_ALLOW_GRAB" == true ]] && recovery_new_window_open && recovery_runtime_matches;then
      while IFS= read -r row;do
        ((count<RECOVERY_MAX_NEW_PER_RUN && $(date +%s)<RECOVERY_DEADLINE)) && recovery_admission_ready || break
        jq -e --argjson cutoff "$((now-7*86400))" --argjson limit "$RECOVERY_MAX_NEW_PER_WEEK" '[.actions[]|if (.attempts // []|length)>0 then .attempts[]|select(.at>=$cutoff) else select((.grabSentAt // 0)>=$cutoff) end]|length<$limit' "$RECOVERY_FILE" >/dev/null || break
        printf '%s\n' "$row" >"$candidate";id=$(jq -c '[.key,.value.identity]' "$candidate"|sha256sum|awk '{print $1}')
        jq -e --arg id "$id" '.actions[$id]!=null' "$RECOVERY_FILE" >/dev/null && continue
        recovery_plan "$candidate" "$plan" || continue
        jq -e --slurpfile p "$plan" --argjson cutoff "$((now-30*86400))" 'all(.actions[];. as $a|.app!=$p[0].app or .parentId!=$p[0].parentId or .startedAt<$cutoff or all(.targets[];. as $t|($p[0].targets|index($t))==null))' "$RECOVERY_FILE" >/dev/null || continue
        recovery_update '.actions[$id]=$p[0]' --arg id "$id" --slurpfile p "$plan" || { rc=1;break; }
        count=$((count+1));recovery_resume "$id" || rc=1
      done < <(jq -c --argjson cutoff "$((now-48*3600))" "$(integrity_corruption_jq)"'
        .files|to_entries[]|select((.value|integrity_corruption) and .value.issue.lastSeen>=$cutoff and (.value.replacementPending // false)==false)' "$TMP_DIR/state.json")
    fi
    exec {hold}>&-;exec {fd}>&-;return "$rc"
}

# SECTION: Verifier worker
# Embedded read/decode implementation; protocol events feed the supervisor.
worker_program() {
    cat <<'PYWORKER'
"""Read-only worker executed in Bazarr; stdout is a private checkpoint protocol."""
import base64, errno, glob, gzip, hashlib, json, math, os, re, resource
import selectors, signal, stat, subprocess, sys, time, tempfile

SCHEMA=1
EXTENSIONS={'.mkv','.mp4','.m4v','.avi','.mov','.ts','.m2ts','.mts','.mpg','.mpeg','.webm','.wmv','.flv','.vob','.ogv','.3gp'}
STOP=''
ACTIVE=None

def identity(s):
    # jq bridges host/worker JSON. Nanosecond timestamps and 64-bit inodes
    # exceed IEEE-754's exact integer range, so identities travel as strings.
    return [str(v) for v in (s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns)]

def emit(event):
    sys.stdout.write(json.dumps(event,separators=(',',':'))+'\n');sys.stdout.flush()

def stop_handler(signum,frame):
    global STOP
    STOP='termination requested'

def kill_child(proc):
    if proc is None or proc.poll() is not None:return
    try:os.killpg(proc.pid,signal.SIGTERM)
    except ProcessLookupError:return
    try:proc.wait(timeout=2)
    except subprocess.TimeoutExpired:
        try:os.killpg(proc.pid,signal.SIGKILL)
        except ProcessLookupError:pass
        proc.wait(timeout=2)

def run_process(args,fd,seconds,beat,memory_mib):
    global ACTIVE
    def limits():
        resource.setrlimit(resource.RLIMIT_CORE,(0,0))
        memory=int(memory_mib)*1024*1024
        resource.setrlimit(resource.RLIMIT_AS,(memory,memory))
    started=time.monotonic(); buffers={'out':b'','err':b''}; stopped='';first_progress=None
    packets={} ; packet_buffer=b''
    packet_mode=args[0]=='ffprobe' and '-show_packets' in args
    try:
        ACTIVE=subprocess.Popen(args,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.PIPE,
                                pass_fds=(fd,),start_new_session=True,preexec_fn=limits)
        with selectors.DefaultSelector() as selector:
            selector.register(ACTIVE.stdout,selectors.EVENT_READ,'out');selector.register(ACTIVE.stderr,selectors.EVENT_READ,'err')
            while selector.get_map() or ACTIVE.poll() is None:
                beat()
                if STOP or CONTROL_MODE=='pause' or (GPU_ACTIVE and not GPU_ALLOWED) or time.monotonic()-started>=seconds:
                    stopped='cancelled' if STOP else 'paused' if CONTROL_MODE=='pause' else 'gpu_yield' if GPU_ACTIVE and not GPU_ALLOWED else 'timeout';kill_child(ACTIVE)
                for key,_ in selector.select(0.5):
                    data=os.read(key.fileobj.fileno(),65536)
                    if not data:selector.unregister(key.fileobj);continue
                    buffers[key.data]=(buffers[key.data]+data)[-262144:]
                    if first_progress is None and key.data=='out' and re.search(rb'(?:frame|out_time_us)=[1-9][0-9]*',data):first_progress=time.monotonic()-started
                    if packet_mode and key.data=='out':
                        packet_buffer+=data
                        lines=packet_buffer.split(b'\n');packet_buffer=lines.pop()[-4096:]
                        for line in lines:
                            fields=dict(v.split('=',1) for v in line.decode(errors='replace').split('|') if '=' in v)
                            try:
                                index=int(fields['stream_index']);pts=float(fields['pts_time']);duration=float(fields.get('duration_time','0').replace('N/A','0'))
                                if math.isfinite(pts) and math.isfinite(duration) and duration>=0:
                                    packets[index]=max(packets.get(index,0),pts+duration)
                            except (KeyError,ValueError):pass
                if stopped and ACTIVE.poll() is not None and not selector.get_map():break
        code=ACTIVE.wait(timeout=2)
        return {'code':code,'out':buffers['out'].decode(errors='replace'),'err':buffers['err'].decode(errors='replace'),
                'stop':stopped,'wall':time.monotonic()-started,'packetEnds':packets,'startupWallSeconds':first_progress}
    finally:
        kill_child(ACTIVE)
        if ACTIVE:
            for pipe in (ACTIVE.stdout,ACTIVE.stderr):
                if pipe:pipe.close()
        ACTIVE=None

CONTROL_MODE='run'
GPU_ALLOWED=True
GPU_ACTIVE=False
GPU_CONTROL_REASON=''

# Decoder evidence: probe diagnostics never prove corruption. Successful decoding still
# requires positive frames and complete range progress; unknown stderr is reviewed.
PROOF_VERSION=7

def selected_diagnostics(text,codecs):
    # Input probing can complain about an unmapped subtitle. It is outside the
    # video/audio audit, and must not disable a working video decoder.
    return '\n'.join(line for line in text.splitlines() if not (codecs and re.search(
        r'\[(?:hdmv_pgs_subtitle|pgssub|dvdsub|dvbsub|srt|subrip|ass|ssa)\s*@|Could not find codec parameters for stream \d+ \(Subtitle: [^\n]*\): unspecified size',line,re.I)))

def quiet_limitation(kind,evidence=''):
    if kind in ('intermittent_error','unverified_timeout','unverified_empty_decode','unverified_short_decode','unverified_decoder_warning','unverified_decoder_agreement','unverified_audio_sample','auxiliary_track_error','unverified_prior_decoder_evidence','unverified_stream_confirmation','unverified_confirmation_budget','recoverable_media_defect'):return True
    # Null-sink timestamp rejection is an audit/output limitation. Keep it
    # pending without claiming successful decode or authorizing replacement.
    return kind=='unverified_pipeline_error' and '[null @' in evidence and 'non monotonically increasing dts to muxer' in evidence

def timestamp_seconds(value):
    try:
        if isinstance(value,str) and ':' in value:
            h,m,sec=value.split(':');number=int(h)*3600+int(m)*60+float(sec)
        else:number=float(value)
        return number if math.isfinite(number) and number>0 else None
    except (ValueError,TypeError):return None

def stream_expected(entry,stream,seek,length):
    duration=timestamp_seconds(stream.get('duration'))
    if duration is None:return length
    try:start=float(stream.get('start') or 0)-float(entry.get('formatStart') or 0)
    except (TypeError,ValueError):return length
    return max(0,min(seek+length,start+duration)-max(seek,start))

def benign_diagnostics(text):
    lines=[line.strip() for line in text.splitlines() if line.strip()]
    lines=[re.sub(r'^(?:\[[^\]]+\]\s*)+','',line) for line in lines]
    return bool(lines) and any(not line.lower().startswith('last message repeated') for line in lines) and all(re.fullmatch(r'SEI type 5 size \d+ truncated at \d+|number of reference frames \(0\+\d+\) exceeds max \(\d+; probably corrupt input\), discarding one|PPS changed between slices\.|File is broken, keyframes not correctly marked!|Last message repeated \d+ times',line,re.I) for line in lines)

def failure_signature(text):
    # Normalise presentation noise only; preserve stream numbers, error numbers,
    # offsets and codec details. Distinct failure positions remain distinct keys.
    lines=[]
    for line in text.lower().splitlines():
        if re.search(r'last message repeated \d+ times',line):continue
        line=re.sub(r'0x[0-9a-f]+','ADDRESS',line)
        line=re.sub(r'\[(?:warning|error|fatal|panic|info)\]\s*','',line)
        line=re.sub(r'^\[[^\]\n]*@[^\]\n]*\]\s*','',line)
        line=re.sub(r'^\[?\d{4}-\d\d-\d\d[ t]\d\d:\d\d:\d\d(?:[.,]\d+)?\]?\s*','',line)
        line=' '.join(line.split())
        if line:lines.append(line)
    return hashlib.sha256('\n'.join(sorted(set(lines))).encode()).hexdigest()

def complete_progress(result,expected,video=True):
    frames=[int(v) for v in re.findall(r'^frame=\s*([0-9]+)',result['out'],re.M)]
    times=[int(v)/1000000 for v in re.findall(r'^out_time_us=([0-9]+)',result['out'],re.M)]
    # Scale tolerance for short tails; never exempt the entire final range.
    tolerance=min(0.5,max(0.02,expected*0.02))
    return bool(times and max(times)>0 and max(times)>=expected-tolerance and (not video or (frames and max(frames)>0)))

def classify(result,stage='decode',codecs=()):
    if result.get('confirmationUnverified'):return 'unverified_decoder_agreement'
    if result.get('stop')=='paused':return 'paused'
    if result['stop']:return result['stop']
    text=selected_diagnostics(result['err'],codecs).lower()
    if result['code']<0 or result['code'] in (126,127,137,139,143):return 'unverified_process_exit'
    if re.search(r'cannot allocate memory|out of memory|(?:thread_)?get_buffer\(\) failed|resource temporarily unavailable|pthread_create|permission denied|operation not permitted|decoder .*not found|unknown decoder|unsupported codec|not implemented',text):
        return 'unverified_tool_or_resource'
    if 'input/output error' in text:return 'read_error'
    if re.search(r'non.monoton|invalid.*timestamp|error.*(?:muxing|muxer|filter|encoder|output)|failed to (?:configure|inject)|unable to.*output|error opening output',text):
        return 'unverified_pipeline_error'
    if result['code']==0:
        return 'passed' if not text.strip() or benign_diagnostics(text) else 'unverified_decoder_warning'
    if stage=='probe':return 'unverified_container'
    if re.search(r'error (while|during) decoding|invalid nal|error submitting packet to decoder|error splitting the input into nal|decode_slice_header error|invalid .* (?:frame|slice|macroblock)|corrupt decoded frame',text) and not benign_diagnostics(text):
        return 'decode_error'
    names='|'.join(re.escape(v.lower()) for v in codecs if isinstance(v,str) and v)
    if names and re.search(r'\[[^\]\n]*\b(?:'+names+r')\s+@[^\]\n]*\]\s*[^\n]*(?:corrupt|truncat|invalid data|header damaged|crc mismatch)',text):
        return 'decode_error'
    return 'unverified_tool_error'

def validate_state(state,cfg):
    if not isinstance(state,dict) or state.get('schema')!=SCHEMA or not isinstance(state.get('files'),dict):raise ValueError('unsupported state schema')
    if state.get('hostRoot',cfg['hostRoot'])!=cfg['hostRoot'] or (state.get('libraries',cfg['libraries'])!=cfg['libraries'] and not cfg.get('scopeVerified')):
        raise ValueError('state source/scope differs; explicit review required')
    inactive=state.get('inactiveFiles',{})
    if not isinstance(inactive,dict):raise ValueError('invalid inactive scope evidence')
    for path,entry in inactive.items():
        if not isinstance(path,str) or path.startswith('/') or os.path.normpath(path)!=path or any(v in ('','.', '..') for v in path.split('/')) or not isinstance(entry,dict) or not isinstance(entry.get('identity'),list) or len(entry['identity'])!=5:raise ValueError('invalid inactive path evidence')
    if set(inactive)&set(state['files']):raise ValueError('overlapping active/inactive evidence')
    for path,entry in dict(inactive,**state['files']).items():
        if (not isinstance(path,str) or path.startswith('/') or os.path.normpath(path)!=path or (path not in inactive and not any(path==s or path.startswith(s+'/') for s in state.get('libraries',cfg['libraries'])))
                or not isinstance(entry,dict) or not isinstance(entry.get('identity'),list) or len(entry['identity'])!=5):
            raise ValueError('invalid state file identity/path')
        for field in ('offset','verifiedAt','probeAt','notBefore','chunkSeconds','seekWarmupSeconds','reviewResumeOffset'):
            value=entry.get(field,0)
            if not isinstance(value,(int,float)) or not math.isfinite(value) or value<0:raise ValueError('invalid numeric progress')
        sample=entry.get('sample')
        if sample is not None:
            if (not isinstance(sample,dict) or sample.get('policy')!=1 or not isinstance(sample.get('cycle'),int) or sample['cycle']<0
                or not isinstance(sample.get('plan'),list) or not 1<=len(sample['plan'])<=3 or not isinstance(sample.get('passed'),list)
                or any(not isinstance(v,(int,float)) or not math.isfinite(v) or v<0 for v in sample['plan']+sample['passed'])
                or len(set(sample['plan']))!=len(sample['plan']) or len(set(sample['passed']))!=len(sample['passed'])
                or not set(sample['passed'])<=set(sample['plan']) or not isinstance(sample.get('verifiedAt'),(int,float))
                or not math.isfinite(sample['verifiedAt']) or sample['verifiedAt']<0
                or (sample['verifiedAt']>0 and set(sample['passed'])!=set(sample['plan']))):raise ValueError('invalid sample coverage')
            partial=sample.get('partial',{})
            limit=min(float(cfg.get('sampleSeconds',30)),float(entry.get('duration',0)))
            if (not isinstance(partial,dict) or not set(partial)<={format(v,'.3f') for v in sample['plan']}
                or any(not isinstance(v,(int,float)) or not math.isfinite(v) or not 0<=v<=limit for v in partial.values())):raise ValueError('invalid partial sample coverage')
            size=sample.get('rangeSeconds',float(cfg.get('sampleSeconds',30)))
            if not isinstance(size,(int,float)) or not math.isfinite(size) or not 0<size<=float(cfg.get('sampleSeconds',30)):raise ValueError('invalid adaptive sample range')
    return state

# BEGIN INTEGRITY RUNTIME POLICY
# Read-only decoder policy. One parent commits state; parallel children inspect
# isolated files and return evidence, never native Arr actions or checkpoints.
import collections, copy, heapq, multiprocessing


def investigation_required(entry):
    return any((entry.get(slot) or {}).get('kind') in ('decode_error','read_error','intermittent_error','unverified_prior_decoder_evidence') for slot in ('issue','auditIssue'))

def sample_lane(cfg,path,entry):
    return (cfg.get('sampling',False) and (not cfg.get('targeted') or path in cfg.get('newImports',{}))
            and not (cfg.get('formula1Followups',{}).get(path,0)>entry.get('verifiedAt',0))
            and path not in cfg.get('deepPriority',cfg.get('recoveryPriority',[]))
            and path not in cfg.get('evidencePaths',[]) and not entry.get('replacementPending')
            and not investigation_required(entry))


def gpu_video_diagnostics(text,codecs):
    # A video-only hardware command still probes unmapped audio headers. Its
    # expected probing advisories cannot invalidate independently checked video;
    # all selected audio is verified separately. Unknown/error lines stay intact.
    return '\n'.join(line for line in selected_diagnostics(text,codecs).splitlines()
        if not re.search(r'\[aist#[^]\n]+\] \[warning\] Guessed Channel Layout: [^\n]+$|\[warning\] Could not find codec parameters for stream \d+ \(Audio: [^\n]*\): unspecified sample format$',line))


def decoder_memory_failure(result):
    return (not result.get('stop') and bool(re.search(
        r'out of memory|cannot allocate memory|(?:thread_)?get_buffer\(\) failed',
        result.get('err',''),re.I)))

def decoder_retry_headroom(memory_mib):
    try:
        available=int(next(v.split()[1] for v in open('/proc/meminfo') if v.startswith('MemAvailable:')))*1024
        for limit,usage in (('/sys/fs/cgroup/memory.max','/sys/fs/cgroup/memory.current'),('/sys/fs/cgroup/memory/memory.limit_in_bytes','/sys/fs/cgroup/memory/memory.usage_in_bytes')):
            if not os.path.isfile(limit):continue
            value=open(limit).read().strip()
            if value!='max':available=min(available,int(value)-int(open(usage).read().strip()))
            break
        return available>=(memory_mib+2048)*1024**2
    except (OSError,StopIteration,ValueError):return False

def retry_decoder_memory(audit,args,fd,seconds,result):
    if args[0]!='ffmpeg' or not decoder_memory_failure(result):return result
    end=time.monotonic()+max(0,seconds-result.get('wall',0));wall=result.get('wall',0)
    original=identity(os.fstat(fd));attempts=[]
    command=list(args)
    for flag in ('-threads','-threads:v','-threads:a','-filter_threads','-filter_complex_threads'):
        if flag in command:command[command.index(flag)+1]='1'
    for memory in (4096,8192):
        if memory<=audit.cfg['memoryMiB']:continue
        if not audit.wait_slot() or (GPU_ACTIVE and not GPU_ALLOWED):break
        remaining=min(end-time.monotonic(),audit.remaining()-2,
            audit.file_deadline-time.monotonic() if audit.file_deadline else seconds)
        if remaining<5 or not decoder_retry_headroom(memory):break
        if identity(os.fstat(fd))!=original:break
        current=run_process(command,fd,remaining,audit.beat,memory)
        wall+=current.get('wall',0)
        attempts.append({'memoryMiB':memory,'threads':1,'exit':current.get('code'),'stop':current.get('stop','')})
        audit.stats['memoryRetryAttempts']=audit.stats.get('memoryRetryAttempts',0)+1
        if identity(os.fstat(fd))!=original:
            current=dict(current,code=1,stop='changed',err='Source identity changed during resource retry; no verification credit')
        result=current
        if not decoder_memory_failure(result):
            if result.get('code')==0 and not result.get('stop'):
                audit.stats['memoryRetriesSucceeded']=audit.stats.get('memoryRetriesSucceeded',0)+1
            break
    return dict(result,wall=wall,memoryRetries=attempts)

class IntegrityQueues:
    """Build once; requeue only the file just changed. Sleepers retain deadlines."""
    def __init__(self,audit):
        self.audit=audit;self.heaps=collections.defaultdict(list);self.sleepers=[];self.serial=0
        self.spent=collections.Counter();self.library_cursor=audit.state.get('decodeLibraryCursor')
        for path in audit.found:self.put(path)
        audit.stats['queueBuilds']=audit.stats.get('queueBuilds',0)+1
    def classify(self,path):
        a=self.audit;e=a.state['files'][path];now=time.time()
        if path in a.cfg.get('evidencePaths',[]):return None
        if a.formula1_followup(path,e):return 'replacement'
        if path in a.cfg.get('deepPriority',a.cfg.get('recoveryPriority',[])):
            return None if e.get('verifiedAt',0)>0 and not e.get('issue') and not e.get('auditIssue') else 'replacement'
        if path in a.cfg.get('formula1Followups',{}):return None
        if sample_lane(a.cfg,path,e):
            passed=(e.get('sample') or {}).get('verifiedAt',0)
            imported=a.cfg.get('newImports',{}).get(path)
            if imported and ((e.get('importSource') or {}).get('fileId')!=imported.get('fileId') or e.get('importSampleVerifiedAt',0)<imported.get('importedAt',0)):return 'imports'
            if passed and now-passed<a.cfg['recheckDays']*86400:return None
            if path in a.cfg.get('newImports',{}):return 'imports'
            return 'imports' if not passed and now-e.get('observedAt',0)<=2*86400 else 'baseline'
        if investigation_required(e):return 'investigation'
        if e.get('verifiedAt') and now-e['verifiedAt']<a.cfg['recheckDays']*86400:return None
        return 'baseline'
    def put(self,path):
        lane=self.classify(path)
        if lane is None:return
        a=self.audit;e=a.state['files'][path];self.serial+=1
        ready=e.get('notBefore',0)
        if ready>time.time():heapq.heappush(self.sleepers,(ready,self.serial,path));return
        library=next(s for s in a.cfg['libraries'] if path.startswith(s+'/'))
        deadline=a.cfg.get('priorityDeadlines',{}).get(path,0) or float('inf')
        key=(deadline if lane=='replacement' else e.get('lastAttemptAt',0),self.serial,path)
        heapq.heappush(self.heaps[(lane,library)],key)
    def pop(self):
        while self.sleepers and self.sleepers[0][0]<=time.time():self.put(heapq.heappop(self.sleepers)[2])
        available={lane for (lane,lib),q in self.heaps.items() if q}
        if not available:return None,None
        # Earliest replacement deadline first. Otherwise weighted service keeps
        # investigations <=20% while reserving baseline work against import bursts.
        total=max(.001,sum(self.spent.values()))
        urgent=any(q and q[0][0]<=time.time()+600 for (k,lib),q in self.heaps.items() if k=='replacement')
        if 'replacement' in available and (urgent or len(available)==1 or self.spent['replacement']<=max(10,.65*total)):lane='replacement'
        else:
            total=max(.001,sum(self.spent.values()))
            choices=(available-{'replacement'})-({'investigation'} if self.spent['investigation']>=max(10,.2*self.audit.cfg.get('budgetSeconds',7200)) else set())
            if not choices:
                if 'replacement' in available:choices={'replacement'}
                else:return None,None
            weights={'imports':.6,'baseline':.25,'investigation':.15,'replacement':.65}
            lane=min(choices,key=lambda k:(self.spent[k]/weights[k],{'replacement':0,'imports':1,'baseline':2,'investigation':3}[k]))
        libs=self.audit.cfg['libraries'];start=(libs.index(self.library_cursor)+1)%len(libs) if self.library_cursor in libs else 0
        lib=next(libs[(start+i)%len(libs)] for i in range(len(libs)) if self.heaps[(lane,libs[(start+i)%len(libs)])])
        self.library_cursor=lib;self.audit.state['decodeLibraryCursor']=lib
        return heapq.heappop(self.heaps[(lane,lib)])[2],lane

def import_priority_counts(state,cfg,now):
    pending=[(p,r) for p,r in cfg.get('newImports',{}).items() if (state['files'].get(p,{}).get('sample') or {}).get('verifiedAt',0)<r.get('importedAt',0)]
    summary=cfg.get('importQueueSummary') or {}
    return {'pending':summary.get('pending',len(pending)),'currentBatch':len(pending),'oldestAgeSeconds':max(0,now-summary['oldestAt']) if summary.get('oldestAt') else max([max(0,now-r['importedAt']) for p,r in pending] or [0])}

def gpu_summary(stats):
    successes=stats.get('gpuVideoRangesPassed',0)
    stats['gpuRunSummary']={'hardwareVideoRanges':successes,'softwareFallbacks':stats.get('gpuFallbacks',0),
        'unsupported':stats.get('gpuUnsupported',0),'yielded':stats.get('gpuYields',0),'fallbackReasons':stats.get('gpuFallbackReasons',{}),
        'status':'working_with_fallbacks' if successes and stats.get('gpuFallbacks') else 'working' if successes else stats.get('gpuStatus','not_checked')}
    if successes and stats.get('gpuStatus')=='not_checked':stats.update(gpuStatus='available',gpuReason='Hardware video decoding verified by isolated sample readers')
    if successes and stats.get('gpuStatus')=='unverified_acceleration':
        stats['gpuLastFileStatus']=stats['gpuStatus'];stats['gpuStatus']='available_with_fallbacks'
        stats['gpuReason']='Hardware decoding succeeded during this run; individual limitations used software or deferred checks'

def replacement_circuit(state,now):
    groups=collections.defaultdict(list)
    for path,e in state['files'].items():
        i=e.get('issue') or {}
        if i.get('kind')!='decode_error' or i.get('identity')!=e.get('identity') or i.get('lastSeen',0)<now-86400:continue
        # Stream addresses/paths vary; failure_signature removes presentation
        # noise. The new toolchain requires human review for a burst of failures.
        signature=failure_signature(i.get('evidence',''))
        if signature:groups[signature].append(path)
    burst=next((v for v in groups.values() if len({p.split('/')[1] for p in v})>=3),[])
    changed=state.get('toolchainChangedAt',0)
    previous=state.get('replacementCircuit') or {}
    retained=[p for p in previous.get('paths',[]) if (state['files'].get(p,{}).get('issue') or {}).get('kind')=='decode_error']
    active=bool((burst and changed and now-changed<7*86400) or (previous.get('active') and retained))
    if not burst and active:burst=retained
    return {'active':active,'reason':'Matching primary-video failures across unrelated files after a toolchain change; new replacement admissions paused' if active else '',
        'affectedFiles':len(burst),'paths':burst[:32],'toolchainChangedAt':changed}

def sample_child(conn,cfg,state,path):
    global STOP,ACTIVE
    STOP='';ACTIVE=None
    # Linux parent-death signalling prevents readers surviving a killed parent.
    import ctypes
    parent_pid=os.getppid();ctypes.CDLL(None).prctl(1,signal.SIGTERM)
    if os.getppid()!=parent_pid:return
    signal.signal(signal.SIGTERM,stop_handler);signal.signal(signal.SIGINT,stop_handler)
    try:
        audit=Audit(cfg,state);audit.checkpoint=lambda *a,**k:None;audit.beat=audit.read_control
        audit.work(path);audit.progress_counts()
        conn.send({'path':path,'entry':audit.state['files'][path],'stats':audit.stats,'activity':audit.state.get('lastActivity',{}),
                   'paths':{k:list(v) for k,v in audit.run_paths.items()}})
    except BaseException as exc:
        conn.send({'path':path,'error':type(exc).__name__})
    finally:kill_child(ACTIVE);conn.close()

def isolated_samples(audit,paths,merge=True):
    """At most two readers; termination is forwarded so FFmpeg is reaped."""
    context=multiprocessing.get_context('fork');children=[];results=[];start=time.monotonic()
    try:
        for path in paths[:2]:
            parent,child=context.Pipe(False);cfg=dict(audit.cfg,budgetSeconds=max(1,audit.remaining()-2),invocationId=None)
            state={'schema':1,'hostRoot':cfg['hostRoot'],'libraries':cfg['libraries'],'toolset':cfg['toolset'],'files':{path:copy.deepcopy(audit.state['files'][path])}}
            proc=context.Process(target=sample_child,args=(child,cfg,state,path));proc.start();child.close();children.append((proc,parent,path))
        while children:
            audit.beat()
            for proc,pipe,path in children[:]:
                if pipe.poll():
                    try:result=pipe.recv()
                    except EOFError:result={'path':path,'error':'worker_exit'}
                    proc.join(1);results.append(result);pipe.close();children.remove((proc,pipe,path))
                elif not proc.is_alive():results.append({'path':path,'error':'worker_exit'});pipe.close();children.remove((proc,pipe,path))
            if audit.stopped():break
            if children:time.sleep(.05)
    finally:
        for proc,pipe,path in children:
            if proc.is_alive():proc.terminate()
            proc.join(4)
            if proc.is_alive():proc.kill();proc.join(2)
            pipe.close()
    if merge:
        for result in results:
            path=result['path'];old=audit.state['files'][path];entry=result.get('entry')
            if not entry:
                old['notBefore']=int(time.time())+300;old['deferredReason']='Isolated sample worker unavailable; no corruption inferred';continue
            validate_state({'schema':1,'files':{path:entry}},audit.cfg)
            try:unchanged=identity(os.stat(os.path.join(audit.cfg['root'],path),follow_symlinks=False))==entry['identity']==old['identity']
            except OSError:unchanged=False
            if not unchanged:old['notBefore']=int(time.time())+300;continue
            audit.state['files'][path]=entry
            for k,v in result['stats'].items():
                if k in ('sampleRangesPassed','decodeWallSeconds','mediaSecondsDecoded','gpuSamplesPassed','cpuSamplesPassed','gpuVideoRangesPassed','cpuAudioRangesPassed','gpuFallbacks','gpuYields','gpuUnsupported','gpuProbeSeconds','memoryRetryAttempts','memoryRetriesSucceeded'):
                    audit.stats[k]=audit.stats.get(k,0)+v
            for reason,count in result['stats'].get('gpuFallbackReasons',{}).items():
                reasons=audit.stats.setdefault('gpuFallbackReasons',{});reasons[reason]=reasons.get(reason,0)+count
            if result['stats'].get('gpuStatus')=='unavailable':
                audit.stats.update(gpuStatus='unavailable',gpuReason=result['stats'].get('gpuReason','Device check failed in an isolated reader'))
            for phase,seconds in result['stats'].get('phaseWallSeconds',{}).items():
                profile=audit.stats.setdefault('phaseWallSeconds',{});profile[phase]=profile.get(phase,0)+seconds
            audit.stats['decoderStartupWallSeconds']=audit.stats.get('decoderStartupWallSeconds',0)+result['stats'].get('decoderStartupWallSeconds',0)
            for k,values in result['paths'].items():audit.run_paths[k].update(values)
            if result.get('activity'):audit.state['lastActivity']=result['activity']
            audit.dirty=True
    return results,time.monotonic()-start

def selected_workers(cfg,state):
    profile=state.get('workerBenchmark') or {};now=time.time()
    if not isinstance(profile,dict):return 1
    try:free=int(next(line.split()[1] for line in open('/proc/meminfo') if line.startswith('MemAvailable:')))*1024
    except (OSError,StopIteration,ValueError):return 1
    # Host MemAvailable alone can overstate a memory-limited Docker container.
    for maximum,current in (('/sys/fs/cgroup/memory.max','/sys/fs/cgroup/memory.current'),('/sys/fs/cgroup/memory/memory.limit_in_bytes','/sys/fs/cgroup/memory/memory.usage_in_bytes')):
        if not os.path.isfile(maximum):continue
        try:
            value=open(maximum).read().strip()
            if value!='max':
                headroom=int(value)-int(open(current).read().strip())
                if headroom<max(6*1024**3,(2*int(cfg.get('memoryMiB',2048))+1024)*1024**2):return 1
        except (OSError,ValueError):return 1
        break
    phases=profile.get('phases') or []
    measured=(profile.get('complete') is True and isinstance(profile.get('speedup'),(int,float)) and math.isfinite(profile['speedup']) and profile['speedup']>=1.15
              and isinstance(phases,list) and len(phases)==4 and [r.get('workers') for r in phases if isinstance(r,dict)]==[1,2,2,1]
              and profile.get('files',0)>=4 and all(r.get('files')==profile['files'] for r in phases))
    return 2 if (measured and profile.get('approvedWorkers')==2 and profile.get('fingerprint')==cfg.get('benchmarkFingerprint')
        and now-30*86400<profile.get('at',0)<=now and free>=8*1024**3 and CONTROL_MODE=='run' and GPU_ALLOWED) else 1

def benchmark_workers(audit,publish=True):
    """ABBA order balances warm-cache effects. Benchmark grants no file credit."""
    candidates=[]
    for path,e in sorted(audit.state['files'].items()):
        if e.get('issue') or e.get('auditIssue') or not e.get('probeAt') or not e.get('duration',0)>60:continue
        if not any(path.startswith(s+'/') for s in audit.cfg['libraries']):continue
        candidates.append(path)
    # Distinct libraries/codecs/sizes where recorded; all paths are reopened with
    # the normal no-symlink/unchanged-file guards in isolated readers.
    proven=[p for p in candidates if (audit.state['files'][p].get('sample') or {}).get('verifiedAt',0)>0]
    if len(proven)>=4:candidates=proven
    candidates=sorted(candidates,key=lambda p:(tuple(audit.state['files'][p].get('codecs',[])),int(audit.state['files'][p]['identity'][2])))
    if len(candidates)<4:raise ValueError('Not enough unchanged probed files for concurrency benchmark')
    picks=list(dict.fromkeys([candidates[0],candidates[len(candidates)//3],candidates[2*len(candidates)//3],candidates[-1]]))
    phases=[];warmup=None;success=True;durations={1:[],2:[]}
    for phase_index,workers in enumerate((2,1,2,2,1)):
        warming=phase_index==0
        if audit.remaining()<35:success=False;break
        phase=time.monotonic();complete=0;gpu_ranges=0;cpu_audio=0;fallbacks=0
        for offset in range(0,len(picks),workers):
            if audit.remaining()<10:success=False;break
            paths=picks[offset:offset+workers];scratch={'schema':1,'hostRoot':audit.cfg['hostRoot'],'libraries':audit.cfg['libraries'],'toolset':audit.cfg['toolset'],'files':{p:copy.deepcopy(audit.state['files'][p]) for p in paths}}
            for path in paths:
                e=scratch['files'][path];e.pop('sample',None);e.pop('importSource',None);e['notBefore']=0
            cfg=dict(audit.cfg,targeted=False,sampling=True,sampleSeconds=5,sampleFileWallSeconds=20,mode='benchmark_sample',budgetSeconds=min(45,audit.remaining()-2),invocationId=None)
            sub=Audit(cfg,scratch);sub.checkpoint=lambda *a,**k:None
            results,wall=isolated_samples(sub,paths,False)
            complete+=sum(bool((r.get('entry',{}).get('sample') or {}).get('verifiedAt')) for r in results)
            gpu_ranges+=sum(r.get('stats',{}).get('gpuVideoRangesPassed',0) for r in results)
            cpu_audio+=sum(r.get('stats',{}).get('cpuAudioRangesPassed',0) for r in results)
            fallbacks+=sum(r.get('stats',{}).get('gpuFallbacks',0) for r in results)
            if not warming and any(r.get('error') for r in results):success=False
        elapsed=time.monotonic()-phase
        measured={'workers':workers,'seconds':round(elapsed,3),'files':complete,'gpuVideoRanges':gpu_ranges,'cpuAudioRanges':cpu_audio,'gpuFallbacks':fallbacks}
        if warming:warmup=measured
        else:
            durations[workers].append(elapsed);phases.append(measured)
            if complete!=len(picks):success=False
    ratio=(sum(durations[1])/sum(durations[2])) if len(durations[1])==2 and len(durations[2])==2 and sum(durations[2])>0 else 0
    # Keep explicit budgets and a meaningful margin; noisy/incomplete results
    # never enable parallel production readers.
    approved=2 if success and ratio>=1.15 else 1
    audit.state['workerBenchmark']={'at':int(time.time()),'fingerprint':audit.cfg.get('benchmarkFingerprint'),'approvedWorkers':approved,
        'speedup':round(ratio,3),'complete':success,'warmup':warmup,'phases':phases,'files':len(picks),'policy':'Warm-up then ABBA; minimum 15 percent measured throughput improvement; runtime admission requires 8 GiB available RAM'}
    audit.stats.update(mode='benchmark',targeted=True,reason='Concurrency benchmark completed; selected '+str(approved)+' sample worker(s); no library coverage credited',benchmark=audit.state['workerBenchmark'])
    audit.dirty=True
    if publish:audit.checkpoint(True);emit({'type':'complete','stats':audit.stats})
    return audit.state['workerBenchmark']

def renew_worker_benchmark(audit):
    profile=audit.state.get('workerBenchmark') or {};now=time.time()
    if not isinstance(profile,dict):profile={}
    expired=(profile.get('fingerprint')!=audit.cfg.get('benchmarkFingerprint') or now-profile.get('at',0)>(30 if profile.get('complete') else 7)*86400)
    if not (expired and audit.cfg.get('benchmarkFingerprint') and audit.cfg.get('mode')=='scan' and not audit.cfg.get('targeted') and audit.remaining()>900
            and not audit.cfg.get('deepPriority',audit.cfg.get('recoveryPriority',[])) and not audit.cfg.get('newImports')):return
    cfg=dict(audit.cfg,budgetSeconds=min(180,audit.remaining()-120),mode='benchmark',invocationId=None)
    sub=Audit(cfg,copy.deepcopy(audit.state));sub.checkpoint=lambda *a,**k:None
    start=time.monotonic()
    try:audit.state['workerBenchmark']=benchmark_workers(sub,False)
    except (OSError,ValueError):audit.state['workerBenchmark']={'at':int(time.time()),'fingerprint':cfg['benchmarkFingerprint'],'approvedWorkers':1,'complete':False,'reason':'Renewal incomplete; one reader retained'}
    audit.stats['benchmarkWallSeconds']=time.monotonic()-start;audit.dirty=True

# END INTEGRITY RUNTIME POLICY

class Audit:
    def __init__(self,cfg,state):
        self.cfg=cfg;self.state=validate_state(state,cfg);self.start=time.monotonic();self.deadline=self.start+cfg['budgetSeconds']
        self.active_range=None;self.active_stage=None;self.sample_active=False;self.sample_range=None;self.file_deadline=None;self.control_checked=-math.inf;self.control_threads=cfg['threads'];self.gpu_checked=False;self.gpu_device=None;self.gpu_rejected=set();self.gpu_failure_streak=0;self.gpu_retry_at=0;self.gpu_profiles=None;self.gpu_speed=None;self.sample_backend='software';self.deep_backend='software'
        self.runEpoch=int(cfg.get('invocationEpoch',time.time()));self.last_heartbeat=0;self.last_checkpoint=0;self.dirty=True
        if cfg.get('scopeVerified'):
            inactive=self.state.setdefault('inactiveFiles',{})
            for path in list(self.state['files']):
                if not any(path==s or path.startswith(s+'/') for s in cfg['libraries']):inactive[path]=self.state['files'].pop(path)
            for path in list(inactive):
                if any(path==s or path.startswith(s+'/') for s in cfg['libraries']):self.state['files'][path]=inactive.pop(path)
        self.state.update(hostRoot=cfg['hostRoot'],libraries=cfg['libraries'])
        self.state.setdefault('resolved',[]);self.state.setdefault('runs',[])
        if self.state.get('toolset') and self.state['toolset']!=cfg['toolset']:
            for entry in self.state['files'].values():
                if entry.get('issue'):
                    entry['notBefore']=0;entry['probeAt']=0;entry['issue']['confirmedRuns']=0;entry['issue']['confirmed']=False;entry['issue']['lastConfirmedRunAt']=0
        if self.state.get('toolset') and self.state['toolset']!=cfg['toolset']:self.state['toolchainChangedAt']=int(time.time())
        fingerprint=cfg.get('benchmarkFingerprint')
        if fingerprint:
            if self.state.get('decoderFingerprint') and self.state['decoderFingerprint']!=fingerprint:
                self.state['toolchainChangedAt']=int(time.time())
                for entry in self.state['files'].values():
                    if (entry.get('issue') or {}).get('kind')=='decode_error':
                        entry['issue'].update(confirmed=False,confirmedRuns=0,lastConfirmedRunAt=0);entry['notBefore']=0
            self.state['decoderFingerprint']=fingerprint
        self.state['toolset']=cfg['toolset']
        for entry in self.state['files'].values():
            if (entry.get('offset',0)>0 or entry.get('verifiedAt',0)>0) and entry.get('verificationPolicy')!=2:
                entry['priorCoverage']={'offset':entry.get('offset',0),'verifiedAt':entry.get('verifiedAt',0),'reason':'Duration-proof policy upgraded; metadata retained'}
                entry.update(offset=0,verifiedAt=0,notBefore=0)
                entry.pop('coverage',None)
            entry['verificationPolicy']=2
        for entry in self.state['files'].values():
            old=entry.get('issue')
            if old and old.get('kind')=='decode_error' and old.get('proofVersion')!=PROOF_VERSION:
                old.update(kind='unverified_prior_decoder_evidence',alertable=False,confirmed=False,confirmedRuns=0,lastConfirmedRunAt=0)
                entry.update(notBefore=0,probeAt=0,verifiedAt=0,offset=old.get('offset') or 0)
                entry.pop('coverage',None)
        for entry in self.state['files'].values():
            for slot in ('issue','auditIssue'):
                incident=entry.get(slot) or {}
                if quiet_limitation(incident.get('kind'),incident.get('evidence','')):
                    incident['alertable']=False
                    incident['reviewClass']='verification_pending; not confirmed media damage'
                    if entry.get('timelinePolicy')!=1:entry.update(probeAt=0,notBefore=0)
        # Retain old resource evidence without calling it a media recovery.
        # A scheduler timeout cannot promote routine sampling to full decoding.
        for entry in self.state['files'].values():
            for slot in ('issue','auditIssue'):
                incident=entry.get(slot) or {}
                if incident.get('kind')=='unverified_timeout' and not incident.get('confirmed'):
                    entry['resourceDeferrals']=(entry.get('resourceDeferrals',[])+[dict(incident,classification='incomplete_resource_check')])[-4:]
                    entry.pop(slot,None);entry['notBefore']=0
        self.stats={'startedAt':int(time.time()),'inventoryComplete':False,'inventoryFiles':0,'inventoryErrors':0,'symlinksSkipped':0,
                    'unsupportedImages':0,'newChanged':0,'quickPassed':0,'segmentsPassed':0,'cyclesCompleted':0,
                    'decodeWallSeconds':0.0,'mediaSecondsDecoded':0.0,'pauseWallSeconds':0.0,'sampleRangesPassed':0,'sampleFilesPassed':0,'throttledChecks':0,'gpuSamplesPassed':0,'cpuSamplesPassed':0,'gpuDeepRangesPassed':0,'cpuDeepRangesPassed':0,'gpuFallbacks':0,'gpuYields':0,'gpuUnsupported':0,'gpuProbeSeconds':0.0,'gpuConfirmations':0,'cpuConfirmations':0,'decoderDisagreements':0,'gpuVideoRangesPassed':0,'cpuAudioRangesPassed':0,'gpuBudgetDeferrals':0,'gpuReprobes':0,'gpuStatus':'not_checked' if cfg.get('gpuEnabled') else 'disabled','gpuReason':'','reason':'','mode':cfg['mode'],'invocationId':cfg.get('invocationId')}
        self.found=set();self.seen=set()
        self.initial_progress={p:(float(e.get('duration',0)) if e.get('verifiedAt',0)>0 and self.runEpoch-e['verifiedAt']<cfg['recheckDays']*86400 else float(e.get('offset',0))) for p,e in self.state['files'].items()}
        self.run_paths={name:set() for name in ('attempted','opened','probed','ranges','completed','sampled')}
        self.stats['inventoryByLibrary']={name:{'status':'not_started','files':0} for name in cfg['libraries']}
        previous=self.state.get('invocation') or {}
        if cfg.get('invocationId') and previous.get('id')==cfg['invocationId']:
            self.stats.update(previous.get('stats',{}))
            self.run_paths={name:set(previous.get('paths',{}).get(name,[])) for name in self.run_paths}

    def progress_counts(self):
        self.stats['sampleFilesPassed']=len(self.run_paths.get('sampled',set()))
        for key,name in (('uniqueFilesAttempted','attempted'),('uniqueFilesOpened','opened'),('uniqueMetadataPassed','probed'),('uniqueFilesDecoded','ranges'),('uniqueFilesCompleted','completed')):
            self.stats[key]=len(self.run_paths[name])
        self.stats['uniqueFilesPartiallyDecoded']=len(self.run_paths['ranges']-self.run_paths['completed'])
    def attempt(self,path,entry,outcome):
        kind={'next':'decode_range_passed','complete':'full_cycle_passed','recheck':'repeat_check_pending','retry':'transient_retry_pending','changed':'deferred_source_changed','issue':(entry.get('issue') or {}).get('kind','finding_recorded')}.get(outcome,outcome)
        self.state.setdefault('lastActivity',{})['attempt']={'path':path,'epoch':int(time.time()),'kind':kind,'nextOffset':entry.get('offset',0),'duration':entry.get('duration')}
        self.dirty=True
    def activity(self,path,entry,kind):
        record={'path':path,'epoch':int(time.time()),'kind':kind,'nextOffset':entry.get('offset',0),'duration':entry.get('duration')}
        self.state.setdefault('lastActivity',{})['success']=record
        if kind!='metadata_probe_passed':self.state['lastActivity']['decoded']=record
        self.dirty=True
    def read_control(self):
        global CONTROL_MODE, GPU_ALLOWED
        if time.monotonic()-self.control_checked<1:return
        self.control_checked=time.monotonic()
        token=self.cfg.get('controlToken')
        if not token:return
        try:
            with open('/tmp/media-integrity-audit.'+token+'.control.json') as f:c=json.load(f)
            if c.get('mode') not in ('run','pause') or not isinstance(c.get('threads'),int) or not 1<=c['threads']<=self.cfg['threads']:raise ValueError('invalid control')
            CONTROL_MODE=c['mode'];self.control_threads=c['threads'];GPU_ALLOWED=c.get('gpuAllowed',False) is True;GPU_CONTROL_REASON=c.get('gpuReason','')
        except (OSError,ValueError,TypeError):CONTROL_MODE='pause';GPU_ALLOWED=False
    def wait_slot(self):
        self.read_control();start=time.monotonic()
        while CONTROL_MODE=='pause' and not self.stopped():
            self.checkpoint();self.beat()
            if CONTROL_MODE!='pause':break
            time.sleep(min(1,self.remaining()))
        waited=time.monotonic()-start
        self.stats['pauseWallSeconds']+=waited
        if self.file_deadline:self.file_deadline+=waited
        return not self.stopped()
    def beat(self):
        self.read_control()
        if time.monotonic()-self.last_heartbeat>=10:
            emit({'type':'heartbeat','elapsed':int(time.monotonic()-self.start)})
            self.last_heartbeat=time.monotonic()
    def remaining(self):return max(0,self.deadline-time.monotonic())
    def stopped(self):return bool(STOP) or self.remaining()<3
    def checkpoint(self,force=False):
        if not force and (not self.dirty or time.monotonic()-self.last_checkpoint<60):return
        self.progress_counts()
        self.state['lastRun']=dict(self.stats,elapsedSeconds=max(0,int(time.time())-self.runEpoch))
        if self.cfg.get('invocationId'):
            self.state['invocation']={'id':self.cfg['invocationId'],'stats':dict(self.stats),'paths':{k:sorted(v) for k,v in self.run_paths.items()}}

        checkpoint_started=time.monotonic()
        raw=json.dumps(self.state,separators=(',',':')).encode()
        if len(raw)>self.cfg['maxStateBytes']:raise ValueError('state exceeds configured byte limit; previous checkpoint retained')
        payload=base64.b64encode(gzip.compress(raw,compresslevel=3,mtime=0)).decode()
        if len(payload)<=131072:
            emit({'type':'checkpoint','payload':payload,'stats':self.state['lastRun']})
        else:
            # Keep every protocol line bounded: Bash never needs to hold a
            # multi-megabyte state snapshot or pass it as an executable argument.
            emit({'type':'checkpoint-begin','length':len(payload)})
            for offset in range(0,len(payload),65536):
                emit({'type':'checkpoint-chunk','data':payload[offset:offset+65536]})
            emit({'type':'checkpoint-end','stats':self.state['lastRun']})
        self.stats['checkpointSerializationSeconds']=self.stats.get('checkpointSerializationSeconds',0)+time.monotonic()-checkpoint_started
        self.last_checkpoint=time.monotonic();self.dirty=False
    def issue(self,path,entry,kind,evidence,offset=None,confirmed=False,confirmation_key=None):
        entry['healthyRangeStreak']=0
        old=entry.get('issue') or {};now=int(time.time())
        confirmed=bool(confirmed and kind=='decode_error' and confirmation_key)
        same=old.get('identity')==entry['identity'] and old.get('kind')==kind and old.get('confirmed') and old.get('confirmationKey')==confirmation_key and old.get('proofVersion')==PROOF_VERSION
        observation_same=old.get('identity')==entry['identity'] and old.get('kind')==kind
        observations=old.get('observationRuns',1) if observation_same else 0
        if not observation_same or old.get('lastObservedRunAt')!=self.runEpoch:observations+=1
        transient=kind in ('unverified_timeout','unverified_tool_or_resource','unverified_process_exit')
        runs=(old.get('confirmedRuns',1) if same else 0)
        if confirmed and (not same or old.get('lastConfirmedRunAt')!=self.runEpoch):runs+=1
        slot='auditIssue' if old.get('identity')==entry['identity'] and old.get('kind') in ('decode_error','recoverable_media_defect','auxiliary_track_error','unverified_prior_decoder_evidence') and kind not in ('decode_error','recoverable_media_defect','auxiliary_track_error') else 'issue'
        if slot=='auditIssue':
            old=entry.get(slot) or {};observation_same=old.get('identity')==entry['identity'] and old.get('kind')==kind
            observations=old.get('observationRuns',0)+(old.get('lastObservedRunAt')!=self.runEpoch) if observation_same else 1
        self.last_issue_slot=slot
        entry[slot]={'id':hashlib.sha256((path+('' if slot=='issue' else '|audit')).encode(errors='surrogateescape')).hexdigest()[:16],
                        'kind':kind,'firstSeen':old.get('firstSeen',now) if observation_same else now,'lastSeen':now,'confirmed':confirmed,
                        'confirmedRuns':runs if confirmed else 0,'lastConfirmedRunAt':self.runEpoch if confirmed else 0,
                        'confirmationHistory':old.get('confirmationHistory',[]) if same else [],
                        'proofVersion':PROOF_VERSION,'origin':'decode' if confirmation_key else 'unverified','confirmationKey':confirmation_key,
                        'observationRuns':observations,'lastObservedRunAt':self.runEpoch,'alertable':False if quiet_limitation(kind,evidence) else not transient or observations>=2 or (observation_same and now-old.get('firstSeen',now)>=86400),
                        'stage':self.active_stage or ('decode' if offset is not None else 'storage'),'failedRange':dict(self.active_range) if offset is not None and self.active_range else old.get('failedRange'),
                        'offset':offset,'evidence':evidence[-3000:],'identity':entry['identity'],'cleanRechecks':0}
        if old.get('identity')==entry['identity'] and old.get('failedRange') and entry[slot].get('failedRange'):
            entry[slot]['failedRange']={'start':min(old['failedRange']['start'],entry[slot]['failedRange']['start']),'end':max(old['failedRange']['end'],entry[slot]['failedRange']['end'])}
        entry['notBefore']=now+(1800 if kind=='decode_error' else 7*86400 if kind in ('read_error','intermittent_error') else 86400)
        self.dirty=True
    def resolve(self,path,entry,reason,slot='issue'):
        if entry.get(slot):
            self.state['resolved'].append(dict(entry.pop(slot),path=path,resolvedAt=int(time.time()),resolution=reason))
            self.dirty=True
    def formula1_followup(self,path,entry):
        requested=self.cfg.get('formula1Followups',{}).get(path,0)
        return requested>0 and entry.get('verifiedAt',0)<requested
    def inventory(self):
        root=self.cfg['root'];complete=True
        if self.cfg.get('targeted'):
            for rel in self.cfg.get('recoveryPriority',[])[:24]:
                if os.path.normpath(rel)!=rel or rel.startswith('/') or not any(rel==s or rel.startswith(s+'/') for s in self.cfg['libraries']):raise ValueError('unsafe replacement path')
                p=os.path.join(root,rel)
                try:
                    if os.path.realpath(p)!=p:raise ValueError('symlinked replacement')
                    st=os.stat(p,follow_symlinks=False)
                    if not stat.S_ISREG(st.st_mode):raise ValueError('not regular replacement')
                    self.found.add(rel);self.seen.add(rel);current=identity(st);old=self.state['files'].get(rel)
                    if not old or old['identity']!=current:
                        self.state['files'][rel]={'verificationPolicy':2,'identity':current,'observedAt':int(time.time()),'probeAt':0,'verifiedAt':0,'offset':0,'chunkSeconds':self.cfg['segmentSeconds'],'notBefore':0,'cycleLane':'new'}
                        if old and old.get('issue'):self.state['files'][rel]['issue']=old['issue'];self.state['files'][rel]['replacementPending']=True
                except OSError:self.stats['inventoryErrors']+=1
            for rel,after in self.cfg.get('recheckAfter',{}).items():
                e=self.state['files'].get(rel)
                if rel in self.found and e and 0<e.get('verifiedAt',0)<after:
                    e.update(verifiedAt=0,offset=0,notBefore=0)
            for rel in self.cfg.get('evidencePaths',[]):
                e=self.state['files'].get(rel)
                if rel in self.found and e and e.get('issue') and e['issue'].get('identity')==e['identity']:
                    e['notBefore']=0
                    # segment() redirects to the failed interval while retaining
                    # the prior continuous prefix; never forge a decoded prefix.
            for library in self.cfg['libraries']:
                count=sum(p.startswith(library+'/') for p in self.found)
                self.stats['inventoryByLibrary'][library]={'status':'targeted' if count else 'not_in_targeted_scope','files':count}
            self.stats.update(inventoryFiles=len(self.found),inventoryComplete=False,targeted=True)
            self.checkpoint(True);return
        for library in self.cfg['libraries']:
            before_files=len(self.found);before_errors=self.stats['inventoryErrors']
            library_path=os.path.join(root,library)
            if not os.path.isdir(library_path) or os.path.realpath(library_path)!=library_path:
                self.stats['inventoryErrors']+=1;complete=False
                self.stats['inventoryByLibrary'][library]={'status':'unavailable','files':0}
                continue
            stack=[library_path]
            while stack:
                self.beat()
                if self.stopped():complete=False;break
                directory=stack.pop()
                try:
                    with os.scandir(directory) as entries:
                        for item in entries:
                            self.beat()
                            if self.stopped():complete=False;break
                            if item.is_symlink():self.stats['symlinksSkipped']+=1;continue
                            if item.is_dir(follow_symlinks=False):stack.append(item.path);continue
                            if not item.is_file(follow_symlinks=False):continue
                            ext=os.path.splitext(item.name)[1].lower()
                            if ext in ('.iso','.img'):self.stats['unsupportedImages']+=1
                            if ext not in EXTENSIONS:continue
                            rel=os.path.relpath(item.path,root);self.seen.add(rel)
                            current=identity(item.stat(follow_symlinks=False));self.found.add(rel)
                            old=self.state['files'].get(rel)
                            if old is None or old['identity']!=current:
                                entry={'verificationPolicy':2,'identity':current,'observedAt':int(time.time()),'probeAt':0,'verifiedAt':0,'offset':0,'chunkSeconds':self.cfg['segmentSeconds'],
                                       'lastAttemptAt':0,'notBefore':0,'cycleLane':'new'}
                                if old and old.get('issue'):entry['issue']=old['issue'];entry['replacementPending']=True
                                self.state['files'][rel]=entry;self.stats['newChanged']+=1;self.dirty=True
                            if len(self.state['files'])>200000:raise ValueError('inventory exceeds 200000 files; explicit scope review required')
                except OSError:
                    self.stats['inventoryErrors']+=1;complete=False
            self.stats['inventoryByLibrary'][library]={'status':'complete' if not self.stopped() and self.stats['inventoryErrors']==before_errors else 'partial','files':len(self.found)-before_files}
            if self.stopped():break
        self.stats['inventoryFiles']=len(self.found);self.stats['inventoryComplete']=complete
        if complete:
            for path in list(self.state['files']):
                if path not in self.seen:
                    self.resolve(path,self.state['files'][path],'File no longer in a complete library inventory; no repair was performed')
                    self.resolve(path,self.state['files'][path],'File no longer in a complete library inventory; audit limitation closed without repair','auditIssue')
                    del self.state['files'][path];self.dirty=True
        self.checkpoint(True)
    def open_file(self,path,entry):
        full=os.path.join(self.cfg['root'],path)
        if os.path.commonpath((self.cfg['root'],os.path.realpath(full)))!=self.cfg['root']:raise ValueError('source root escape')
        fd=os.open(full,os.O_RDONLY|os.O_NOFOLLOW)
        if not stat.S_ISREG(os.fstat(fd).st_mode) or identity(os.fstat(fd))!=entry['identity']:
            os.close(fd);raise FileNotFoundError('file identity changed')
        return fd
    def unchanged(self,path,entry,fd):
        try:
            return identity(os.fstat(fd))==entry['identity'] and identity(os.stat(os.path.join(self.cfg['root'],path),follow_symlinks=False))==entry['identity']
        except OSError:return False
    def run_tool(self,args,fd,seconds):
        if not self.wait_slot():return {'code':-1,'out':'','err':'','stop':'cancelled','wall':0}
        result=run_process(args,fd,min(seconds,max(.1,self.remaining()-2),max(.1,self.file_deadline-time.monotonic()) if self.file_deadline else seconds),self.beat,self.cfg['memoryMiB'])
        result=retry_decoder_memory(self,args,fd,seconds,result)
        phase='probe' if args[0]=='ffprobe' else 'gpu_video' if '-hwaccel' in args else 'software_audio' if '-vn' in args or ('-map' in args and '-vf' not in args) else 'gpu_setup' if args[0]!='ffmpeg' or ('-f' in args and args[args.index('-f')+1]=='lavfi') else 'software_video_audio'
        profile=self.stats.setdefault('phaseWallSeconds',{});profile[phase]=profile.get(phase,0)+result['wall']
        startup=result.get('startupWallSeconds')
        if startup is not None:self.stats['decoderStartupWallSeconds']=self.stats.get('decoderStartupWallSeconds',0)+startup
        return result
    def gpu_devices(self):
        devices=[]
        for node in sorted(glob.glob('/dev/dri/renderD[0-9]*')):
            try:
                with open('/sys/class/drm/'+os.path.basename(node)+'/device/vendor') as f:intel=f.read().strip()=='0x8086'
                if intel and stat.S_ISCHR(os.stat(node).st_mode) and os.access(node,os.R_OK|os.W_OK):devices.append(node)
            except OSError:continue
        return devices
    def gpu_supports(self,stream):
        # Query the installed driver's VLD profiles, rather than assuming a
        # hardware generation. Unknown codecs get a bounded actual decode trial.
        if self.gpu_profiles is None:return True
        prefixes={'h264':'H264','hevc':'HEVC','av1':'AV1','vp8':'VP8','vp9':'VP9','mpeg2video':'MPEG2','vc1':'VC1','mjpeg':'JPEG'}
        prefix=prefixes.get(stream.get('codec'))
        if prefix is None:return True
        profiles=[v for v in self.gpu_profiles if v.startswith('VAProfile'+prefix)]
        if not profiles:return False
        pixel=stream.get('pix_fmt') or ''
        if stream.get('codec')=='h264' and re.search(r'(?:10|12|16)',pixel):return any('High10' in v for v in profiles)
        if stream.get('codec')=='hevc' and '444' in pixel and not any('444' in v for v in profiles):return False
        if stream.get('codec')=='hevc' and '422' in pixel and not any('422' in v for v in profiles):return False
        return True
    def gpu_deadline(self,length):
        available=min(self.cfg['segmentWallSeconds'],max(.1,self.remaining()-3))
        if self.file_deadline:available=min(available,max(.1,(self.file_deadline-time.monotonic())*.8))
        # Measured successful speed refines the estimate; first checks assume
        # 10x with twofold headroom. Large ranges no longer inherit a 12s cap.
        expected=length/max(.1,self.gpu_speed or 10)*2+3
        return min(available,max(10,expected))
    def gpu_profile_query(self,fd,node):
        program="import ctypes as c,json,os,sys\nva=c.CDLL('libva.so.2');drm=c.CDLL('libva-drm.so.2')\ndef api(lib,name,result,args):\n f=getattr(lib,name);f.restype=result;f.argtypes=args;return f\nptr=c.c_void_p;integer=c.c_int;ip=c.POINTER(integer)\nget=api(drm,'vaGetDisplayDRM',ptr,[integer]);init=api(va,'vaInitialize',integer,[ptr,ip,ip]);end=api(va,'vaTerminate',integer,[ptr])\nmaxp=api(va,'vaMaxNumProfiles',integer,[ptr]);maxe=api(va,'vaMaxNumEntrypoints',integer,[ptr]);profiles=api(va,'vaQueryConfigProfiles',integer,[ptr,ip,ip]);entries=api(va,'vaQueryConfigEntrypoints',integer,[ptr,integer,ip,ip]);pname=api(va,'vaProfileStr',c.c_char_p,[integer]);ename=api(va,'vaEntrypointStr',c.c_char_p,[integer])\nfd=os.open(sys.argv[1],os.O_RDWR);display=get(fd);ready=False\ntry:\n major=integer();minor=integer();assert display and init(display,c.byref(major),c.byref(minor))==0;ready=True\n n=maxp(display);m=maxe(display);assert 0<n<=1024 and 0<m<=1024\n ps=(integer*n)();count=integer();assert profiles(display,ps,c.byref(count))==0 and 0<=count.value<=n\n found=[]\n for profile in ps[:count.value]:\n  es=(integer*m)();num=integer();assert entries(display,profile,es,c.byref(num))==0 and 0<=num.value<=m\n  if any(ename(v)==b'VAEntrypointVLD' for v in es[:num.value]):found.append(pname(profile).decode())\n print(json.dumps(found))\nfinally:\n if ready:end(display)\n os.close(fd)\n"
        result=self.run_tool(['python3','-c',program,node],fd,5)
        if result['code']!=0 or result.get('stop'):return None
        try:
            profiles=json.loads(result['out'])
            if isinstance(profiles,list) and len(profiles)<=1024 and all(isinstance(v,str) and v.startswith('VAProfile') for v in profiles):return profiles
        except (ValueError,TypeError):pass
        return None
    def gpu_prepare(self,fd):
        global GPU_ACTIVE
        reprobing=self.gpu_checked and not self.gpu_device and time.monotonic()>=self.gpu_retry_at
        if reprobing:
            self.gpu_checked=False;self.stats['gpuReprobes']+=1
        if self.gpu_checked:return bool(self.gpu_device)
        if not GPU_ALLOWED:return False
        self.gpu_checked=True
        for node in self.gpu_devices():
            args=['ffmpeg','-hide_banner','-nostdin','-v','error','-init_hw_device','vaapi=audit:'+node,
                  '-f','lavfi','-i','color=size=64x64:duration=0.05','-f','null','/dev/null']
            GPU_ACTIVE=True
            try:r=self.run_tool(args,fd,8)
            finally:GPU_ACTIVE=False
            self.stats['gpuProbeSeconds']+=r['wall']
            if r.get('stop') in ('paused','cancelled','gpu_yield'):
                self.gpu_checked=False
                if r.get('stop')=='gpu_yield':self.stats['gpuYields']+=1;self.stats.update(gpuStatus='deferred_by_control',gpuReason='GPU initialization yielded to playback/host safety controls; CPU decoding continues')
                return False
            if r['code']==0 and not r['err'].strip():
                self.gpu_device=node;self.gpu_profiles=self.gpu_profile_query(fd,node);self.stats['gpuDecodeProfiles']=self.gpu_profiles
                self.stats.update(gpuStatus='available',gpuReason='Intel VAAPI device initialized; GPU samples require hardware-frame proof',gpuDevice=node)
                if reprobing and not self.gpu_control_check(fd,{'codec':'h264','pix_fmt':'yuv420p'}):
                    self.gpu_device=None;self.stats['gpuReason']='Known-good GPU control did not pass after cooldown; CPU verification continues';continue
                return True
            self.stats['gpuReason']='Intel driver/device initialization failed: '+r['err'][-400:]
        self.gpu_retry_at=time.monotonic()+300
        self.stats['gpuStatus']='unavailable'
        if not self.stats['gpuReason']:self.stats['gpuReason']='No accessible Intel render device; CPU sampling continues'
        return False
    def select_decode_maps(self,args,indices,audio_only=False):
        selected=[];i=0
        while i<len(args):
            if args[i]=='-map' or (audio_only and args[i] in ('-threads:v','-fps_mode:v','-enc_time_base:v','-vf')):i+=2;continue
            selected.append(args[i]);i+=1
        at=selected.index('-sn')
        maps=[]
        for index in indices:maps+=['-map','0:'+str(index)]
        selected[at:at]=maps
        return selected
    def gpu_command(self,args,index):
        command=self.select_decode_maps(args,[index]);command[command.index('-v')+1]='repeat+level+verbose'
        for flag in ('-threads:a','-af'):
            if flag in command:
                i=command.index(flag);del command[i:i+2]
        i=command.index('-i')
        command[i:i]=['-init_hw_device','vaapi=audit:'+self.gpu_device,'-hwaccel','vaapi','-hwaccel_device','audit','-hwaccel_output_format','vaapi']
        return command
    def gpu_control_check(self,fd,stream):
        # Same codec and bit depth, known generated input: prove decoding, not merely
        # device initialization. Failure disqualifies GPU evidence, never media.
        global GPU_ACTIVE
        if self.remaining()<15 or not GPU_ALLOWED or not self.gpu_prepare(fd):return False
        codec=stream.get('codec');pixel=stream.get('pix_fmt')
        if codec not in ('h264','hevc') or pixel not in ('yuv420p','yuv420p10le','nv12','p010le'):return False
        encoder='libx264' if codec=='h264' else 'libx265'
        fmt='yuv420p10le' if pixel in ('yuv420p10le','p010le') else 'yuv420p'
        if codec=='h264' and fmt!='yuv420p':return False
        with tempfile.TemporaryDirectory(prefix='integrity-control.',dir='/dev/shm' if os.path.isdir('/dev/shm') else None) as work:
            path=os.path.join(work,'control.mkv')
            args=['ffmpeg','-hide_banner','-nostdin','-v','error','-f','lavfi','-i','color=size=64x64:rate=24:duration=0.25','-t','0.25','-c:v',encoder,'-preset','ultrafast','-pix_fmt',fmt,'-threads','1','-filter_threads','1']
            if codec=='hevc':args+=['-x265-params','pools=1:frame-threads=1:log-level=error']
            result=self.run_tool(args+[path],fd,5)
            self.stats['gpuProbeSeconds']+=result['wall']
            if result['code']!=0 or result.get('stop'):return False
            control=self.decode_args(fd,0,0.25,[{'index':0}]);control[control.index('-i')+1]=path
            GPU_ACTIVE=True
            try:result=self.run_tool(self.gpu_command(control,0),fd,5)
            finally:GPU_ACTIVE=False
            hardware=bool(re.search(r'Video:\s*wrapped_avframe[^\n]*\bvaapi\b',result['err']))
            errors='\n'.join(v for v in result['err'].splitlines() if re.search(r'\[(?:warning|error|fatal|panic)\]|libva error|MFX_ERR',v,re.I))
            self.stats['gpuProbeSeconds']+=result['wall']
            return hardware and classify(dict(result,err=errors),codecs=[codec])=='passed' and complete_progress(result,0.25)
    def replacement_veto(self,entry,reason):
        if not self.active_range:return
        record=dict(self.active_range,identity=entry['identity'],at=int(time.time()),reason=reason)
        records=entry.setdefault('replacementVetoes',[])
        records=[v for v in records if not (v.get('identity')==entry['identity'] and v.get('start')==record['start'] and v.get('end')==record['end'])]+[record]
        if len(records)>8:entry['replacementVetoOverflow']=True
        entry['replacementVetoes']=records[-8:];self.dirty=True
    def independent_decode(self,path,entry,fd,args,seconds,stream,expected):
        global GPU_ACTIVE
        cpu=self.run_tool(args,fd,seconds)
        if stream['type']!='video':return cpu,'software'
        cpu_kind=classify(cpu,codecs=[stream.get('codec')])
        # A clean software result always vetoes replacement; infrastructure and
        # budget failures cannot stand in for a normal decoder's result.
        if cpu_kind!='decode_error':
            if cpu_kind=='passed' and complete_progress(cpu,expected):self.replacement_veto(entry,'Normal CPU video decode completed the suspicious interval')
            return cpu,'software'
        if not self.cfg.get('gpuEnabled') or not self.gpu_control_check(fd,stream):
            return dict(cpu,code=1,stop='',err='Independent GPU confirmation unavailable; replacement remains unverified',confirmationUnverified=True),'unverified'
        GPU_ACTIVE=True
        try:gpu=self.run_tool(self.gpu_command(args,stream['index']),fd,seconds)
        finally:GPU_ACTIVE=False
        if not self.unchanged(path,entry,fd) or gpu.get('stop') in ('paused','cancelled'):return gpu,'unverified'
        hardware=bool(re.search(r'Video:\s*wrapped_avframe[^\n]*\bvaapi\b',gpu['err']))
        driver=bool(re.search(r'libva error|MFX_ERR|device (?:lost|failed)|GPU (?:hang|reset)|failed to (?:initial|create|sync)|unsupported|not supported|out of memory',gpu['err'],re.I))
        gpu=dict(gpu,err='\n'.join(v for v in gpu_video_diagnostics(gpu['err'],[stream.get('codec')]).splitlines() if re.search(r'\[(?:warning|error|fatal|panic)\]|libva error|MFX_ERR',v,re.I)))
        kind=classify(gpu,codecs=[stream.get('codec')])
        if hardware and not driver and kind=='decode_error' and cpu['code']>0 and gpu['code']>0 and failure_signature(cpu['err'])==failure_signature(gpu['err']):
            return dict(cpu,wall=cpu['wall']+gpu['wall'],dualNormalFailed=True,gpuEvidence=gpu['err'][-1200:]),'cpu+intel-vaapi'
        if hardware and not driver and kind=='passed' and complete_progress(gpu,expected):
            self.replacement_veto(entry,'Normal GPU video decode completed the suspicious interval despite CPU disagreement')
            return dict(cpu,code=1,stop='',err='GPU and CPU results disagree; no replacement authorized',confirmationUnverified=True),'disagreement'
        return dict(cpu,code=1,stop='',err='Independent GPU result incomplete, unsupported or nonmatching; no replacement authorized',confirmationUnverified=True),'unverified'
    def sample_decode(self,path,entry,fd,args,length):
        global GPU_ACTIVE
        self.sample_backend='software'
        self.read_control()
        primary=[v for v in entry.get('streamDetails',[]) if v['type']=='video']
        primary=next((v for v in primary if v.get('default')),primary[0] if primary else {})
        codec=primary.get('codec');pixel=primary.get('pix_fmt')
        gpu_ready=self.cfg.get('gpuEnabled') and GPU_ALLOWED and self.gpu_prepare(fd)
        supported=self.gpu_supports(primary)
        signature=(codec,pixel,primary.get('profile'),primary.get('width'),primary.get('height'),self.gpu_device,self.cfg['toolset'])
        gpu_wall=0.0;unverified_gpu=False
        if self.cfg.get('gpuEnabled') and not GPU_ALLOWED:
            self.stats['gpuYields']+=1
            if not self.gpu_device:self.stats.update(gpuStatus='deferred_by_control',gpuReason=GPU_CONTROL_REASON or 'GPU deferred by current playback/host safety controls; CPU decoding continues')
        elif gpu_ready and supported and signature not in self.gpu_rejected:
            command=self.gpu_command(args,primary['index'])
            GPU_ACTIVE=True
            try:r=self.run_tool(command,fd,self.gpu_deadline(length))
            finally:GPU_ACTIVE=False
            gpu_wall=r['wall']
            if not self.unchanged(path,entry,fd):return r
            if r.get('stop') in ('paused','cancelled'):return r
            # A selected device/build flag is not proof of actual GPU decoding.
            # Require hardware frames in the output stream plus complete progress.
            hardware=bool(re.search(r'Video:\s*wrapped_avframe[^\n]*\bvaapi\b',r['err']))
            diagnostics='\n'.join(line for line in gpu_video_diagnostics(r['err'],[codec]).splitlines() if re.search(r'\[(?:warning|error|fatal|panic)\]|libva error|MFX_ERR',line,re.I))
            cleaned=dict(r,err=diagnostics)
            video_ok=hardware and classify(cleaned,codecs=[codec])=='passed' and complete_progress(cleaned,length)
            if video_ok:
                self.stats['gpuVideoRangesPassed']+=1
                self.stats.update(gpuStatus='available',gpuReason='Hardware video decoding verified; audio remains a separate software check')
                speed=length/max(.001,r['wall']);self.gpu_speed=speed if self.gpu_speed is None else self.gpu_speed*.75+speed*.25
                self.gpu_failure_streak=0;self.sample_backend='intel-vaapi'
                sample=entry.setdefault('sample',{});sample.pop('gpuFallback',None);sample['gpuVideoVerifiedAt']=int(time.time())
                audio=[v for v in entry.get('streamDetails',[]) if v['type']=='audio']
                audio=next((v for v in audio if v.get('default')),audio[0] if audio else None)
                if audio:
                    a=self.run_tool(self.select_decode_maps(args,[audio['index']],True),fd,self.cfg['segmentWallSeconds'])
                    a['wall']+=r['wall']
                    if not self.unchanged(path,entry,fd) or a.get('stop') in ('paused','cancelled'):return a
                    expected=stream_expected(entry,audio,float(args[args.index('-ss')+1]),length)
                    if expected>0 and (classify(a,codecs=[audio.get('codec')])!='passed' or not complete_progress(a,expected,video=False)):
                        # Do not rerun valid GPU video because CPU audio failed.
                        if classify(a,codecs=[audio.get('codec')])=='passed':a=dict(a,stop='unverified_audio_sample')
                        return dict(a,videoRequired=False)
                    self.stats['cpuAudioRangesPassed']+=1;cleaned['wall']=a['wall']
                return cleaned
            if r.get('stop')=='timeout' and not self.sample_active:
                entry['chunkSeconds']=max(15,min(length/2,entry.get('chunkSeconds',length)/2))
                self.stats['gpuBudgetDeferrals']+=1
                return dict(r,stop='range_resize',err='GPU range exceeded its bounded slot; shorter range queued without corruption evidence')
            if r.get('stop')=='gpu_yield':self.stats['gpuYields']+=1
            else:self.stats['gpuFallbacks']+=1
            unsupported=bool(re.search(r'unsupported.*(?:profile|pixel format)|hardware does not support|no support for.*(?:codec|profile)|no device available',r['err'],re.I))
            if unsupported and len(self.gpu_rejected)<128:self.gpu_rejected.add(signature)
            fallback='unsupported_profile' if unsupported else 'driver_or_device' if re.search(r'libva error|MFX_ERR|device.*(?:failed|lost)|driver.*failed',diagnostics,re.I) else 'missing_hardware_proof' if not hardware else 'incomplete_range'
            reasons=self.stats.setdefault('gpuFallbackReasons',{});reasons[fallback]=reasons.get(fallback,0)+1
            # Per-file warnings/short tails do not establish device failure.
            unverified_gpu=not unsupported and r.get('stop')!='gpu_yield' and bool(re.search(r'libva error|MFX_ERR|device.*(?:failed|lost)|driver.*failed',diagnostics,re.I))
            if not hardware and not unverified_gpu and not unsupported:self.stats.update(gpuStatus='unverified_acceleration',gpuReason='Hardware-frame proof missing for this file; CPU verification continues')
            entry.setdefault('sample',{})['gpuFallback']={'at':int(time.time()),'reason':'GPU check unverified; software retry required','evidence':(diagnostics or ('Hardware frame/progress proof missing' if not hardware else r['err'][-400:]))[-400:]}
        elif self.cfg.get('gpuEnabled') and not supported:self.stats['gpuUnsupported']+=1
        # GPU failure cannot enter the corruption classifier. Only the independent
        # software rerun can create media evidence; keep enough budget for it.
        if min(self.remaining(),self.file_deadline-time.monotonic() if self.file_deadline else self.remaining())<5:
            return dict(code=0,out='',err='Independent software check deferred to the next bounded slot',stop='budget_yield',wall=gpu_wall)
        self.sample_backend='software'
        cpu=list(args)
        for flag in ('-threads:v','-threads'):
            if flag in cpu:cpu[cpu.index(flag)+1]=str(self.control_threads)
        r=self.run_tool(cpu,fd,self.cfg['segmentWallSeconds']);r['wall']+=gpu_wall
        if unverified_gpu and classify(r,codecs=[codec])=='passed' and complete_progress(r,length):
            self.gpu_failure_streak+=1
            if self.gpu_failure_streak>=3:
                self.gpu_device=None;self.gpu_checked=True;self.gpu_retry_at=time.monotonic()+300
                self.stats.update(gpuStatus='unavailable',gpuReason='Three hardware-frame/device checks failed while software passed; GPU acceleration could not be verified for this run. CPU decoding continues.')
        return r
    def decode_args(self,fd,seek,length,streams):
        args=['ffmpeg','-hide_banner','-nostdin','-v','error','-xerror','-max_error_rate','0','-nostats','-stats_period','5','-protocol_whitelist','file','-threads:v',str(self.control_threads),'-threads:a','1','-ss',str(seek),'-i',f'/proc/self/fd/{fd}','-t',str(length)]
        for stream in streams:args+=['-map','0:'+str(stream['index'])]
        return args+['-sn','-dn','-vf','setpts=PTS-STARTPTS','-af','asetpts=PTS-STARTPTS','-fps_mode:v','passthrough','-enc_time_base:v','demux','-filter_threads','1','-filter_complex_threads','1','-threads',str(self.control_threads),'-progress','pipe:1','-f','null','/dev/null']
    def deep_decode(self,path,entry,fd,args,length):
        # Hardware acceleration is independently proved for each video stream.
        # Every audio stream is decoded in software; no primary-only full claim.
        wall=0;video_result=None;last_result=None;video_expected=-1;gpu=False
        for stream in entry.get('streamDetails',[]):
            seek=float(args[args.index('-ss')+1]);expected=stream_expected(entry,stream,seek,length)
            if expected==0:continue
            selected=self.select_decode_maps(args,[stream['index']],stream['type']=='audio')
            if stream['type']=='video':
                isolated=dict(entry,streamDetails=[stream])
                result=self.sample_decode(path,isolated,fd,selected,expected)
                gpu=gpu or self.sample_backend=='intel-vaapi'
                if expected>video_expected:video_result=result;video_expected=expected
            else:
                result=self.run_tool(selected,fd,self.cfg['segmentWallSeconds'])
                if classify(result,codecs=[stream.get('codec')])=='passed' and complete_progress(result,expected,video=False):self.stats['cpuAudioRangesPassed']+=1
            wall+=result['wall'];last_result=result
            if classify(result,codecs=[stream.get('codec')])!='passed' or not complete_progress(result,expected,video=stream['type']=='video'):
                if stream['type']=='audio':
                    if classify(result,codecs=[stream.get('codec')])=='passed':
                        if self.verify_timeline(path,entry,fd):return dict(result,stop='timeline_replanned',videoRequired=False)
                        return dict(result,stop='unverified_audio_sample',videoRequired=False)
                    return dict(result,wall=wall,videoRequired=False)
                # Retry only a failed/unverified video range on software.
                retry=self.run_tool(args,fd,self.cfg['segmentWallSeconds']);retry['wall']+=wall
                return retry
        if video_result is None:
            if last_result is None:return self.run_tool(args,fd,self.cfg['segmentWallSeconds'])
            return dict(last_result,wall=wall,videoRequired=False,out=last_result['out']+'\nout_time_us='+str(int(length*1000000))+'\n')
        if gpu:entry['gpuDeepUsed']=True;self.deep_backend='intel-vaapi'
        # Each selected stream passed its own timeline above. Report range
        # progress separately from a shorter video's final output timestamp.
        return dict(video_result,wall=wall,out=video_result['out']+'\nout_time_us='+str(int(length*1000000))+'\n')
    def finish_deep(self,path,entry,fd):
        if entry.get('auditIssue') or (entry.get('issue') and not entry.get('replacementPending')):return 'issue'
        if entry.get('gpuDeepUsed'):
            # Full hardware coverage additionally requires independent software
            # witnesses, including the original damage location after replacement.
            duration=entry['duration'];span=min(30,duration)
            plan=sorted(set([0,max(0,(duration-span)/2),max(0,duration-span)]+[min(max(0,float(v)),max(0,duration-span)) for v in self.cfg.get('witnessOffsets',{}).get(path,[])]))
            checked=entry.setdefault('deepCpuChecks',[])
            for offset in plan:
                if offset in checked:continue
                if self.remaining()<10:return 'verification_pending'
                self.active_range={'start':offset,'end':offset+span}
                args=self.decode_args(fd,offset,span,entry['streamDetails'])
                result=self.run_tool(args,fd,self.cfg['segmentWallSeconds'])
                self.stats['decodeWallSeconds']+=result['wall']
                if not self.unchanged(path,entry,fd):return 'changed'
                kind=classify(result,codecs=[v.get('codec') for v in entry['streamDetails']])
                if kind!='passed' or not complete_progress(result,span):
                    if kind in ('paused','cancelled','timeout'):return kind
                    outcome,details,key=self.normal_confirmation(path,entry,fd,args,offset,span)
                    self.issue(path,entry,outcome,result['err'],offset,outcome=='decode_error',key)
                    self.record_confirmation(path,entry,details)
                    return 'issue'
                checked.append(offset);self.dirty=True
        entry.update(verificationPolicy=2,verifiedAt=int(time.time()),offset=0,probeAt=int(time.time()),coverage='all_planned_segments_decoded',fullVerificationMethod='gpu-assisted-all-streams-with-cpu-checks' if entry.get('gpuDeepUsed') else 'software-all-streams')
        if entry.pop('replacementPending',False):self.resolve(path,entry,'Replacement completed all-stream full decoding and required software checks; source version changed')
        entry.pop('cycleLane',None);entry.pop('gpuDeepUsed',None);entry.pop('deepCpuChecks',None)
        entry.pop('replacementVetoes',None);entry.pop('replacementVetoOverflow',None)
        self.run_paths['completed'].add(path);self.activity(path,entry,'full_cycle_passed')
        self.stats['cyclesCompleted']+=1;self.dirty=True
        return 'complete'
    def probe(self,path,entry,fd):
        self.active_stage='probe'
        args=['ffprobe','-v','error','-protocol_whitelist','file','-show_entries',
              'format=duration,start_time:stream=index,codec_type,codec_name,profile,pix_fmt,width,height,duration,start_time:stream_tags=DURATION:stream_disposition=attached_pic,default','-of','json',f'/proc/self/fd/{fd}']
        result=self.run_tool(args,fd,20);kind=classify(result,stage="probe")
        if not self.unchanged(path,entry,fd):
            entry['notBefore']=int(time.time())+300;return False
        if kind!='passed':
            if kind in ('paused','cancelled'):return False
            if kind not in ('cancelled','timeout'):self.issue(path,entry,kind,result['err'])
            else:self.issue(path,entry,'unverified_timeout','FFprobe exceeded its time budget; no corruption conclusion')
            return False
        try:
            data=json.loads(result['out']);streams=data['streams']
            videos=[s['index'] for s in streams if s.get('codec_type')=='video' and not s.get('disposition',{}).get('attached_pic')]
            audio=[s['index'] for s in streams if s.get('codec_type')=='audio']
            duration=float(data.get('format',{}).get('duration','nan'))
            if not videos or not math.isfinite(duration) or duration<=0 or duration>7*86400:raise ValueError('video/duration unavailable')
        except (ValueError,TypeError,KeyError):
            self.issue(path,entry,'unverified_metadata','No usable video stream or finite duration; deep decode coverage cannot be established')
            return False
        if result['err'].strip():
            entry['advisory']={'kind':'nonfatal_probe_diagnostic','evidence':result['err'][-3000:],'observedAt':int(time.time())}

        entry.update(probeAt=int(time.time()),duration=duration,video=videos,audio=audio,
                     streamDetails=[{'index':v['index'],'type':v.get('codec_type'),'codec':v.get('codec_name'),'profile':v.get('profile'),'pix_fmt':v.get('pix_fmt'),'width':v.get('width'),'height':v.get('height'),'default':bool(v.get('disposition',{}).get('default')),'duration':v.get('duration'),'tagEnd':timestamp_seconds(v.get('tags',{}).get('DURATION')),'start':v.get('start_time')} for v in streams if v['index'] in videos+audio])
        entry['formatStart']=data.get('format',{}).get('start_time',0)
        entry['gpuMetadataVersion']=2
        entry['timelinePolicy']=1
        for slot in ('issue','auditIssue'):
            if (entry.get(slot) or {}).get('stage')=='probe':self.resolve(path,entry,'Metadata probe succeeded on the unchanged file; prior probe limitation resolved; deep coverage remains separate',slot)
        self.run_paths['probed'].add(path);self.activity(path,entry,'metadata_probe_passed')
        self.stats['quickPassed']+=1;self.dirty=True
        return True
    def verify_timeline(self,path,entry,fd):
        if entry.get('packetTimelineAt') or self.remaining()<12:return False
        details=entry.get('streamDetails',[])
        if not details:return False
        candidates=[v.get('tagEnd') or timestamp_seconds(v.get('duration')) or entry.get('duration') for v in details]
        if any(v is None for v in candidates):return False
        if len(details)>8:return False
        # Keep the video reference stream for seeking; selecting only an audio
        # stream can make Matroska seek from the beginning. Collect packet ends
        # incrementally so verbose/TrueHD tails cannot overflow the output window.
        args=['ffprobe','-v','error','-protocol_whitelist','file','-read_intervals',str(max(0,min(candidates)-5))+'%',
              '-show_packets','-show_entries','packet=stream_index,pts_time,duration_time',
              '-of','compact=p=0:nk=0',f'/proc/self/fd/{fd}']
        result=self.run_tool(args,fd,10)
        if not self.unchanged(path,entry,fd) or classify(result,stage='probe')!='passed':return False
        ends=dict(result.get('packetEnds',{}))
        for line in result['out'].splitlines():
            fields=dict(v.split('=',1) for v in line.split('|') if '=' in v)
            try:
                index=int(fields['stream_index']);pts=float(fields['pts_time']);duration=float(fields.get('duration_time','0').replace('N/A','0'))
                if math.isfinite(pts) and math.isfinite(duration) and duration>=0:ends[index]=max(ends.get(index,0),pts+duration)
            except (KeyError,ValueError):continue
        if any(v['index'] not in ends for v in details):return False
        declared=[v.get('tagEnd') or (timestamp_seconds(v.get('duration')) if abs((timestamp_seconds(v.get('duration')) or entry['duration'])-entry['duration'])>1 else None) for v in details]
        if any(hint is not None and abs(ends[v['index']]-hint)>1 for v,hint in zip(details,declared)):return False
        # Without declared stream ends, retain the container's overall endpoint:
        # an earlier-ending audio track is valid, but a shortened whole file is
        # not accepted merely because a truncated packet scan reached EOF.
        if any(hint is None for hint in declared) and max(ends[v['index']] for v in details)<entry['duration']-1:return False
        ends={v['index']:ends[v['index']] for v in details}
        actual=max(ends.values())-float(entry.get('formatStart') or 0)
        if not 0<actual<=entry['duration']+1:return False
        for v in details:
            v['duration']=max(0,ends[v['index']]-float(v.get('start') or 0))
        entry.update(containerDuration=entry['duration'],duration=actual,packetTimelineAt=int(time.time()),packetEnds=ends)
        entry['advisory']={'kind':'packet_timeline_verified','evidence':'Video/audio packet ends verified through EOF; subtitle/container-only tail excluded. Decode coverage remains separate.','observedAt':int(time.time())}
        # A prior sample planned against a container-only tail must be replanned.
        entry.pop('sample',None);entry['offset']=min(entry.get('offset',0),max(0,actual-30))
        for slot in ('issue','auditIssue'):
            incident=entry.get(slot) or {}
            if incident.get('kind') not in ('unverified_empty_decode','unverified_short_decode','unverified_tool_or_resource'):continue
            failed=incident.get('failedRange')
            if failed and failed['end']>actual:
                # An adjusted tail cannot certify an undecoded prefix.
                entry.setdefault('reviewResumeOffset',0)
                incident['containerRange']=dict(failed)
                incident['failedRange']={'start':min(failed['start'],max(0,actual-30)),'end':actual}
                incident['cleanRechecks']=0
                incident.pop('cleanUntil',None)
        self.dirty=True
        return True
    def retry_transient(self,entry):
        issue=entry.get('auditIssue') or entry.get('issue') or {}
        # Allocation failures already consumed the bounded single-thread memory retry.
        if issue.get('kind')!='unverified_process_exit':return False
        if entry.get('retryRunAt')!=self.runEpoch:entry.update(retryRunAt=self.runEpoch,retryCount=0)
        if entry.get('retryCount',0)>=1 or self.remaining()<30:return False
        entry['retryCount']=entry.get('retryCount',0)+1;entry['notBefore']=0
        entry['chunkSeconds']=max(15,float(entry.get('chunkSeconds',self.cfg['segmentSeconds']))/2)
        return True
    def record_confirmation(self,path,entry,details):
        issue=entry[self.last_issue_slot]
        issue['streamEvidence']=details;issue['confirmationMethod']='dual-normal-video-v2'
        backends=sorted(set(v.get('backend','software') for v in details if v.get('kind')=='decode_error'))
        issue['confirmationBackends']=backends
        if issue.get('confirmed'):
            history=issue.get('confirmationHistory',[])
            if not any(v.get('runEpoch')==self.runEpoch for v in history):history.append({'runEpoch':self.runEpoch,'backends':backends})
            issue['confirmationHistory']=history[-4:]
            audit=entry.get('auditIssue') or {};failed=audit.get('failedRange');current=self.active_range
            if failed and current and current['start']<=failed['start'] and current['end']>=failed['end'] and audit.get('kind') in ('unverified_stream_confirmation','unverified_decoder_agreement','unverified_confirmation_budget','unverified_timeout','unverified_tool_or_resource','unverified_process_exit'):
                self.resolve(path,entry,'Later normal CPU/GPU confirmation completed the entire held interval; audit limitation superseded, corruption evidence remains separate','auditIssue')
    def normal_confirmation(self,path,entry,fd,args,offset,span):
        # Isolate streams only for suspicious ranges. Normal handling is an
        # independent check, not permission to discard/conceal errors as healthy.
        deadline=time.monotonic()+min(90,max(0,self.remaining()-5))
        if deadline-time.monotonic()<5:return 'unverified_confirmation_budget',[],None
        if not entry.get('streamDetails') and not self.probe(path,entry,fd):
            return 'unverified_stream_confirmation',[],None
        self.active_stage='decode'
        details=entry['streamDetails'];primary=set()
        for media_type in ('video','audio'):
            group=[v for v in details if v['type']==media_type]
            if group:primary.add(next((v['index'] for v in group if v['default']),group[0]['index']))
        details=sorted(details,key=lambda v:(v['index'] not in primary,v['index']))
        evidence=[];failures=[];uncertain=False
        if len(details)>8:return 'unverified_stream_confirmation',[],None
        for stream in details:
            if deadline-time.monotonic()<5:return 'unverified_confirmation_budget',evidence,None
            isolated=[];i=0
            while i<len(args):
                if args[i]=='-xerror':i+=1;continue
                if args[i] in ('-max_error_rate','-map'):i+=2;continue
                isolated.append(args[i]);i+=1
            # No seek initialization is needed near the beginning. For later
            # ranges use 120 seconds of context; cost stays wall-time bounded.
            seek=max(0,offset-120);length=span+offset-seek
            isolated[isolated.index('-ss')+1]=str(seek)
            isolated[isolated.index('-t')+1]=str(length)
            isolated[isolated.index('-sn'):isolated.index('-sn')]=['-map','0:'+str(stream['index'])]
            expected=length
            try:
                stream_duration=float(stream.get('duration'));stream_start=float(stream.get('start') or 0)-float(entry.get('formatStart') or 0)
                if math.isfinite(stream_duration) and stream_duration>0 and math.isfinite(stream_start):expected=max(0,min(seek+length,stream_start+stream_duration)-max(seek,stream_start))
            except (TypeError,ValueError):pass
            if expected==0:
                evidence.append(dict(stream,primary=stream['index'] in primary,exit=0,kind='outside_stream_timeline',complete=True,expectedSeconds=0))
                continue
            result,backend=self.independent_decode(path,entry,fd,isolated,min(self.cfg['segmentWallSeconds'],deadline-time.monotonic()),stream,expected)
            self.stats['decodeWallSeconds']+=result['wall']
            if not self.unchanged(path,entry,fd):return 'changed',evidence,None
            self.stats['gpuConfirmations' if backend=='cpu+intel-vaapi' else 'cpuConfirmations']+=1
            if backend=='disagreement':self.stats['decoderDisagreements']+=1
            kind=classify(result,codecs=[stream.get('codec')])
            if kind in ('paused','cancelled'):return kind,evidence,None
            complete=complete_progress(result,expected,video=stream['type']=='video')
            evidence.append(dict(stream,index=stream['index'],primary=stream['index'] in primary,backend=backend,exit=result['code'],kind=kind,complete=complete,expectedSeconds=expected,seek=seek,length=length,evidence=result['err'][-1200:],dualNormalFailed=result.get('dualNormalFailed',False),gpuEvidence=result.get('gpuEvidence','')))
            if kind=='decode_error':failures.append((stream,failure_signature(result['err'])))
            elif result['code']==0 and complete and kind in ('passed','unverified_decoder_warning'):
                pass
            else:uncertain=True
        # Auxiliary defects or mixed/incomplete evidence cannot authorize a
        # whole-file replacement. Zero-exit decoding with errors is not a pass.
        if uncertain:return 'unverified_stream_confirmation',evidence,None
        video_failures=[(v,sig) for v,sig in failures if v['type']=='video' and v['index'] in primary]
        if video_failures and any(v['type']=='video' and v['kind']=='passed' and v['complete'] for v in evidence):
            return 'auxiliary_track_error',evidence,None
        if video_failures:
            if not all(v.get('dualNormalFailed') for v in evidence if v['type']=='video' and v['primary'] and v['kind']=='decode_error'):
                return 'unverified_decoder_agreement',evidence,None
            key=hashlib.sha256(json.dumps([entry['identity'],offset,span,self.cfg['toolset'],self.cfg.get('benchmarkFingerprint',self.cfg['toolset']),[(v['index'],sig) for v,sig in video_failures],PROOF_VERSION]).encode()).hexdigest()
            return 'decode_error',evidence,key
        if failures:
            audio=[v for v in evidence if v['type']=='audio']
            if audio and all(v['kind']=='decode_error' for v in audio):return 'audio_track_error',evidence,None
            return 'auxiliary_track_error',evidence,None
        return 'recoverable_media_defect',evidence,None

    def segment(self,path,entry,fd):
        self.active_stage='decode'
        offset=float(self.sample_range[0] if self.sample_active else entry.get('offset',0));duration=entry['duration']
        for slot in ('issue','auditIssue'):
            incident=entry.get(slot) or {}
            if incident and not self.sample_active and not entry.get('replacementPending') and incident.get('stage')!='probe':
                failed=incident.get('failedRange')
                if not failed:
                    start=float(incident.get('offset') or 0)
                    end=max([float(v.get('seek',start))+float(v.get('length',0)) for v in incident.get('streamEvidence',[])] or [min(duration,start+self.cfg['segmentSeconds'])])
                    failed={'start':start,'end':min(duration,end)};incident['failedRange']=failed
                if offset<failed['start']:entry.setdefault('reviewResumeOffset',float(entry.get('offset',0)))
                if offset<failed['start'] or offset>=failed['end']:offset=failed['start'];entry['offset']=offset

        span=min(float(self.sample_range[1] if self.sample_active else entry.get('chunkSeconds',self.cfg['segmentSeconds'])),duration-offset)
        # Recheck the recorded limitation, rather than expanding a 30-second
        # warning into the normal ten-minute full-coverage chunk. Full recovery
        # and confirmed-corruption ranges keep their existing verification scope.
        if not self.sample_active and not entry.get('replacementPending'):
            for slot in ('issue','auditIssue'):
                incident=entry.get(slot) or {};failed=incident.get('failedRange')
                if failed and (quiet_limitation(incident.get('kind'),incident.get('evidence','')) or incident.get('kind')=='unverified_tool_or_resource') and failed['start']<=offset<failed['end']:
                    span=min(span,failed['end']-offset)
        if self.cfg.get('confirmationRanges',{}).get(path) and not self.sample_active:
            span=min(span,max(0,self.cfg['confirmationRanges'][path]['end']-offset))
        if span<=0:return self.finish_deep(path,entry,fd)
        self.active_range={'start':offset,'end':offset+span}
        seek=max(0,offset-max(2,min(30,float(entry.get("seekWarmupSeconds",2)))));length=span+offset-seek
        args=['ffmpeg','-hide_banner','-nostdin','-v','error','-xerror','-max_error_rate','0','-nostats','-stats_period','5',
              '-protocol_whitelist','file','-threads:v',str(self.control_threads),'-threads:a','1',
              '-ss',str(seek),'-i',f'/proc/self/fd/{fd}','-t',str(length)]
        selected=entry['video']+entry['audio']
        if self.sample_active:
            selected=[]
            for kind_name in ('video','audio'):
                group=[v for v in entry.get('streamDetails',[]) if v['type']==kind_name]
                if group:selected.append(next((v['index'] for v in group if v.get('default')),group[0]['index']))
        for index in selected:args+=['-map',f'0:{index}']
        args+=['-sn','-dn','-vf','setpts=PTS-STARTPTS','-af','asetpts=PTS-STARTPTS','-fps_mode:v','passthrough','-enc_time_base:v','demux','-filter_threads','1','-filter_complex_threads','1','-threads',str(self.control_threads),
               '-progress','pipe:1','-f','null','/dev/null']
        self.deep_backend='software'
        if self.sample_active:result=self.sample_decode(path,entry,fd,args,length)
        elif (self.cfg.get('gpuEnabled') or entry.get('packetTimelineAt')) and entry.get('streamDetails'):
            result=self.deep_decode(path,entry,fd,args,length)
        else:result=self.run_tool(args,fd,self.cfg['segmentWallSeconds'])
        kind=classify(result,codecs=[v.get('codec') for v in entry.get('streamDetails',[])])
        if kind=='unverified_tool_error' and not entry.get('streamDetails') and self.remaining()>25:
            if self.probe(path,entry,fd):kind=classify(result,codecs=[v.get('codec') for v in entry.get('streamDetails',[])])
        self.active_stage='decode'
        self.stats['decodeWallSeconds']+=result['wall']
        if not self.unchanged(path,entry,fd):return 'changed'
        if kind=='timeline_replanned':return 'timeline_replanned'
        if kind=='range_resize':
            entry['notBefore']=0;entry['deferredReason']='GPU range shortened to fit the remaining decoding slot';return 'retry'
        if kind=='paused':return 'paused'
        if kind in ('cancelled','timeout','budget_yield'):
            if kind!='cancelled':
                # Save only actual successful coverage. Scheduling/resource
                # limits never establish damaged media or authorize replacement.
                if self.sample_active:
                    entry.setdefault('sample',{})['rangeSeconds']=max(min(5,span),span/2)
                else:entry['chunkSeconds']=max(15,span/2)
                entry['resourceDeferrals']=(entry.get('resourceDeferrals',[])+[{'kind':'incomplete_resource_check','at':int(time.time()),'range':dict(self.active_range),'stage':'sample' if self.sample_active else 'deep','reason':kind}])[-4:]
                entry['deferredReason']='Decode slot exhausted; incomplete range retained for a shorter scheduled retry'
                entry['notBefore']=int(time.time())+60;self.dirty=True
                return 'sample_slice_pending' if self.sample_active else 'decode_slice_pending'
            return kind
        if kind=='decode_error' and self.remaining()>30:
            # Retry with additional preceding context to avoid promoting seek
            # initialization failures. The same target range must still fail.
            retry=list(args);retry_seek=max(0,offset-30)
            retry[retry.index('-ss')+1]=str(retry_seek)
            retry[retry.index('-t')+1]=str(span+offset-retry_seek)
            again=self.run_tool(retry,fd,self.cfg['segmentWallSeconds']);self.stats['decodeWallSeconds']+=again['wall']
            if not self.unchanged(path,entry,fd):return 'changed'
            again_kind=classify(again,codecs=[v.get('codec') for v in entry.get('streamDetails',[])])
            if again_kind in ('paused','cancelled','timeout'):return again_kind
            consistent=again_kind=='decode_error' and failure_signature(result['err'])==failure_signature(again['err'])
            if again_kind=='passed':
                # A successful context retry must pass the same positive frame /
                # duration checks below. Retain the diagnostic, not a corruption
                # incident, and use that context on subsequent range rechecks.
                entry['seekWarmupSeconds']=30
                entry['advisory']={'kind':'seek_context_recovered','evidence':result['err'][-3000:],'observedAt':int(time.time())}
                result=again;kind='passed';length=span+offset-retry_seek;self.deep_backend='software'
            else:
                if consistent:
                    outcome,details,key=self.normal_confirmation(path,entry,fd,retry,offset,span)
                    if outcome in ('changed','paused','cancelled'):return outcome
                    self.issue(path,entry,outcome,result['err'],offset,outcome=='decode_error',key)
                    self.record_confirmation(path,entry,details)
                else:
                    self.issue(path,entry,'intermittent_error' if again_kind=='decode_error' else again_kind,again['err'],offset)
                    if self.retry_transient(entry):return 'retry'
                return 'issue'
        if kind!='passed':
            self.issue(path,entry,kind,result['err'],offset);return 'retry' if self.retry_transient(entry) else 'issue'
        frames=[int(v) for v in re.findall(r'^frame=\s*([0-9]+)',result['out'],re.M)]
        output_times=[int(v) for v in re.findall(r'^out_time_us=([0-9]+)',result['out'],re.M)]
        if (result.get('videoRequired',True) and (not frames or max(frames)==0)) or not output_times or max(output_times)<=0:
            if self.verify_timeline(path,entry,fd):return 'timeline_replanned'
            self.issue(path,entry,'unverified_empty_decode','Decoder returned success without positive video/frame progress; range not verified',offset)
            return 'issue'
        expected_end=offset+span
        # A successful but substantially short decode is not silently credited
        # for a duration advertised only by a broken/truncated container header.
        if not complete_progress(result,length,video=result.get('videoRequired',True)):
            if self.verify_timeline(path,entry,fd):return 'timeline_replanned'
            self.issue(path,entry,'unverified_short_decode','Decoded output ended before the planned range; duration/header review required',offset)
            return 'issue'
        if result['err'].strip():entry['advisory']={'kind':'nonfatal_decode_diagnostic','evidence':result['err'][-3000:],'observedAt':int(time.time())}
        if self.sample_active:
            self.stats['gpuSamplesPassed' if self.sample_backend=='intel-vaapi' else 'cpuSamplesPassed']+=1
            if self.control_threads<self.cfg['threads']:self.stats['throttledChecks']+=1
            self.run_paths['ranges'].add(path);self.stats['sampleRangesPassed']+=1
            self.stats['mediaSecondsDecoded']+=span
            self.activity(path,entry,'sample_range_passed');self.dirty=True
            return 'sample_passed'
        self.stats['gpuDeepRangesPassed' if self.deep_backend=='intel-vaapi' else 'cpuDeepRangesPassed']+=1
        rewind=None
        for slot in ('issue','auditIssue'):
            old=entry.get(slot)
            if not old or entry.get('replacementPending'):continue
            failed=old.get('failedRange')
            if not failed:continue
            until=old.get('cleanUntil',failed['start'])
            if offset<=until+0.001 and expected_end>until:old['cleanUntil']=min(expected_end,failed['end'])
            if old.get('cleanUntil',failed['start'])>=failed['end']-0.001:
                if old.get('kind')=='decode_error':self.replacement_veto(entry,'A complete unchanged-file recheck passed the previously failed interval')
                old['cleanRechecks']=old.get('cleanRechecks',0)+1;old['cleanUntil']=failed['start']
                if old['cleanRechecks']>=2:self.resolve(path,entry,'Two complete unchanged-file rechecks covered the entire original failed interval; remaining file coverage is tracked separately',slot)
                else:rewind=failed['start'] if rewind is None else min(rewind,failed['start'])
        # A sample can fail near EOF before the prefix was ever decoded. Recheck
        # that interval, then return to the saved continuous prefix; never promote
        # a successful tail-only review into whole-file verification.
        if 'reviewResumeOffset' in entry and not entry.get('issue') and not entry.get('auditIssue'):
            entry['offset']=min(float(entry.pop('reviewResumeOffset')),expected_end)
            entry['notBefore']=0;self.dirty=True
            self.run_paths['ranges'].add(path);self.stats['segmentsPassed']+=1;self.stats['mediaSecondsDecoded']+=span
            self.activity(path,entry,'failed_interval_rechecked_prefix_pending')
            return 'next'
        entry['offset']=expected_end;entry['notBefore']=0
        entry['healthyRangeStreak']=entry.get('healthyRangeStreak',0)+1
        if entry['healthyRangeStreak']>=3 and not entry.get('issue') and not entry.get('auditIssue'):
            entry['chunkSeconds']=min(self.cfg['segmentSeconds'],max(15,float(entry.get('chunkSeconds',self.cfg['segmentSeconds']))*2));entry['healthyRangeStreak']=0
        if rewind is not None:entry['offset']=rewind
        self.run_paths['ranges'].add(path);self.activity(path,entry,'decode_range_passed')
        self.stats['segmentsPassed']+=1;self.stats['mediaSecondsDecoded']+=span;self.dirty=True
        if expected_end>=duration-0.05 and not entry.get('auditIssue') and (not entry.get('issue') or entry.get('replacementPending')):
            return self.finish_deep(path,entry,fd)
        return 'recheck' if rewind is not None else 'next'
    def sample_work(self,path,entry,fd):
        # These are decoder observations, never continuous/full-file coverage.
        now=int(time.time());old=entry.get('sample') or {}
        cycle=int(old.get('cycle',0))+(1 if old.get('verifiedAt') and now-old['verifiedAt']>=self.cfg['recheckDays']*86400 else 0)
        duration=entry['duration'];span=min(float(self.cfg.get('sampleSeconds',30)),duration)
        fraction=.5 if cycle==0 else .15+.7*(int(hashlib.sha256((path+':'+str(cycle)).encode()).hexdigest()[:8],16)/0xffffffff)
        plan=sorted(set(round(max(0,min(duration-span,v)),3) for v in (0,duration*fraction-span/2,duration-span)))
        if old.get('cycle')!=cycle or old.get('plan')!=plan or old.get('policy')!=1:
            old={'policy':1,'cycle':cycle,'plan':plan,'passed':[],'verifiedAt':0}
        entry['sample']=old
        self.sample_active=True
        try:
            for offset in plan:
                if offset in old['passed']:continue
                if self.stopped() or time.monotonic()>=self.file_deadline:break
                partial=old.setdefault('partial',{});done=float(partial.get(format(offset,'.3f'),0))
                while done<span-0.001:
                    if self.stopped() or time.monotonic()>=self.file_deadline:
                        entry['notBefore']=int(time.time())+60;return 'sample_slice_pending'
                    length=min(span-done,float(old.get('rangeSeconds',span)))
                    self.sample_range=(offset+done,length)
                    outcome=self.segment(path,entry,fd)
                    if outcome!='sample_passed':return outcome
                    done=min(span,done+length);partial[format(offset,'.3f')]=done;self.dirty=True
                    self.attempt(path,entry,'sample_partial_passed');self.checkpoint()
                # Credit the planned position only after its entire intended
                # interval passed, even when decoded as multiple smaller ranges.
                old['passed'].append(offset);partial.pop(format(offset,'.3f'),None)
                old.setdefault('checks',{})[str(offset)]={'backend':self.sample_backend,'at':int(time.time()),'seconds':span}
                self.attempt(path,entry,'sample_range_passed');self.checkpoint()
            if len(old['passed'])==len(plan):
                old['verifiedAt']=old.get('verifiedAt') or int(time.time());self.run_paths['sampled'].add(path);self.activity(path,entry,'sample_cycle_passed');return 'sample_cycle_passed'
            # Fair rotation after bounded slice; no timeout/corruption allegation.
            entry['notBefore']=int(time.time())+60
            return 'sample_slice_pending'
        finally:
            self.sample_active=False;self.sample_range=None
    def work(self,path,probe_only=False):
        self.run_paths['attempted'].add(path)
        entry=self.state['files'][path];entry['lastAttemptAt']=int(time.time());entry.pop('deferredReason',None);self.dirty=True
        self.attempt(path,entry,'metadata_probe_in_progress' if not entry.get('probeAt') else 'decode_in_progress')
        if time.time()-max(map(int,entry['identity'][3:]))/1000000000<self.cfg['settleSeconds']:
            entry['notBefore']=int(time.time())+self.cfg['settleSeconds'];entry['deferredReason']='Recently changed file; ten-minute settle guard'
            self.attempt(path,entry,'deferred_recent_change')
            return
        fd=None;start=time.monotonic();outcome='interrupted_or_unverified'
        sampling=sample_lane(self.cfg,path,entry)
        self.file_deadline=start+(self.cfg.get('sampleFileWallSeconds',90) if sampling else self.cfg['fileSliceSeconds'])
        try:
            fd=self.open_file(path,entry);self.run_paths['opened'].add(path)
            if not entry.get('probeAt') and not self.probe(path,entry,fd):
                if not self.retry_transient(entry) or not self.probe(path,entry,fd):return
            if probe_only:outcome='metadata_probe_passed';return
            if self.cfg.get('gpuEnabled') and entry.get('gpuMetadataVersion')!=2:
                if not self.probe(path,entry,fd):return
            if path in self.cfg.get('newImports',{}):entry['importSource']=dict(self.cfg['newImports'][path])
            if sampling:
                outcome=self.sample_work(path,entry,fd)
                if outcome=='sample_cycle_passed' and entry.get('importSource'):entry['importSampleVerifiedAt']=int(time.time())
                return
            while not self.stopped() and time.monotonic()<self.file_deadline:
                outcome=self.segment(path,entry,fd)
                self.attempt(path,entry,outcome)
                self.checkpoint()
                if outcome=='changed':entry['notBefore']=int(time.time())+300;entry['deferredReason']='File identity changed during decoding; no range credit'
                if path in self.cfg.get('evidencePaths',[]) and outcome!='recheck':break
                if outcome not in ('next','recheck','retry'):break
        except FileNotFoundError:
            outcome='deferred_source_changed'
            entry['notBefore']=int(time.time())+300;entry['deferredReason']='File removed/changed before opening; no range credit'
        except OSError as error:
            kind='read_error' if error.errno==errno.EIO else 'unverified_permissions_or_storage'
            outcome=kind;self.issue(path,entry,kind,type(error).__name__+': '+str(error.errno))
        finally:
            if outcome=='interrupted_or_unverified' and entry.get('issue'):outcome=entry['issue']['kind']
            self.attempt(path,entry,outcome)
            if fd is not None:os.close(fd)
            self.file_deadline=None
            self.checkpoint()
    def capacity_metrics(self):
        files=self.state['files'];now=int(time.time())
        eligible=[r for r in self.state.get('capacityRuns',[]) if r.get('budgetSeconds',0)>=3600 and not r.get('failed')]
        pending=[e for e in files.values() if not e.get('verifiedAt') or now-e['verifiedAt']>=self.cfg['recheckDays']*86400]
        known=sum(max(0,float(e.get('duration',0))-float(e.get('offset',0))) for e in pending)
        weekly=(sum(r.get('netMediaSeconds',0) for r in eligible)/len(eligible)*self.cfg.get('runsPerWeek',2)) if eligible else 0
        days=known/weekly*7 if weekly>0 else None
        stalled=len(eligible)>=3 and all(r.get('netMediaSeconds',0)==0 for r in eligible[-3:]) and bool(pending)
        status='collecting' if len(eligible)<3 else 'stalled' if stalled else 'behind_target' if days is not None and days>self.cfg['recheckDays'] else 'within_measured_budget'
        self.state['capacity']={'status':status,'samples':len(eligible),'runsPerWeek':self.cfg.get('runsPerWeek',2),'runBudgetSeconds':7200,'knownRemainingSeconds':known,'unknownDurations':sum(not e.get('duration') for e in pending),'observedNetMediaSecondsPerWeek':weekly,'knownBacklogDaysLowerBound':days,'attention':status in ('stalled','behind_target')}
    def finish(self):
        self.progress_counts()
        now=int(time.time());files=self.state['files'];stats=self.stats
        stats.update(elapsedSeconds=max(0,now-self.runEpoch),finishedAt=now,
                     pendingInitial=sum(not f.get('verifiedAt') and f.get('cycleLane')!='old' for f in files.values()),
                     pendingPeriodic=sum(f.get('cycleLane')=='old' or (bool(f.get('verifiedAt')) and now-f['verifiedAt']>=self.cfg['recheckDays']*86400) for f in files.values()),
                     activeFindings=sum(bool(f.get('issue'))+bool(f.get('auditIssue')) for f in files.values()),
                     actionableFindings=sum(bool(f.get(slot)) and f[slot].get('alertable',True) for f in files.values() for slot in ('issue','auditIssue')),
                     deferredFiles=sum(f.get('notBefore',0)>now for f in files.values()),
                     inProgress=sum(f.get('offset',0)>0 for f in files.values()))
        self.state['resolved']=[r for r in self.state['resolved'] if now-r['resolvedAt']<=30*86400]
        # Populate sampling evidence before copying statistics into history.
        if self.cfg.get('sampling'):
            passed=sum(not f.get('issue') and not f.get('auditIssue') and not f.get('replacementPending') and
                ((bool((f.get('sample') or {}).get('verifiedAt')) and now-(f.get('sample') or {})['verifiedAt']<self.cfg['recheckDays']*86400) or
                 (bool(f.get('verifiedAt')) and now-f['verifiedAt']<self.cfg['recheckDays']*86400)) for f in files.values())
            stats['sampling']=True;stats['sampledCurrent']=passed;stats['sampleRemaining']=len(files)-passed
        if self.cfg['mode']=='scan' and not self.cfg.get('targeted'):
            duration_known=sum(float(f.get('duration',0)) for f in files.values())
            outstanding=sum(max(0,float(f.get('duration',0))-float(f.get('offset',0))) for f in files.values() if not f.get('verifiedAt') or now-f.get('verifiedAt',0)>=self.cfg['recheckDays']*86400)
            stats['budgetSeconds']=self.cfg.get('invocationBudgetSeconds',self.cfg['budgetSeconds'])
            stats['netMediaSeconds']=sum(max(0,(float(e.get('duration',0)) if e.get('verifiedAt') else float(e.get('offset',0)))-self.initial_progress.get(p,0)) for p,e in files.items() if not e.get('issue') and not e.get('auditIssue'))
            stats['capacity']={'knownDurationSeconds':duration_known,'knownRemainingSeconds':outstanding,'unknownDurations':sum(not f.get('duration') for f in files.values()),'fullyVerified':sum(bool(f.get('verifiedAt')) for f in files.values())}
            history=[r for r in self.state.get('capacityRuns',[]) if r.get('finishedAt',0)!=now and (not self.cfg.get('invocationId') or r.get('invocationId')!=self.cfg['invocationId'])]
            self.state['capacityRuns']=(history+[dict(stats)])[-6:]
        if self.cfg.get('sampling'):
            regular=[r for r in self.state.get('capacityRuns',[]) if r.get('sampling') and r.get('budgetSeconds',0)>=3600 and not r.get('failed')][-3:]
            stalled=len(regular)>=3 and stats['sampleRemaining']>0 and all(r.get('sampleFilesPassed',0)==0 and r.get('segmentsPassed',0)==0 and r.get('sampleRangesPassed',0)==0 and r.get('mediaSecondsDecoded',0)==0 for r in regular)
            rate=sum(r.get('sampleFilesPassed',0) for r in regular)/len(regular)*self.cfg.get('runsPerWeek',2) if regular else 0
            self.state['capacity']={'status':'sampling_stalled' if stalled else 'sampling_first','attention':stalled,'sampledCurrent':passed,'sampleRemaining':stats['sampleRemaining'],'fullDecodeIsSeparate':True,'samples':len(regular),'measuredSampleFilesPerWeek':rate if len(regular)>=3 else None}
        else:self.capacity_metrics()
        gpu_summary(stats)
        stats['importPriority']=import_priority_counts(self.state,self.cfg,now)
        pending=[e for e in files.values() if not (e.get('sample') or {}).get('verifiedAt')]
        stats['oldestPendingSampleAgeSeconds']=max([max(0,now-e.get('observedAt',now)) for e in pending] or [0])
        self.state['replacementCircuit']=replacement_circuit(self.state,now)
        stats['replacementCircuit']=self.state['replacementCircuit']
        self.state['runs']=(self.state['runs']+[dict(stats)])[-12:]
        self.state['toolset']=self.cfg['toolset'];self.dirty=True;self.checkpoint(True)
        emit({'type':'complete','stats':stats})
    def execute(self):
        self.inventory()
        if self.cfg['mode']=='inventory':self.stats['reason']='Inventory only; no media content read or decoded';self.finish();return
        renew_worker_benchmark(self)
        for path in self.cfg.get('evidencePaths',[]):
            if path in self.found and not self.stopped():self.work(path);self.checkpoint()
        quick_deadline=self.start+min(self.cfg.get('quickBudgetSeconds',1800),self.cfg['budgetSeconds']*.25)
        for path in sorted(self.found,key=lambda p:(self.state['files'][p].get('lastAttemptAt',0),p)):
            if self.stopped() or time.monotonic()>=quick_deadline:break
            entry=self.state['files'][path]
            if not entry.get('probeAt') and entry.get('notBefore',0)<=time.time():
                self.work(path,probe_only=True);self.checkpoint()
        queues=IntegrityQueues(self)
        workers=selected_workers(self.cfg,self.state);self.stats['sampleWorkers']=1
        while not self.stopped():
            if not self.wait_slot():break
            selected_at=time.monotonic();path,lane=queues.pop()
            self.stats['queueSelectionSeconds']=self.stats.get('queueSelectionSeconds',0)+time.monotonic()-selected_at
            if path is None:break
            entry=self.state['files'][path]
            if lane=='baseline' and entry.get('verifiedAt') and not sample_lane(self.cfg,path,entry):
                entry.update(previousVerifiedAt=entry['verifiedAt'],verifiedAt=0,offset=0,probeAt=0,cycleLane='old')
            started=time.monotonic();batch=[(path,lane)]
            if workers==2 and sample_lane(self.cfg,path,entry) and selected_workers(self.cfg,self.state)==2:
                other,other_lane=queues.pop()
                if other and sample_lane(self.cfg,other,self.state['files'][other]):batch.append((other,other_lane))
                elif other:queues.put(other)
            self.stats['sampleWorkers']=max(self.stats['sampleWorkers'],len(batch))
            if len(batch)==2:isolated_samples(self,[p for p,l in batch])
            else:self.work(path)
            elapsed=time.monotonic()-started
            for current,current_lane in batch:
                queues.spent[current_lane]+=elapsed/len(batch);queues.put(current)
            self.stats['laneWallSeconds']=dict(queues.spent);self.checkpoint()
            if self.remaining()<5:break
        self.stats['reason']=STOP or ('Runtime budget reached; queue resumes next schedule' if self.remaining()<5 else 'Eligible queue slice completed; deferred work remains explicit')
        self.finish()

def main():
    global STOP
    signal.signal(signal.SIGTERM,stop_handler);signal.signal(signal.SIGINT,stop_handler)
    token=sys.argv[1]
    if not re.fullmatch(r'[a-f0-9-]{36}',token):raise ValueError('invalid worker token')
    data=json.load(sys.stdin);cfg=data['config']
    root=os.path.realpath(cfg['root'])
    if root!=cfg['root'] or root=='/' or not os.path.isdir(root):raise ValueError('invalid media root')
    if not cfg['libraries'] or any(not isinstance(s,str) or s.startswith('/') or os.path.normpath(s)!=s or any(v in ('','.', '..') for v in s.split('/')) for s in cfg['libraries']):raise ValueError('invalid library scope')
    pidfile='/tmp/media-integrity-audit.'+token+'.json'
    fd=os.open(pidfile,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,'w') as f:json.dump({'pid':os.getpid(),'token':token,'start':open('/proc/self/stat').read().split()[21]},f)
    audit=None
    try:
        audit=Audit(cfg,data['state'])
        if cfg.get('mode')=='benchmark':benchmark_workers(audit)
        else:audit.execute()
    except (BrokenPipeError,KeyboardInterrupt):
        kill_child(ACTIVE)
    except Exception as error:
        kill_child(ACTIVE)
        if audit:
            audit.stats['reason']='Worker failure: '+type(error).__name__;audit.stats['failed']=True
            try:audit.finish()
            except (BrokenPipeError,ValueError,OSError):pass
        emit({'type':'failure','reason':type(error).__name__+': '+str(error)[:300]});sys.exit(1)
    finally:
        kill_child(ACTIVE)
        for file in (pidfile,pidfile.replace('.json','.control.json')):
            try:os.unlink(file)
            except FileNotFoundError:pass
if __name__=='__main__':main()

PYWORKER
}

# Bash read -t consumes partial lines even on timeout. Retain fragments until
# a newline arrives; never classify transport failures as corrupt media.
# SECTION: Worker supervision
# Validate protocol events and preserve truthful partial progress.
read_worker_event() {
    local destination="$1" source_fd="$2" timeout_seconds="${3:-5}" piece='' rc=0 LC_ALL=C
    local limit=262144
    IFS= read -r -n "$((limit-${#WORKER_EVENT_PARTIAL}+1))" -t "$timeout_seconds" piece <&"$source_fd" || rc=$?
    WORKER_EVENT_PARTIAL+="$piece"
    (( ${#WORKER_EVENT_PARTIAL}<=limit )) || return 2
    if (( rc==0 )); then
        printf -v "$destination" '%s' "$WORKER_EVENT_PARTIAL"
        WORKER_EVENT_PARTIAL=''
        return 0
    fi
    (( rc>128 )) && return 75
    [[ -z "$WORKER_EVENT_PARTIAL" ]] || return 2
    return 1
}

# SECTION: Run orchestration
# Admit bounded verification/recovery, checkpoint evidence and report actionable outcomes.
main() {
    USR_OPS_SHARED_BUDGET_ACTIVE=true
    ARR_MUTATION_COORDINATION_ACTIVE=true
    case "${1:-}" in
      --version) printf 'media_integrity_audit.sh %s\n' "$SCRIPT_VERSION";return 0;;
      --help|-h) printf '%s\n' 'Usage: bash script [--version|--status|--evidence-status|--inventory-only|--recovery-status|--recover-only|--benchmark-workers|--help]' \
        'Default: bounded scan through the discovered Bazarr worker on the native User Scripts schedule. Recovery follows AUTO_RECOVERY_ENABLED; no installation or Docker changes.' \
        'Runs on the enabled native User Scripts schedule; two-hour deadline including pauses, up to four decoder threads with adaptive reduction.' \
        'GPU sampling: auto-discovered Intel VAAPI render device, actual hardware-frame proof, CPU fallback; yields GPU to Plex playback transcodes.' \
        'Healthy files: 30-second beginning/middle/end primary-stream samples; rotating middle position on later 180-day cycles. Sample coverage is not full verification.' \
        'Suspicious files and imported replacements: deeper resumable decoding and independent confirmation. Originals remain untouched; recovery follows AUTO_RECOVERY_ENABLED.' \
        'Plex playback/remote backups reduce threads; CPU, memory or storage pressure pauses/resumes inside the same deadline. Mount, Mover/parity and decoder-maintenance safeguards remain.' \
        '--evidence-status summarises normal-scan/decoding evidence separately from report generation; no media reads.' \
        '--benchmark-workers runs a bounded read-only one/two-worker comparison; saves only its admission profile, never library coverage or Arr actions.' \
        '--status reads only saved receipts. --inventory-only stats library paths and saves inventory; no decoding or normal email.' \
        'AUTO_RECOVERY_ENABLED controls native recovery; no CLI option bypasses the switch.' \
        '--recovery-tick performs bounded API follow-up only; no media decoding and no scan-freshness advance.' \
        '--recovery-status reads the journal only. --recover-only handles bounded Arr recovery; the existing Arr monitor dispatches priority work separately in approved action windows.' \
        'Recovery: two separate matching normal CPU/GPU primary-video confirmations; exact monitored IDs; native-approved importable release; original retained; four grabs/run, twelve/day, thirty-six/week, three active jobs.' \
        'Internal: --dispatch-priority queues bounded new-import sampling, confirmation and replacement checks; --priority-work checks confirmations/replacements for up to 30 minutes without extra cron. Ordinary imports receive samples; replacements retain full proof. Six-hour verification goal; native retention remains independent.' \
        'Originals remain in their library locations until Arr replaces/recycles them. No repair_hold, file deletion or forced import. Required/blocked/completed replacement updates are grouped.' \
        'Timeouts, read errors, unsupported codecs, unmonitored/ambiguous/unmanaged media never authorize recovery.';return 0;;
      --evidence-status)
        local receipt="$STATUS_DIR/media_integrity_audit.json"
        [[ -f "$receipt" && ! -L "$receipt" ]] || { printf '{"evidenceStatus":"NO_RECEIPT","scope":"Saved evidence only; no media access"}\n';return 0; }
        jq --argjson decoded "$(integrity_saved_decode_at)" --arg version "$SCRIPT_VERSION" '{scope:"Saved evidence only; no media or Docker access",scriptVersion:$version,reportedAt:.epoch,
         normalScanAt:(if .evidenceSchema==2 then (.lastRealScanAt // 0) else 0 end),decodeProgressAt:$decoded,
         evidenceStatus:(if .evidenceSchema!=2 then "LEGACY_UNCLASSIFIED" elif (.lastRealScanAt // 0)==0 then "AWAITING_NORMAL_SCAN" else "NORMAL_SCAN_RECORDED" end),
         coverageStatus:(.coverageStatus // "UNCLASSIFIED"),fullyVerified:(.coverage.fullyVerified // .progress.overall.verified // 0),knownFiles:(.coverage.knownFiles // .progress.overall.total // 0),
         sampledCurrent:(.coverage.sampledCurrent // 0),sampleRemaining:(.coverage.sampleRemaining // .coverage.knownFiles // 0),pendingVerification:(.coverage.pendingVerification // .progress.overall.awaitingVerification // 0),lastRun:.progress.run,
         recoveryEnabled,action:"Run/report success does not certify pending media. Scheduled scans retain guards; native replacement follows AUTO_RECOVERY_ENABLED."}' "$receipt";return $?;;
      --status) [[ ! -f "$STATUS_DIR/media_integrity_audit.json" ]] || jq . "$STATUS_DIR/media_integrity_audit.json";return 0;;
      --benchmark-workers) MAX_RUNTIME_SECONDS=300;MODE=benchmark;;
      --inventory-only) MODE=inventory;;
      --recovery-status) recovery_valid || return 1; jq --argjson enabled "$AUTO_RECOVERY_ENABLED" '{schema,workflow,recoveryEnabled:$enabled,actions:[.actions|to_entries[]|{id:.key,app:.value.app,path:.value.path,status:.value.status,reason:.value.reason,parentId:.value.parentId,fileId:.value.fileId,targets:.value.targets,selected:.value.selected.title,downloadId:.value.downloadId,replacementFiles:.value.replacementFiles,replacementVerifiedAt:.value.replacementVerifiedAt,verificationTargetAt:.value.verificationTargetAt,verificationDeadlineAt:.value.verificationDeadlineAt,attempts:.value.attempts,events:.value.events}]}' "$RECOVERY_FILE";return 0;;
      --dispatch-priority) priority_dispatch;return $?;;
      --priority-work) MAX_RUNTIME_SECONDS=$PRIORITY_RUNTIME_SECONDS;RECOVERY_MAX_SECONDS=120;MODE=priority;;
      --recovery-tick) PRIORITY_DISPATCH_ALLOW_GRAB=$RECOVERY_ALLOW_GRAB;RECOVERY_ALLOW_GRAB=false;MAX_RUNTIME_SECONDS=60;RECOVERY_MAX_SECONDS=20;MODE=tick;;
      --recover-only) MAX_RUNTIME_SECONDS=210;[[ "$AUTO_RECOVERY_ENABLED" == true ]] || { printf 'Automatic media recovery disabled; observation only.\n'; return 0; };MODE=recover;;
      '') ;;
      *) printf 'Unknown option; use --help.\n' >&2;return 2;;
    esac
    local command flag fd line kind program input libraries toolset started last_guard=0 last_log=0 reason status=OK failure=false event_fd
    local chunk_expected=0 chunk_bytes=0 checkpoint_rc=0 invocation_started worker_budget
    invocation_started=$(date +%s)
    RUN_REPORT_WRITTEN=false;INTEGRITY_ADMISSION_ONLY=false
    trap finish EXIT
    for command in docker jq flock timeout gzip base64 sha256sum find stat mountpoint pgrep iconv curl sync df; do command -v "$command" >/dev/null || { FAILURE_REASON="Required host command unavailable: $command";return 1; };done
    for flag in "$SAMPLE_MEDIA_SECONDS" "$SAMPLE_FILE_WALL_SECONDS" "$MAX_RUNTIME_SECONDS" "$VIDEO_THREADS" "$DECODER_MEMORY_MIB" "$SEGMENT_MEDIA_SECONDS" "$SEGMENT_WALL_SECONDS" "$FILE_SLICE_SECONDS" "$RECHECK_DAYS" "$MAX_STATE_BYTES"; do
        [[ "$flag" =~ ^[1-9][0-9]*$ ]] || return 2
    done
    [[ "$AUTO_RECOVERY_ENABLED" == true || "$AUTO_RECOVERY_ENABLED" == false ]] || return 2
    [[ "$GPU_SAMPLING_ENABLED" == true || "$GPU_SAMPLING_ENABLED" == false ]] || return 2
    for flag in "$RECOVERY_MAX_NEW_PER_RUN" "$RECOVERY_MAX_NEW_PER_WEEK" "$RECOVERY_WAIT_DAYS" "$RECOVERY_MAX_SECONDS"; do [[ "$flag" =~ ^[1-9][0-9]*$ ]] || return 2;done
    (( RECOVERY_MAX_NEW_PER_RUN<=8 && RECOVERY_MAX_NEW_PER_WEEK<=100 && RECOVERY_WAIT_DAYS<=90 && RECOVERY_MAX_SECONDS<=180 )) || return 2
    (( MAX_RUNTIME_SECONDS>=60 && MAX_RUNTIME_SECONDS<=14400 && VIDEO_THREADS<=8 && DECODER_MEMORY_MIB>=256 )) || return 2
    mountpoint -q "$VAULT_MOUNT" || {
        RUN_REPORT_WRITTEN=true
        printf 'Vault unavailable; no shadow state, scan or recovery started.\n' >&2
        local marker
        marker="/tmp/media-integrity-storage-failure-$(date +%F)"
        if [[ ! -e "$marker" && -x "$NOTIFY_BIN" ]] && media_ops_notify timeout 30 "$NOTIFY_BIN" -i alert -s 'Media Integrity Audit' -d 'Required vault storage unavailable' -m 'No audit or recovery was started. Persistent state was preserved; no media or Arr action was performed. Check the vault mount and next scheduled audit.'; then : >"$marker";fi
        return 1
    }
    [[ "$STATE_DIR" == "$VAULT_MOUNT"/cloud/logs/script/media_integrity_audit && ! -L "$STATE_DIR" && ! -L "$STATUS_DIR" ]] || return 1
    usr_ops_storage_prepare "$STATE_DIR" || return 1
    mkdir -p "$STATE_DIR" "$STATUS_DIR" || return 1
    for flag in "$LOG_FILE" "$STATE_DIR/state/notified.json" "$STATE_DIR/state/pending-notification.json" "$STATE_DIR/reports/latest-report.txt" "$RECOVERY_FILE" "$RECOVERY_PREVIOUS_FILE"; do [[ ! -L "$flag" ]] || return 1;done
    trap 'GUARD_REASON="Operator interruption";exit 143' INT TERM HUP
    if [[ "$MODE" == priority || "$MODE" == tick ]];then
        integrity_baseline_pending && { printf 'Scheduled baseline reservation active; priority work retained for next dispatch.\n';return 0; }
    fi
    exec 9>"$LOCK_FILE" || return 1
    if [[ "$MODE" == scan ]];then
        local admission_rc=0
        integrity_baseline_acquire || admission_rc=$?
        if ((admission_rc!=0));then
            if ((admission_rc==76));then printf 'Another scheduled baseline owns admission; this invocation deferred.\n';return 0;fi
            ((admission_rc==75)) || return "$admission_rc"
            TMP_DIR=$(mktemp -d /tmp/media-integrity-audit.XXXXXX) || return 1
            INTEGRITY_ADMISSION_ONLY=true
            load_state || return 1
            write_report DEFERRED 'Baseline admission deferred: another baseline is waiting or active worker exceeded the bounded admission wait; coverage retained, no scan completed'
            return 0
        fi
    else
        flock -n 9 || { printf 'Another media integrity audit is active; invocation deferred.\n';return 0; }
    fi
    usr_run_log_start "$STATE_DIR" || return 1
    TMP_DIR=$(mktemp -d /tmp/media-integrity-audit.XXXXXX) || return 1
    trap finish EXIT
    trap 'GUARD_REASON="Operator interruption";cancel_worker;exit 143' INT TERM HUP
    log INFO "Media Integrity Audit v$SCRIPT_VERSION started; mode=$MODE; scope=${LIBRARY_SUBDIRS[*]}; budget=${MAX_RUNTIME_SECONDS}s"
    if ! load_state; then write_report FAILED 'State invalid/unrecoverable; original state preserved and no scan started';return 1;fi
    if app_update_requested integrity;then write_report DEFERRED "Bazarr or coordinated Arr update requested; existing coverage and recovery state retained";return 0;fi
    # Hold discovery's existing shared appdata gate so intentional downtime
    # cannot be mistaken for missing native library evidence.
    local scope_gate
    exec {scope_gate}>"$ARR_BACKUP_GATE" || return 1
    if ! flock -s -n "$scope_gate";then
        exec {scope_gate}>&-
        INTEGRITY_ADMISSION_ONLY=true
        write_report DEFERRED 'Planned appdata maintenance active; native discovery and recovery deferred'
        return 0
    fi
    if ! integrity_discover_paths;then
        exec {scope_gate}>&-
        write_report DEFERRED 'Native media/download scope discovery unavailable; no scan or recovery started';return 0
    fi
    exec {scope_gate}>&-
    if ! jq -e --arg root "$MEDIA_HOST_ROOT" '.hostRoot==null or .hostRoot==$root' "$TMP_DIR/state.json" >/dev/null;then
        write_report DEFERRED 'Host media boundary changed; existing integrity evidence and recovery retained for review';return 0
    fi
    if [[ "$MODE" == scan || "$MODE" == priority || "$MODE" == benchmark ]];then
        md_budget "$MAX_RUNTIME_SECONDS" media_integrity_audit || return 1
        ((MD_WORK_SECONDS>=60)) || { INTEGRITY_ADMISSION_ONLY=true;write_report DEFERRED 'Protected maintenance imminent; verification retained for next schedule';return 0; }
        MAX_RUNTIME_SECONDS=$MD_WORK_SECONDS
        VIDEO_THREADS=$(( (VIDEO_THREADS+MD_WORK_FACTOR-1)/MD_WORK_FACTOR ))
        log INFO "Dynamic admission: budget=${MAX_RUNTIME_SECONDS}s; threads=$VIDEO_THREADS; $MD_BUDGET_REASON"
    fi
    if [[ "$MODE" != tick ]] && ! wait_for_scan_slot; then
        status=DEFERRED
        case "$GUARD_REASON" in *unavailable*|*unverified*|*stopped*|*symlinked*) status=FAILED;; esac
        write_report "$status" "$GUARD_REASON";[[ "$status" != FAILED ]];return $?
    fi
    if ! recovery_valid; then write_report FAILED 'Invalid/symlinked recovery journal; no scan or mutation started; recovery holds preserved';return 1;fi
    if [[ "$MODE" == recover ]]; then trap 'exit 143' INT TERM HUP;fi
    local recovery_tick_status=OK
    if [[ "$MODE" != inventory && "$MODE" != benchmark ]]; then
        if ! recovery_process; then recovery_tick_status=DEFERRED;RECOVERY_NOTE='Native recovery follow-up incomplete; original/library state remains Arr-managed. Exact job/checkpoints retained; no uncertain request replayed';fi
    fi
    if [[ "$MODE" == scan || "$MODE" == priority || "$MODE" == tick ]];then integrity_import_refresh || { RECOVERY_NOTE='New-import sampling evidence unavailable; existing library coverage and media retained';log WARNING 'Import priority evidence unavailable; normal library coverage retained'; };fi
    if [[ "$MODE" == tick ]];then
        printf '{"mode":"recovery_tick","inventoryComplete":false,"reason":"API-only recovery reconciliation; no inventory or decode was performed"}' >"$TMP_DIR/stats.json"
        if [[ "$recovery_tick_status" == OK ]];then write_report OK 'API-only recovery follow-up completed; priority verification dispatched independently when needed'
        else write_report DEFERRED "$RECOVERY_NOTE";fi
        priority_dispatch owned || log WARNING 'Priority recovery dispatch unavailable; pending work retained'
        return 0
    fi
    recovery_schedule || return 1
    integrity_import_plan || return 1
    if [[ "$MODE" == scan ]]; then
        formula1_audit_requests > "$TMP_DIR/formula1-followups.json" || return 1
    else
        printf '{}\n' > "$TMP_DIR/formula1-followups.json"
    fi
    if [[ "$MODE" == recover || "$MODE" == priority ]] && ! jq -e '.paths|length>0' "$TMP_DIR/recovery-schedule.json" >/dev/null;then
        write_report OK 'Bounded native recovery follow-up; no imported replacement awaiting decoder work';return $?
    fi
    while :;do
    local regular_runs=2 schedule_evidence="$TMP_DIR/native-scan-schedule.json"
    if media_schedule_policy native "${USER_SCRIPTS_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}" "$(date +%s)" media_integrity_audit >"$schedule_evidence";then
        regular_runs=$(jq -r .runsPerWeek "$schedule_evidence")
    fi
    WORKER_FINISHED=false;TRANSPORT_RC=0;failure=false;chunk_expected=0;chunk_bytes=0;GUARD_REASON=""
    toolset=$(timeout 12 docker exec --user 99:100 "$BAZARR_CONTAINER" sh -c \
      'set -e; command -v python3 >/dev/null; command -v ffprobe >/dev/null; command -v ffmpeg >/dev/null; command -v nice >/dev/null; command -v ionice >/dev/null; ffmpeg -version | sed -n "1p"; ffprobe -version | sed -n "1p"') || {
        write_report FAILED 'Bazarr tool runtime unavailable; no media file was checked';return 1; }
    local benchmark_fingerprint
    benchmark_fingerprint=$(printf '%s\n' "$toolset" "$(uname -r)" "$(docker inspect --format '{{.Image}}' "$BAZARR_CONTAINER")" "$(cat /sys/class/drm/renderD*/device/{vendor,device} 2>/dev/null)" "$(timeout 5 docker exec --user 99:100 "$BAZARR_CONTAINER" sh -c 'for p in /usr/lib/dri/iHD_drv_video.so /usr/lib/x86_64-linux-gnu/dri/iHD_drv_video.so /usr/local/lib/dri/iHD_drv_video.so;do [ ! -f "$p" ] || stat -c "%s:%Y" "$p";done')"|sha256sum|cut -d ' ' -f1)
    worker_budget=$((MAX_RUNTIME_SECONDS-($(date +%s)-invocation_started)))
    if ((worker_budget<60)); then write_report DEFERRED 'Preflight/recovery consumed the scan budget; coverage resumes on the next schedule';return 0;fi
    if [[ "$MODE" == recover ]];then worker_budget=$((worker_budget<75 ? worker_budget : 75));SEGMENT_WALL_SECONDS=30;FILE_SLICE_SECONDS=35;fi
    libraries=$(printf '%s\n' "${LIBRARY_SUBDIRS[@]}" | jq -Rsc 'split("\n")|map(select(length>0))')
    WORKER_TOKEN=$(cat /proc/sys/kernel/random/uuid)
    worker_control run "$VIDEO_THREADS" || { write_report DEFERRED 'Worker control unavailable; no decoder started';return 0; }
    input="$TMP_DIR/input.json"
    if [[ -f "$RECOVERY_FILE" ]]; then cp "$RECOVERY_FILE" "$TMP_DIR/recovery-input.json";else printf '{"schema":1,"actions":{}}' >"$TMP_DIR/recovery-input.json";fi
    jq -n --slurpfile state "$TMP_DIR/state.json" --slurpfile recovery "$TMP_DIR/recovery-input.json" --slurpfile schedule "$TMP_DIR/recovery-schedule.json" --slurpfile f1 "$TMP_DIR/formula1-followups.json" --arg root "$MEDIA_CONTAINER_ROOT" --arg hostRoot "$MEDIA_HOST_ROOT" \
      --argjson libraries "$libraries" --arg toolset "$toolset" --arg mode "$MODE" \
      --argjson runsPerWeek "$regular_runs" --argjson gpuEnabled "$GPU_SAMPLING_ENABLED" --argjson invocationBudget "$MAX_RUNTIME_SECONDS" --arg invocation "${OPS_RUN_ID:-${invocation_started}_$$}" --argjson invocationEpoch "$invocation_started" --arg token "$WORKER_TOKEN" --argjson sample "$SAMPLE_MEDIA_SECONDS" --argjson sampleWall "$SAMPLE_FILE_WALL_SECONDS" \
      --argjson targeted "$( [[ "$MODE" == recover || "$MODE" == priority ]] && printf true || printf false )" --argjson budget "$worker_budget" --argjson quick "$QUICK_PASS_MAX_SECONDS" --argjson threads "$VIDEO_THREADS" --argjson memory "$DECODER_MEMORY_MIB" \
      --argjson segment "$SEGMENT_MEDIA_SECONDS" --argjson wall "$SEGMENT_WALL_SECONDS" --argjson slice "$FILE_SLICE_SECONDS" \
      --arg fingerprint "$benchmark_fingerprint" --argjson recheck "$RECHECK_DAYS" --argjson settle "$SETTLE_SECONDS" --argjson max "$MAX_STATE_BYTES" \
      '{state:$state[0],config:{root:$root,hostRoot:$hostRoot,libraries:$libraries,toolset:$toolset,mode:$mode,
       scopeVerified:true,runsPerWeek:$runsPerWeek,gpuEnabled:$gpuEnabled,invocationBudgetSeconds:$invocationBudget,invocationId:$invocation,invocationEpoch:$invocationEpoch,sampling:true,sampleSeconds:$sample,sampleFileWallSeconds:$sampleWall,controlToken:$token,targeted:$targeted,budgetSeconds:$budget,quickBudgetSeconds:$quick,threads:$threads,memoryMiB:$memory,segmentSeconds:$segment,segmentWallSeconds:$wall,
       fileSliceSeconds:$slice,recheckDays:$recheck,settleSeconds:$settle,maxStateBytes:$max,formula1Followups:$f1[0],recoveryPriority:$schedule[0].paths,deepPriority:($schedule[0].deepPriority // $schedule[0].paths),newImports:($schedule[0].newImports // {}),importQueueSummary:($schedule[0].importQueueSummary // {}),benchmarkFingerprint:$fingerprint,evidencePaths:$schedule[0].evidencePaths,confirmationRanges:($schedule[0].confirmationRanges // {}),witnessOffsets:($schedule[0].witnessOffsets // {}),priorityDeadlines:($schedule[0].priorityDeadlines // {}),recheckAfter:($schedule[0].recheckAfter // {})}}' >"$input" || return 1
    program=$(worker_program) || return 1
    mkfifo "$TMP_DIR/events" || return 1
    (
      exec docker exec -i --user 99:100 "$BAZARR_CONTAINER" nice -n 15 ionice -c 2 -n 7 python3 -c "$program" "$WORKER_TOKEN" <"$input"
    ) >"$TMP_DIR/events" 2>"$TMP_DIR/worker.stderr" &
    WORKER_PID=$!
    exec {event_fd}<"$TMP_DIR/events"
    started=$(date +%s)
    WORKER_EVENT_PARTIAL=""
    local event_rc=0
    while :; do
        event_rc=0;read_worker_event line "$event_fd" || event_rc=$?
        if (( event_rc==0 )); then
            kind=$(jq -er .type <<<"$line" 2>/dev/null) || { failure=true;GUARD_REASON='Invalid worker protocol';cancel_worker;break; }
            case "$kind" in
              checkpoint)
                checkpoint_rc=0;save_checkpoint "$line" || checkpoint_rc=$?
                if (( checkpoint_rc==75 )); then GUARD_REASON='Operational-state export active; deferred with last committed checkpoint';cancel_worker
                elif (( checkpoint_rc!=0 )); then failure=true;GUARD_REASON='Checkpoint could not be committed; original state retained';cancel_worker;fi;;
              checkpoint-begin)
                chunk_expected=$(jq -r .length <<<"$line")
                if [[ ! "$chunk_expected" =~ ^[1-9][0-9]*$ ]] || (( chunk_expected>MAX_STATE_BYTES*2 )); then failure=true;GUARD_REASON='Invalid checkpoint length';cancel_worker;break;fi
                chunk_bytes=0;: >"$TMP_DIR/checkpoint.chunks.base64";;
              checkpoint-chunk)
                if (( chunk_expected<=0 )) || ! jq -e '(.data|type)=="string" and (.data|length)>0 and (.data|length)<=65536' <<<"$line" >/dev/null; then failure=true;GUARD_REASON='Invalid checkpoint chunk';cancel_worker;break;fi
                printf '%s\n' "$line" | jq -jr .data >>"$TMP_DIR/checkpoint.chunks.base64"
                chunk_bytes=$((chunk_bytes+$(jq '.data|length' <<<"$line")))
                if (( chunk_bytes>chunk_expected )); then failure=true;GUARD_REASON='Checkpoint transport overrun';cancel_worker;break;fi;;
              checkpoint-end)
                printf '%s\n' "$line" | jq .stats >"$TMP_DIR/checkpoint.stats.json"
                checkpoint_rc=0
                if (( chunk_bytes!=chunk_expected || chunk_expected<=0 )); then checkpoint_rc=1
                else commit_checkpoint "$TMP_DIR/checkpoint.chunks.base64" "$TMP_DIR/checkpoint.stats.json" || checkpoint_rc=$?;fi
                if (( checkpoint_rc==75 )); then GUARD_REASON='Operational-state export active; deferred with last committed checkpoint';cancel_worker
                elif (( checkpoint_rc!=0 )); then failure=true;GUARD_REASON='Incomplete/uncommitted chunked checkpoint';cancel_worker;fi
                chunk_expected=0;chunk_bytes=0;;
              heartbeat) ;;
              complete) printf '%s\n' "$line" | jq .stats >"$TMP_DIR/stats.json";WORKER_FINISHED=true;;
              failure) failure=true;GUARD_REASON=$(jq -r .reason <<<"$line");;
              transport) TRANSPORT_RC=$(jq -r .code <<<"$line");break;;
              *) failure=true;GUARD_REASON='Unknown worker protocol event';cancel_worker;break;;
            esac
        elif (( event_rc==2 )); then failure=true;GUARD_REASON="Incomplete or oversized worker frame; media evidence unchanged";cancel_worker;break
        elif (( event_rc==1 )); then break;fi
        if (( $(date +%s)-last_guard>=15 )); then
            last_guard=$(date +%s)
            if (( last_guard-last_log>=600 )) && [[ -f "$TMP_DIR/stats.json" ]]; then
                log INFO "Checkpoint: $(jq -r '"quick="+((.quickPassed // 0)|tostring)+"; sampled="+((.sampleFilesPassed // 0)|tostring)+"; sample-ranges="+((.sampleRangesPassed // 0)|tostring)+"; ranges="+((.segmentsPassed // 0)|tostring)+"; cycles="+((.cyclesCompleted // 0)|tostring)' "$TMP_DIR/stats.json")"
                last_log="$last_guard"
            fi
            local previous_guard="$GUARD_REASON" control_mode=run control_threads="$VIDEO_THREADS"
            if app_update_requested integrity;then
                GUARD_REASON='Coordinated application update requested; committed coverage retained'
                log INFO "$GUARD_REASON";cancel_worker
            elif ! workload_guard;then
                control_mode=pause
                [[ "$previous_guard" == "$GUARD_REASON" ]] || log INFO "Decode paused within remaining run budget: $GUARD_REASON"
            elif [[ -n "$previous_guard" ]];then log INFO 'Decode resumed within original run deadline';fi
            [[ "${WORKLOAD_THROTTLED:-false}" != true ]] || control_threads=1
            if [[ "$GUARD_REASON" != 'Coordinated application update requested;'* ]] && ! worker_control "$control_mode" "$control_threads";then log INFO 'Worker/container control unavailable; retaining committed progress';cancel_worker;fi
        fi
        if (( $(date +%s)-started>MAX_RUNTIME_SECONDS+90 )); then failure=true;GUARD_REASON='Worker exceeded supervisor deadline; cancellation requested';cancel_worker;break;fi
    done
    exec {event_fd}<&-
    if [[ "$WORKER_FINISHED" != true ]]; then cancel_worker;fi
    local wait_count=0
    while kill -0 "$WORKER_PID" 2>/dev/null && (( wait_count<20 )); do sleep 0.5;wait_count=$((wait_count+1));done
    if kill -0 "$WORKER_PID" 2>/dev/null; then kill "$WORKER_PID" 2>/dev/null || true; sleep 1;kill -KILL "$WORKER_PID" 2>/dev/null || true;fi
    wait "$WORKER_PID" 2>/dev/null || TRANSPORT_RC=$?
    WORKER_PID=""
    worker_control remove 1 || true
    # Planned container maintenance may terminate docker exec before the next
    # guard poll. Recheck dependencies before classifying that as a script fault.
    if [[ -z "$GUARD_REASON" && ( "$WORKER_FINISHED" != true || "$TRANSPORT_RC" != 0 ) ]]; then workload_guard || true;fi
    if [[ "$failure" == true ]] || jq -e '.failed==true' "$TMP_DIR/stats.json" >/dev/null 2>&1; then
        status=FAILED;reason="${GUARD_REASON:-Worker failed; last completed checkpoint retained}"
    elif [[ -n "$GUARD_REASON" ]]; then status=DEFERRED;reason="$GUARD_REASON"
    elif [[ "$WORKER_FINISHED" != true || "$TRANSPORT_RC" != 0 ]]; then
        status=FAILED;reason='Worker interrupted/unavailable without maintenance evidence; last completed checkpoint retained'
    else
        reason=$(jq -r '.reason // "Completed scan slice"' "$TMP_DIR/stats.json")
        if jq -e '(.actionableFindings // .activeFindings)>0 or .inventoryErrors>0 or (.inventoryComplete!=true and (.targeted // false)!=true)' "$TMP_DIR/stats.json" >/dev/null; then status=WARNING;fi
        [[ "$MODE" != inventory ]] || status=INVENTORY_ONLY
    fi
    if [[ "$MODE" == scan && "$status" == DEFERRED ]] && (( $(date +%s)-invocation_started<MAX_RUNTIME_SECONDS-120 ));then
        case "$GUARD_REASON" in
          'Backup/maintenance lock active:'*|'Bazarr stopped or exact media bind mount unverified'|'Bazarr inspection unavailable'|'Bazarr maintenance lease active/unverified')
            log INFO "Decoder interrupted by maintenance; preserving coverage and waiting within original deadline: $GUARD_REASON"
            if wait_for_scan_slot;then
                load_state || { status=FAILED;reason='Committed restart checkpoint could not be validated';break; }
                rm -f "$TMP_DIR/events"
                log INFO 'Decoder runtime available again; resuming committed sampling/decode progress'
                continue
            fi;;
        esac
    fi
    break
    done
    if [[ ( "$MODE" == recover || "$MODE" == priority ) && "$status" != FAILED ]];then
        RECOVERY_ALLOW_GRAB=false;RECOVERY_MAX_SECONDS=20;recovery_process || RECOVERY_NOTE='Replacement verification follow-up incomplete; exact job remains protected'
    fi
    write_report "$status" "$reason" || return 1
    [[ "$status" != FAILED ]]
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi

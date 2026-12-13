#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="3.13.1"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'media_torrent_management.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Prepare completed torrents and move them into their final library locations.
# WORKFLOW: Discover sources and destination storage; prove eligible completion; rename/filter
#   before rsync; journal resumable movement; publish totals; check VueTorrent.
# SAFETY LIMITS: Preserve active or unverified work; honour Mover and coordination guards; same
#   destination filenames use rsync replacement rules.
# COORDINATION: Use qBittorrent completion evidence and discovered mounts; publish console
#   outcomes and movement receipts for media_stack_report.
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

torrent_discover_paths() {
    md_role qbittorrent QBIT_CONTAINER || return 1
    VUETORRENT_TARGET="";VUETORRENT_DIR="";VUETORRENT_PATH_REASON=""
    local paths
    paths=$(pd_query qbittorrent "${QBIT_CONTAINER:-qbittorrent}") || { pd_error "$paths";return 1; }
    COMPLETE_DIR=$(jq -er .paths.complete_root.host <<<"$paths") || return 1
    SRC_DIR=$(dirname "$COMPLETE_DIR")
    QBIT_CONTAINER_ROOT=$(jq -er .paths.data_root.native <<<"$paths") || return 1
    QBIT_HOST_ROOT=$(jq -er .paths.data_root.host <<<"$paths") || return 1
    if [[ $(jq -r '.paths.webui.host // ""' <<<"$paths") != "" ]];then
        VUETORRENT_TARGET=$(jq -r .paths.webui.host <<<"$paths");VUETORRENT_DIR=$(dirname "$VUETORRENT_TARGET")
    else VUETORRENT_PATH_REASON=$(jq -r '.webuiUnsupported // "Alternate WebUI location unavailable"' <<<"$paths");fi
    mkdir -p "$TRANSFER_STATE_DIR" || return 1
    pd_record "$TRANSFER_STATE_DIR/path-discovery.json" qbittorrent "$paths"
}

clearLog=true

###############################################################################
# Data Management
#
# PURPOSE
# -------
# Process completed qBittorrent downloads and move them into their final
# Plex library locations.
#
# Workflow:
#
#   qBittorrent
#       |
#       +-- complete/
#       |     |
#       |     +-- ポルノ/
#       |     |
#       |     +-- <configured private performer categories>/
#       |
#       +-- incomplete/
#
#
# Processing:
#
#   1. Validate completed-download category layout.
#   2. Remove unwanted files at the completed-download source.
#   3. Normalize clear JAV release codes for Jav18 before rsync.
#   4. Move ポルノ content to its destination.
#   5. Move private performer categories to their individual destinations.
#   6. Refresh VueTorrent on its separate weekly cadence.
#
# uses incoming-file replacement, source cleanup before renaming, per-payload
# Mover checks, validated WebUI staging and a console-only run summary.
# recognizes leading release codes, numeric studio prefixes and multipart
# names locally. No metadata scraping, original-name archive or extra schedule.
# Uncertain codes, mixed IDs and excerpts retain their names; non-video assets
# keep the existing literal cleanup rules.
# applies the same immediate, per-payload policy to both category phases.
# Run with --help for console-only usage; no notification emails are sent.
# Interrupted moving phases resume only with a saved immutable-source manifest,
# current completion proof and unchanged routing; other outcomes require review.
# Space preflight uses the destination primary pool/allowed disks, not shfs totals.
# A bounded 35-day movement receipt supplies weekly media_stack_report totals;
# destination growth is logical bytes after replacement, not physical allocation.
#
#
# SAFETY
# ------
# - The incomplete directory is never scanned or modified.
# - Only explicitly configured qBittorrent categories are processed.
# - Unknown non-empty categories stop the script before anything is moved.
# - Incoming same-name files replace destination files through rsync.
# - A healthy API is required. Empty torrent lists permit immediate orphan transfer.
# - Active/incomplete/seeding payload units are retained without blocking siblings.
# - Completed-folder location is trusted for unregistered payloads in both phases.
# - No age/stability wait applies; this cannot prove an orphan file is complete.
# - No duplicate suffixes, original-file copies or media hashing are used.
# - Same-name replacements use rsync temporary files, not in-place writes.
# - VueTorrent is updated only after successful data processing.
#
#
# REQUIREMENTS
# ------------
# Intended for Unraid User Scripts.
#
###############################################################################

# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="media_torrent_management"
# shellcheck shell=bash
# Shared operational logs, notifications and execution receipts.
usr_ops_now_ms() {
    local stamp="${EPOCHREALTIME:-}"
    if [[ "$stamp" =~ ^[0-9]+\.[0-9]{6}$ ]];then stamp=${stamp/./};printf '%s\n' "${stamp:0:${#stamp}-3}"
    else stamp=$(date +%s%N) || return 1;printf '%s\n' "${stamp:0:${#stamp}-6}";fi
}

usr_ops_log_line() {
    local level="${1^^}" phase="$2" message="$3" line LC_ALL=C
    case "$level" in WARN) level=WARNING;; ERR|FATAL) level=ERROR;; NOTICE) level=INFO;; esac
    message=${message//$'\r'/};message=${message//$'\n'/ | }
    printf -v line '%s | %s | %s | run=%s | phase=%s | %s' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$OPS_SCRIPT_ID" "${OPS_RUN_ID:-$$}" "$phase" "$message"
    if ((${#line}>4096));then line="${line:0:4050} ... [truncated]";fi
    printf '%s\n' "$line"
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
    usr_ops_supervise "$0";exit $?
fi
# END SCHEDULED EXECUTION SUPERVISOR
set -uo pipefail

umask 0002


###############################################################################
# CONFIGURATION
###############################################################################

# ---------------------------------------------------------------------------
# Source / destination
# ---------------------------------------------------------------------------

SRC_DIR=""
COMPLETE_DIR=""

DEST_DIR="/mnt/user/secure"

PORN_CATEGORY="ポルノ"
PORN_DEST="${DEST_DIR}/ポルノ"

PRIVATE_DEST_ROOT="${DEST_DIR}/プライベート"


# ---------------------------------------------------------------------------
# qBittorrent private categories
#
# These are treated as an explicit whitelist.
#
# A matching source category:
#
#   complete/Ai.Kano.叶爱/
#
# is moved into:
#
#   /mnt/user/secure/プライベート/Ai.Kano.叶爱/
#
# Unknown non-empty categories are NOT processed.
# ---------------------------------------------------------------------------

PRIVATE_CATEGORIES=(
    "Ai.Kano.叶爱"
    "Aika.Yumeno.夢乃あいか"
    "Akari.Niimura.新村あかり"
    "Ena.Satsuki.沙月恵奈"
    "Karen.Yuzuriha.楪カレン"
    "Sora.Amakawa.天川そら"
    "Sui.Twinkle.月野江すい"
    "Yui.Tenma.天馬ゆい"
)


# ---------------------------------------------------------------------------
# Unknown category handling
#
# true:
#   Stop processing if an unexpected non-empty category is found.
#
# false:
#   Log the unknown category and leave it untouched.
#
# Recommended: true
# ---------------------------------------------------------------------------

FAIL_ON_UNKNOWN_CATEGORY=true


# ---------------------------------------------------------------------------
# Ownership / permissions
#
# Directories:
#   2775 = rwxrwsr-x
#
# Files:
#   0664 = rw-rw-r--
#
# Media files do not need executable permissions.
# ---------------------------------------------------------------------------

OWN_USER="nobody"
OWN_GROUP="users"

DIR_MODE="2775"
FILE_MODE="0664"


# ---------------------------------------------------------------------------
# Filename cleanup
#
# These strings are removed literally wherever they occur in a filename or
# directory name.
#
# "ch" is intentionally NOT included here.
#
# It receives special handling later:
#
#   12345ch       -> 12345
#   ABC-123ch     -> ABC-123
#   teacher       -> teacher
#   archive       -> archive
#
# This avoids globally deleting "ch" from legitimate words.
# ---------------------------------------------------------------------------

RENAME_LITERALS=(
    "hhd800.com@"
    "gg5.co@"
    "-C_GG5"
    "uncensored"
    "-C_X1080X"
    "4k688.com@"
    "-LTX"
)


# ---------------------------------------------------------------------------
# Unwanted file extensions
#
# Extensions are matched case-insensitively.
# Do not include the leading dot.
# ---------------------------------------------------------------------------

UNWANTED_EXTS=(
    "url"
    "html"
    "mht"
    "gif"
    "txt"
    "rar"
    "apk"
    "jpg"
)


# ---------------------------------------------------------------------------
# Exact unwanted filenames
# ---------------------------------------------------------------------------

UNWANTED_NAMES=(
    "18+游戏大全(996gg.cc)-七龍珠H版-三國志H版-三國群淫傳等.mp4"
)


# ---------------------------------------------------------------------------
# VueTorrent
#
# VueTorrent remains part of this script intentionally.
#
# It is updated only after every data-processing phase succeeds.
# ---------------------------------------------------------------------------

VUETORRENT_DIR=""
VUETORRENT_TARGET=""
VUETORRENT_REPO="https://github.com/VueTorrent/VueTorrent.git"
VUETORRENT_BRANCH="latest-release"
VUETORRENT_CLONE_TIMEOUT=300
# Console output only. Small durable recovery checkpoints are state, not logs.
TRANSFER_STATE_DIR="${TRANSFER_STATE_DIR:-/mnt/vault/cloud/logs/script/media_torrent_management/state}"
QBIT_API_URL="${QBIT_API_URL:-https://qbittorrent.taila4be9.ts.net}"
QBIT_RESOLVE="${QBIT_RESOLVE:-qbittorrent.taila4be9.ts.net:443:100.64.251.79}"
QBIT_CONTAINER_ROOT=""
QBIT_HOST_ROOT=""
QBIT_HEADERS_FILE="${QBIT_HEADERS_FILE:-/mnt/vault/cloud/logs/script/docker_service_watchdog/probe-auth/qbittorrent.headers}"
QBIT_RUNTIME=""
QBIT_API_UNAVAILABLE=false


# ---------------------------------------------------------------------------
# Runtime / locking
# ---------------------------------------------------------------------------

LOCK_FILE="/tmp/media_torrent_management.lock"

LOG_MIN_LEVEL="info"


###############################################################################
# RUNTIME STATE
###############################################################################

START_TS=$(date +%s)

RENAME_SED_ARGS=()
RUN_TRANSFERRED_FILES=0
RUN_TRANSFERRED_BYTES=0
RUN_REPLACED_DEST_BYTES=0
RUN_METRICS_INCOMPLETE=false
MOVEMENT_READY=false
TORRENT_STATUS_DIR="${TORRENT_STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}"
RUN_RENAMED_FILES=0
RUN_RENAMED_DIRS=0
RUN_REMOVED_FILES=0
RUN_REMOVED_BYTES=0
RUN_SOURCE_REPLACEMENTS=0
RUN_DEST_REPLACEMENTS=0
RUN_RETAINED_PAYLOADS=0
RUN_WEBUI_RESULT="not checked"


###############################################################################
# LOGGING / RUNTIME HELPERS
###############################################################################



log() {
    local level="${1:-info}"
    shift || true

    local msg="$*"
    local rank_level
    local rank_min

    case "$level" in
        debug)
            rank_level=10
            ;;
        info)
            rank_level=20
            ;;
        warn|warning)
            rank_level=30
            level="warn"
            ;;
        err|error)
            rank_level=40
            level="error"
            ;;
        crit|critical)
            rank_level=50
            level="crit"
            ;;
        *)
            rank_level=20
            level="info"
            ;;
    esac

    case "$LOG_MIN_LEVEL" in
        debug)
            rank_min=10
            ;;
        info)
            rank_min=20
            ;;
        warn|warning)
            rank_min=30
            ;;
        err|error)
            rank_min=40
            ;;
        crit|critical)
            rank_min=50
            ;;
        *)
            rank_min=10
            ;;
    esac

    (( rank_level < rank_min )) && return 0

    case "$level" in
        error|warn|crit) usr_ops_log_line "$level" transfer "$msg" >&2;;
        *) usr_ops_log_line "$level" transfer "$msg";;
    esac
}


elapsed() {
    local start="$1"

    echo $(( $(date +%s) - start ))
}


format_runtime() {
    local secs="$1"

    printf '%dh %dm %ds' \
        $((secs / 3600)) \
        $(((secs % 3600) / 60)) \
        $((secs % 60))
}


# One bounded rolling receipt; payload names and private paths are not exported.
torrent_movement_publish() {
    local status="$1" now file tmp id
    [[ "$MOVEMENT_READY" == true ]] || return 0
    [[ "$TORRENT_STATUS_DIR" != /mnt/vault/* ]] || mountpoint -q /mnt/vault || return 1
    [[ -d "$TORRENT_STATUS_DIR" && ! -L "$TORRENT_STATUS_DIR" ]] || return 1
    file="$TORRENT_STATUS_DIR/media_torrent_management.json";[[ ! -L "$file" ]] || return 1
    if [[ -e "$file" ]];then
        (( $(stat -c %s "$file")<=8388608 )) && jq -e '.schema==1 and .name=="media_torrent_management" and (.runs|type)=="array"' "$file" >/dev/null 2>&1 || return 1
    fi
    now=$(date +%s);id="${OPS_RUN_ID:-${START_TS}_$$}"
    tmp=$(mktemp "$TORRENT_STATUS_DIR/.torrent-movement.XXXXXX") || return 1
    if [[ -f "$file" ]];then cp "$file" "$tmp" || { rm -f "$tmp";return 1; };else printf '{"schema":1,"name":"media_torrent_management","runs":[]}' >"$tmp";fi
    if jq --arg id "$id" --arg status "$status" --arg web "$RUN_WEBUI_RESULT" --arg version "$SCRIPT_VERSION" --argjson started "$START_TS" --argjson now "$now" \
      --argjson files "$RUN_TRANSFERRED_FILES" --argjson bytes "$RUN_TRANSFERRED_BYTES" --argjson replaced "$RUN_REPLACED_DEST_BYTES" --argjson partial "$RUN_METRICS_INCOMPLETE" \
      --argjson removed "$RUN_REMOVED_BYTES" --argjson retained "$RUN_RETAINED_PAYLOADS" --argjson replacements "$RUN_DEST_REPLACEMENTS" '
      .trackingSince //= $now | .epoch=$now | .scriptVersion=$version | .status=$status |
      .runs=([.runs[]|select(.id!=$id and .epoch>=$now-35*86400 and .epoch<=$now+300)]+[{id:$id,startedAt:$started,epoch:$now,status:$status,files:$files,bytes:$bytes,replacedDestinationBytes:$replaced,logicalDestinationChangeBytes:($bytes-$replaced),removedUnwantedBytes:$removed,replacements:$replacements,retainedPayloads:$retained,partialTransferUncounted:$partial,webUI:$web}]|sort_by(.epoch)) |
      if (.runs|length)>512 then .droppedBeforeEpoch=([(.droppedBeforeEpoch // 0),.runs[-513].epoch]|max)|.runs=.runs[-512:] else . end |
      .scope="Confirmed completed payload transfers; partial units excluded. Logical destination change is not physical allocated space."' "$tmp" >"$tmp.next" &&
       chmod 600 "$tmp.next" && sync -f "$tmp.next" && mv -f "$tmp.next" "$file";then rm -f "$tmp";return 0;fi
    rm -f "$tmp" "$tmp.next";return 1
}
torrent_movement_cleanup() {
    local rc=$? status=OK
    ((rc==0)) || status=FAILED
    [[ "$RUN_WEBUI_RESULT" != *failed* || "$status" != OK ]] || status=WARNING
    torrent_movement_publish "$status" || log warn 'Movement totals could not be published; prior receipt retained; completed transfers are unchanged'
    [[ -z "$QBIT_RUNTIME" ]] || rm -rf -- "$QBIT_RUNTIME"
    return "$rc"
}

finish() {
    local code="${1:-0}"
    shift || true

    local message="$*"
    local runtime_seconds
    local runtime

    runtime_seconds=$(elapsed "$START_TS")
    runtime=$(format_runtime "$runtime_seconds")

    if (( code == 0 )); then
        log info "$message (Runtime: $runtime)"
    else
        log error "$message (Runtime: $runtime)"
    fi

    log info "SUMMARY: transferred=$RUN_TRANSFERRED_FILES file(s)/$(human_readable "$RUN_TRANSFERRED_BYTES"); renamed=$RUN_RENAMED_FILES file(s)/$RUN_RENAMED_DIRS directory(s); removed=$RUN_REMOVED_FILES unwanted file(s)/$(human_readable "$RUN_REMOVED_BYTES"); same-name replacements: source=$RUN_SOURCE_REPLACEMENTS destination=$RUN_DEST_REPLACEMENTS; observed retained payloads=$RUN_RETAINED_PAYLOADS; VueTorrent=$RUN_WEBUI_RESULT. Transfer totals cover completed payloads; partial failed transfers are not counted."
    exit "$code"
}


###############################################################################
# VALIDATION HELPERS
###############################################################################

require_commands() {
    local missing=()
    local cmd

    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done

    if (( ${#missing[@]} > 0 )); then
        log error "Missing required command(s): ${missing[*]}"
        return 1
    fi

    return 0
}


array_contains() {
    local wanted="$1"
    shift || true

    local item

    for item in "$@"; do
        [[ "$item" == "$wanted" ]] && return 0
    done

    return 1
}


has_files() {
    local dir="$1"

    [[ -d "$dir" ]] || return 1

    find "$dir" \
        -type f \
        -print -quit 2>/dev/null |
        grep -q .
}


validate_configuration() {
    local category

    if [[ -z "$SRC_DIR" || "$SRC_DIR" == "/" ]]; then
        log error "Invalid SRC_DIR: '$SRC_DIR'"
        return 1
    fi

    if [[ -z "$DEST_DIR" || "$DEST_DIR" == "/" ]]; then
        log error "Invalid DEST_DIR: '$DEST_DIR'"
        return 1
    fi

    if [[ "$SRC_DIR" == "$DEST_DIR" ]]; then
        log error "SRC_DIR and DEST_DIR cannot be identical"
        return 1
    fi

    if [[ ! -d "$SRC_DIR" ]]; then
        log error "Source directory does not exist: $SRC_DIR"
        return 1
    fi

    if [[ ! -d "$DEST_DIR" ]]; then
        log error "Destination directory does not exist: $DEST_DIR"
        return 1
    fi

    if ! id "$OWN_USER" >/dev/null 2>&1; then
        log error "Configured user does not exist: $OWN_USER"
        return 1
    fi

    if ! grep -q "^${OWN_GROUP}:" /etc/group; then
        log error "Configured group does not exist: $OWN_GROUP"
        return 1
    fi

    for category in "${PRIVATE_CATEGORIES[@]}"; do

        if [[ "$category" == "$PORN_CATEGORY" ]]; then
            log error \
                "Private category '$category' conflicts with PORN_CATEGORY"
            return 1
        fi

    done

    return 0
}


###############################################################################
# FILE HELPERS
###############################################################################

filesize() {
    local file="$1"

    [[ -f "$file" ]] || {
        echo 0
        return 0
    }

    stat -c '%s' -- "$file" 2>/dev/null || echo 0
}


human_readable() {
    local bytes="${1:-0}"

    if [[ -z "$bytes" || "$bytes" -eq 0 ]]; then
        printf '0B'
        return 0
    fi

    numfmt \
        --to=iec-i \
        --suffix=B \
        --format='%.1f' \
        "$bytes"
}


remove_empty_dirs() {
    local dir="$1"

    [[ -d "$dir" ]] || return 0

    find "$dir" \
        -mindepth 1 \
        -depth \
        -type d \
        -empty \
        -delete 2>/dev/null || true
}


###############################################################################
# CATEGORY VALIDATION
###############################################################################

is_known_category() {
    local category="$1"

    if [[ "$category" == "$PORN_CATEGORY" ]]; then
        return 0
    fi

    array_contains "$category" "${PRIVATE_CATEGORIES[@]}"
}


validate_complete_layout() {
    local entry
    local name
    local unknown_count=0

    [[ -d "$COMPLETE_DIR" ]] || return 0

    log info "VALIDATE: checking completed-download category layout"

    while IFS= read -r -d '' entry; do

        name=$(basename -- "$entry")

        #######################################################################
        # Files directly under complete/ are unclassified
        #######################################################################

        if [[ -f "$entry" ]]; then

            log error \
                "VALIDATE: unclassified file directly under complete/: '$name'"

            ((unknown_count++))
            continue
        fi


        #######################################################################
        # Known category directory
        #######################################################################

        if [[ -d "$entry" ]] && is_known_category "$name"; then
            log debug "VALIDATE: known category '$name'"
            continue
        fi


        #######################################################################
        # Unknown empty directories are harmless
        #######################################################################

        if [[ -d "$entry" ]] && ! has_files "$entry"; then

            log debug \
                "VALIDATE: ignoring unknown empty directory '$name'"

            continue
        fi


        #######################################################################
        # Unknown non-empty category
        #######################################################################

        log error \
            "VALIDATE: unknown non-empty category '$name'"

        ((unknown_count++))

    done < <(
        find "$COMPLETE_DIR" \
            -mindepth 1 \
            -maxdepth 1 \
            -print0 2>/dev/null
    )

    if (( unknown_count > 0 )); then

        if [[ "$FAIL_ON_UNKNOWN_CATEGORY" == "true" ]]; then

            log error \
                "VALIDATE: found $unknown_count unclassified item(s); refusing to process completed downloads"

            return 1

        fi

        log warn \
            "VALIDATE: found $unknown_count unclassified item(s); they will remain untouched"
    fi

    return 0
}


###############################################################################
# FILENAME NORMALIZATION
###############################################################################

escape_sed_literal() {
    local value="$1"

    printf '%s' "$value" |
        sed \
            -e 's/[][\\.^$*+?(){}|]/\\&/g' \
            -e 's,/,\\/,g'
}


build_rename_rules() {
    local literal
    local escaped

    RENAME_SED_ARGS=()

    for literal in "${RENAME_LITERALS[@]}"; do

        escaped=$(escape_sed_literal "$literal")

        RENAME_SED_ARGS+=(
            -e "s/${escaped}//g"
        )

    done

    ###########################################################################
    # Special release-code handling
    #
    # Remove lowercase "ch" only when it immediately follows a digit.
    #
    # Examples:
    #
    #   12345ch       -> 12345
    #   ABC-123ch     -> ABC-123
    #   123ch1080p    -> 123-1080p
    #
    # Normal words containing "ch" remain untouched.
    ###########################################################################

    RENAME_SED_ARGS+=(
        -e 's/([0-9])ch([0-9])/\1-\2/g'
        -e 's/([0-9])ch/\1/g'
    )
}


# The installed Jav18 agent searches a release ID derived from Plex's name.
# Normalize only a clear leading ID; never infer identity from a title alone.
# Used for completed payloads, not a recurring walk of existing libraries.
jav_release_name() {
    local value="$1" mode="${2:-directory}" stem="$1" extension="" prefix number tail upper part=""
    local code='^([0-9]{0,3}[A-Za-z]{2,8}|[Tt]38)[ ._+-]*([0-9]{2,5})([^0-9]|$)'
    local head='^([0-9]{0,3}[A-Za-z]{2,8}|[Tt]38)[ ._+-]*[0-9]{2,5}'
    local other='(^|[^A-Za-z0-9])([0-9]{0,3}[A-Za-z]{2,8}|[Tt]38)[ ._+-]*[0-9]{2,5}([^0-9]|$)'
    if [[ "$mode" == file ]];then
        extension="${value##*.}";extension="${extension,,}"
        case "$extension" in mp4|mkv|avi|wmv|m4v|mov|ts) stem="${value%.*}";;*) return 1;;esac
        extension=".$extension"
    fi
    # Common advertiser wrappers are recognized structurally, without adding
    # every new domain to the keyword list. Other embedded text is untouched.
    if [[ "$stem" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,}@(.+)$ ]];then stem="${BASH_REMATCH[1]}";fi
    [[ "$stem" =~ $code ]] || return 1
    prefix="${BASH_REMATCH[1]^^}";number="${BASH_REMATCH[2]}"
    case "$prefix" in SCENE|PART|DISC|DISK|VIDEO|MOVIE|SAMPLE|TRAILER|CLIP|JAVWITHSUBS|FC|HDR|HEVC|XVID) return 1;;esac
    # Keep leading zeroes: they can be part of the actual catalogue ID.
    if [[ "$stem" =~ $head ]];then tail="${stem:${#BASH_REMATCH[0]}}";else return 1;fi
    upper="${tail^^}"
    [[ ! "$upper" =~ \.DUP[0-9]+ ]] || return 1
    # Multiple releases and scene excerpts cannot become one full-release ID.
    [[ ! "$upper" =~ (^|[^A-Z])SCENE[[:space:]_.+-]*[0-9]+ ]] || return 1
    # An attached letter may identify a different edition/part. Keep it rather
    # than guessing. The established ch suffix remains ordinary junk cleanup.
    [[ ! "$tail" =~ ^[A-Za-z] ]] || return 1
    # Bare part/edition suffixes are ambiguous; do not erase their identity.
    [[ ! "$upper" =~ ^[[:space:]_.+-]+([ABD]|[0-9]{1,2})($|[[:space:]_.+-]) ]] || return 1
    if [[ "$upper" =~ (^|[^A-Z])(CD|DISC|DISK|PART|PT)[[:space:]_.-]*([0-9]{1,2})([^0-9]|$) ]];then
        part=$((10#${BASH_REMATCH[3]}));((part>0)) || return 1
        upper="${upper/"${BASH_REMATCH[0]}"/ }"
        part=" - cd$part"
    fi
    [[ ! "$upper" =~ $other ]] || return 1
    printf '%s-%s%s%s' "$prefix" "$number" "$part" "$extension"
}

clean_name() {
    local value="$1" mode="${2:-directory}" cleaned
    cleaned=$(printf '%s' "$value" | sed -E "${RENAME_SED_ARGS[@]}") || return 1
    # Old duplicate suffixes on incoming payloads return to the original name;
    # rsync then applies the same incoming-file replacement policy.
    if [[ "$mode" == file && "$cleaned" =~ ^(.+)\.(mp4|mkv|avi|wmv|m4v|mov|ts)\.dup[1-9][0-9]*$ ]];then
        cleaned="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
    elif [[ "$mode" == file && "$cleaned" =~ ^(.+)\.dup[1-9][0-9]*\.(mp4|mkv|avi|wmv|m4v|mov|ts)$ ]];then
        cleaned="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
    fi
    jav_release_name "$cleaned" "$mode" || printf '%s' "$cleaned"
}


# Merge colliding source directories using moves, without copying their media.
# Incoming regular files win; directory/file conflicts and links are retained.
merge_rename_directory() {
    local src="$1" dest="$2" entry target
    [[ -d "$src" && -d "$dest" && ! -L "$src" && ! -L "$dest" ]] || return 1
    while IFS= read -r -d '' entry;do
        target="$dest/${entry##*/}"
        [[ ! -L "$entry" && ! -L "$target" ]] || return 1
        if [[ -d "$entry" && -d "$target" ]];then
            merge_rename_directory "$entry" "$target" || return 1
        elif [[ -d "$entry" ]];then
            [[ ! -e "$target" ]] || return 1
            mv -T -- "$entry" "$target" || return 1
        elif [[ -f "$entry" ]];then
            [[ ! -e "$target" || -f "$target" ]] || return 1
            [[ ! -f "$target" ]] || RUN_SOURCE_REPLACEMENTS=$((RUN_SOURCE_REPLACEMENTS+1))
            mv -fT -- "$entry" "$target" || return 1
        else return 1
        fi
    done < <(find "$src" -mindepth 1 -maxdepth 1 -print0)
    rmdir -- "$src"
}

normalize_names() {
    local root="$1" entry old_name new_name new_path renamed_files=0 renamed_dirs=0
    [[ -d "$root" ]] || return 0
    log info "REN: normalizing names at source '$root'"
    while IFS= read -r -d '' entry;do
        [[ -f "$entry" && ! -L "$entry" ]] || return 1
        old_name="${entry##*/}";new_name=$(clean_name "$old_name" file) || return 1
        [[ "$new_name" != "$old_name" ]] || continue
        [[ -n "$new_name" && "$new_name" != . && "$new_name" != .. && "$new_name" != */* ]] || return 1
        new_path="${entry%/*}/$new_name"
        [[ ! -L "$new_path" && ( ! -e "$new_path" || -f "$new_path" ) ]] || return 1
        [[ ! -f "$new_path" ]] || RUN_SOURCE_REPLACEMENTS=$((RUN_SOURCE_REPLACEMENTS+1))
        mv -fT -- "$entry" "$new_path" || return 1
        renamed_files=$((renamed_files+1));RUN_RENAMED_FILES=$((RUN_RENAMED_FILES+1))
        log info "REN: file '$old_name' -> '$new_name'"
    done < <(find "$root" -type f -print0)
    # Children first; merging a parent never invalidates an unprocessed child.
    while IFS= read -r -d '' entry;do
        [[ -d "$entry" ]] || continue
        [[ ! -L "$entry" ]] || return 1
        old_name="${entry##*/}";new_name=$(clean_name "$old_name" directory) || return 1
        [[ "$new_name" != "$old_name" ]] || continue
        [[ -n "$new_name" && "$new_name" != . && "$new_name" != .. && "$new_name" != */* ]] || return 1
        new_path="${entry%/*}/$new_name";[[ ! -L "$new_path" ]] || return 1
        if [[ -d "$new_path" ]];then merge_rename_directory "$entry" "$new_path" || return 1
        else [[ ! -e "$new_path" ]] && mv -T -- "$entry" "$new_path" || return 1
        fi
        renamed_dirs=$((renamed_dirs+1));RUN_RENAMED_DIRS=$((RUN_RENAMED_DIRS+1))
        log info "REN: directory '$old_name' -> '$new_name'"
    done < <(find "$root" -depth -mindepth 1 -type d -print0)
    log info "REN: completed dirs=$renamed_dirs files=$renamed_files; incoming files replace same-name source targets"
}


###############################################################################
# UNWANTED FILE CLEANUP
###############################################################################

is_unwanted_extension() {
    local extension="${1,,}"

    array_contains "$extension" "${UNWANTED_EXTS[@]}"
}


is_unwanted_name() {
    local name="$1"

    array_contains "$name" "${UNWANTED_NAMES[@]}"
}


remove_unwanted_content() {
    local root="$1"

    local file
    local name
    local extension
    local size

    local removed_count=0
    local removed_bytes=0
    local had_error=0

    [[ -e "$root" ]] || return 0

    log info "PRUNE: scanning '$root'"

    while IFS= read -r -d '' file; do

        name=$(basename -- "$file")

        #######################################################################
        # Determine extension
        #######################################################################

        if [[ "$name" == *.* ]]; then
            extension="${name##*.}"
        else
            extension=""
        fi


        #######################################################################
        # Keep file unless it matches one of our cleanup rules
        #######################################################################

        if ! is_unwanted_name "$name" &&
           ! is_unwanted_extension "$extension"
        then
            continue
        fi


        #######################################################################
        # Remove
        #######################################################################

        size=$(filesize "$file")

        log info \
            "PRUNE: removing '$file' size=$(human_readable "$size")"

        if rm -f -- "$file"; then

            removed_count=$((removed_count+1))
            removed_bytes=$((removed_bytes + size))
            RUN_REMOVED_FILES=$((RUN_REMOVED_FILES+1))
            RUN_REMOVED_BYTES=$((RUN_REMOVED_BYTES+size))

        else

            log error \
                "PRUNE: failed removing '$file'"

            had_error=1
        fi

    done < <(
        find "$root" \
            -type f \
            -print0 2>/dev/null
    )

    remove_empty_dirs "$root"

    log info \
        "PRUNE: completed removed=$removed_count size=$(human_readable "$removed_bytes")"

    (( had_error == 0 ))
}


###############################################################################
# MOVE / COLLISION HANDLING
###############################################################################

# No media hashes or duplicate names: rsync replaces same-name regular files.
# This pass validates destination types and collects one set of transfer totals.
prepare_transfer_targets() {
    local src="$1" dest="$2" file relative target parent
    TRANSFER_FILES=0;TRANSFER_BYTES=0;TRANSFER_REPLACEMENTS=0;TRANSFER_DEST_OLD_BYTES=0
    [[ ! -L "$dest" && ( ! -e "$dest" || -d "$dest" ) ]] || return 1
    while IFS= read -r -d '' file;do
        relative="${file#"$src"/}";target="$dest/$relative";parent="${target%/*}"
        while [[ "$parent" != "$dest" ]];do
            [[ ! -L "$parent" && ( ! -e "$parent" || -d "$parent" ) ]] || return 1
            parent="${parent%/*}"
        done
        [[ ! -L "$target" && ( ! -e "$target" || -f "$target" ) ]] || {
            log error "MV: destination is a symlink or non-file; retained source '$file'";return 1;
        }
        [[ ! -f "$target" ]] || { TRANSFER_REPLACEMENTS=$((TRANSFER_REPLACEMENTS+1));TRANSFER_DEST_OLD_BYTES=$((TRANSFER_DEST_OLD_BYTES+$(filesize "$target"))); }
        TRANSFER_FILES=$((TRANSFER_FILES+1));TRANSFER_BYTES=$((TRANSFER_BYTES+$(filesize "$file")))
    done < <(find "$src" -type f -print0)
}

mover_clear() {
    if pgrep -f '(^|/)(mover|mover\.old)([[:space:]]|$)' >/dev/null;then
        log info 'Mover active; remaining payloads retained for the next scheduled run'
        return 75
    fi
}

safe_move() {
    local src="$1" dest="$2"
    [[ -d "$src" ]] || return 0
    prepare_transfer_targets "$src" "$dest" || return 1
    if ((TRANSFER_FILES==0));then remove_empty_dirs "$src";return 0;fi
    mkdir -p -- "$dest" && chown "$OWN_USER:$OWN_GROUP" "$dest" && chmod "$DIR_MODE" "$dest" || return 1
    mover_clear || return $?
    torrent_space_ready "$src" "$dest" || return $?
    log info "MV: transferring '$src' -> '$dest'; files=$TRANSFER_FILES bytes=$TRANSFER_BYTES same-name replacements=$TRANSFER_REPLACEMENTS"
    # --ignore-times ensures incoming content wins even with equal size/mtime.
    # Default rsync temporary-file replacement retains the old file on failure.
    rsync -a --ignore-times --remove-source-files --chown="$OWN_USER:$OWN_GROUP" \
        --chmod="D${DIR_MODE},F${FILE_MODE}" -- "$src/" "$dest/" || { RUN_METRICS_INCOMPLETE=true;return 1; }
    RUN_TRANSFERRED_FILES=$((RUN_TRANSFERRED_FILES+TRANSFER_FILES))
    RUN_TRANSFERRED_BYTES=$((RUN_TRANSFERRED_BYTES+TRANSFER_BYTES))
    RUN_REPLACED_DEST_BYTES=$((RUN_REPLACED_DEST_BYTES+TRANSFER_DEST_OLD_BYTES))
    RUN_DEST_REPLACEMENTS=$((RUN_DEST_REPLACEMENTS+TRANSFER_REPLACEMENTS))
    remove_empty_dirs "$src"
    log info "MV: completed '$src'; incoming same-name files replaced their destination"
}

process_payload_file() {
    local source="$1" destination="$2" name target bytes replaced=0 old_bytes=0
    name=$(clean_name "${source##*/}" file) || return 1
    [[ -n "$name" && "$name" != . && "$name" != .. && "$name" != */* ]] || return 1
    [[ ! -L "$destination" && ( ! -e "$destination" || -d "$destination" ) ]] || return 1
    mkdir -p -- "$destination" && chown "$OWN_USER:$OWN_GROUP" "$destination" && chmod "$DIR_MODE" "$destination" || return 1
    target="$destination/$name"
    [[ ! -L "$target" && ( ! -e "$target" || -f "$target" ) ]] || return 1
    [[ ! -f "$target" ]] || { replaced=1;old_bytes=$(filesize "$target"); }
    bytes=$(filesize "$source")
    mover_clear || return $?
    torrent_space_ready "$source" "$destination" || return $?
    log info "MV: transferring '$source' -> '$target'; same-name replacement=$replaced"
    rsync -a --ignore-times --remove-source-files --chown="$OWN_USER:$OWN_GROUP" \
        --chmod="D${DIR_MODE},F${FILE_MODE}" -- "$source" "$target" || { RUN_METRICS_INCOMPLETE=true;return 1; }
    RUN_TRANSFERRED_FILES=$((RUN_TRANSFERRED_FILES+1));RUN_TRANSFERRED_BYTES=$((RUN_TRANSFERRED_BYTES+bytes))
    RUN_DEST_REPLACEMENTS=$((RUN_DEST_REPLACEMENTS+replaced))
    RUN_REPLACED_DEST_BYTES=$((RUN_REPLACED_DEST_BYTES+old_bytes))
    [[ "${source##*/}" == "$name" ]] || RUN_RENAMED_FILES=$((RUN_RENAMED_FILES+1))
}


# SECTION: Category workflow
# Prepare eligible source payloads before transfer to the final library.
process_category() {
    local category_started=$(usr_ops_now_ms)
    local category_bytes=0 category_files=0
    local category="$1" destination="$2" source="${COMPLETE_DIR}/$1"
    local unit name target rc listing moved=0 deferred=0
    if ! has_files "$source"; then
        log info "CATEGORY: '$category' has no completed files; skipping"
        return 0
    fi
    [[ -d "$source" && ! -L "$source" && ! -L "$destination" ]] || return 1
    listing=$(mktemp "$QBIT_RUNTIME/category-units.XXXXXX") || return 1
    # Capture the worklist before changes. Units that arrive later wait only
    # until the next normal schedule, never for an age or repeated observation.
    find "$source" -mindepth 1 -maxdepth 1 -print0 >"$listing" || return 1
    while IFS= read -r -d '' unit; do
        [[ -e "$unit" || -L "$unit" ]] || continue
        if (( ${TORRENT_WORK_DEADLINE:-0}>0 && $(date +%s)>=TORRENT_WORK_DEADLINE ));then
            RUN_RETAINED_PAYLOADS=$((RUN_RETAINED_PAYLOADS+1));log warn "Work admission paused at dynamic budget; remaining payloads retained for next schedule";return 75
        fi
        mover_clear || { RUN_RETAINED_PAYLOADS=$((RUN_RETAINED_PAYLOADS+1));return 75; }
        rc=0
        payload_completion_proven "$unit" || rc=$?
        if (( rc!=0 )); then
            ((deferred++)) || true
            RUN_RETAINED_PAYLOADS=$((RUN_RETAINED_PAYLOADS+1))
            continue
        fi
        if [[ -d "$unit" ]];then name=$(clean_name "${unit##*/}" directory);else name=$(clean_name "${unit##*/}" file);fi || return 1
        [[ -n "$name" && "$name" != . && "$name" != .. && "$name" != */* ]] || return 1
        target="$destination/$name"
        [[ ! -L "$target" ]] || { log error "MV: symlink destination retained: $target"; return 1; }
        transfer_checkpoint category_intent "$unit" "$target" || return 1
        category_bytes=$((category_bytes+${QBIT_PROVEN_BYTES:-0}));category_files=$((category_files+${QBIT_PROVEN_FILES:-0}))
        # Exact unwanted names are checked before normalization changes them.
        remove_unwanted_content "$unit" || return 1
        if [[ -d "$unit" ]];then normalize_names "$unit" || return 1;fi
        rc=0
        if [[ -d "$unit" ]];then
            transfer_checkpoint moving "$unit" "$target" || return 1
            safe_move "$unit" "$target" || rc=$?
            ((rc!=0)) || rmdir -- "$unit" 2>/dev/null || true
        elif [[ -f "$unit" ]];then
            transfer_checkpoint moving "$unit" "$target" || return 1
            process_payload_file "$unit" "$destination" || rc=$?
        fi
        if ((rc==75));then
            transfer_checkpoint category_deferred "$unit" "$target" || return 1
            RUN_RETAINED_PAYLOADS=$((RUN_RETAINED_PAYLOADS+1));return 75
        fi
        ((rc==0)) || return "$rc"
        transfer_checkpoint category_complete "$unit" "$target" || return 1
        ((moved++)) || true
    done <"$listing"
    rm -f -- "$listing"
    log info "CATEGORY TIMING: '$category' elapsed=$(( $(usr_ops_now_ms)-category_started ))ms candidate-files=$category_files candidate-bytes=$category_bytes processed-units=$moved retained-units=$deferred; bytes are source observations, not measured network traffic"
    log info "CATEGORY: '$category' processed=$moved retained=$deferred; unregistered completed-folder payloads require no age or repeat observation"
}


process_private_categories() {
    local category

    for category in "${PRIVATE_CATEGORIES[@]}"; do

        process_category \
            "$category" \
            "${PRIVATE_DEST_ROOT}/${category}" ||
            return $?

    done

    return 0
}


###############################################################################
# VUETORRENT UPDATE
###############################################################################

# qBittorrent releases may contain public/index.html or a flat index.html.
# Validate referenced local JS/CSS before replacing the working checkout.
vuetorrent_valid() {
    local root="$1" web="$1" refs ref lower js=0
    local pattern="(src|href)[[:space:]]*=[[:space:]]*[\"'][^\"']+[\"']"
    [[ -d "$root" && ! -L "$root" ]] || return 1
    if [[ ! -s "$web/index.html" ]];then web="$root/public";fi
    [[ -s "$web/index.html" && ! -L "$web/index.html" && ! -L "$web" ]] || return 1
    grep -Eiq '<(!doctype|html)([[:space:]>])' "$web/index.html" || return 1
    refs=$(grep -Eio "$pattern" "$web/index.html" | sed -E "s/^[^=]*=[[:space:]]*[\"']//;s/[\"']$//") || return 1
    while IFS= read -r ref;do
        lower="${ref,,}";case "$lower" in http:*|https:*|//*|data:*) continue;;esac
        ref="${ref%%[?#]*}";ref="${ref#/}";ref="${ref#./}";lower="${ref,,}"
        case "$lower" in *.js|*.css)
            [[ "$ref" != ../* && "$ref" != */../* && "$ref" != *\\* && -s "$web/$ref" && ! -L "$web/$ref" ]] || return 1
            [[ "$lower" != *.js ]] || js=$((js+1))
        esac
    done <<<"$refs"
    ((js>0))
}

# SECTION: VueTorrent maintenance
# Validate the upstream package before replacing managed UI content.
update_vuetorrent() {
    local target="$VUETORRENT_TARGET"
    local new_target="${VUETORRENT_TARGET}.new.$$"
    local old_target="${VUETORRENT_TARGET}.old.$$"
    local remote_commit current_commit

    log info "------------------------------------------------------------"
    log info "VUETORRENT: updating WebUI"
    log info "------------------------------------------------------------"

    if [[ -z "$VUETORRENT_TARGET" ]];then
        if remote_commit=$(timeout "$VUETORRENT_CLONE_TIMEOUT" git ls-remote --exit-code --heads "$VUETORRENT_REPO" "refs/heads/$VUETORRENT_BRANCH");then
            log warn "VUETORRENT: GitHub check completed; active frontend is not host-mapped: ${VUETORRENT_PATH_REASON:-unverified}. No unrelated host folder updated."
        else log warn 'VUETORRENT: GitHub check unavailable; active frontend unchanged';fi
        return 0
    fi
    if [[ ! -d "$VUETORRENT_DIR" ]]; then

        log error \
            "VUETORRENT: WebUI directory missing '$VUETORRENT_DIR'"

        return 1
    fi


    ###########################################################################
    # Remove stale temporary paths from this PID if they somehow exist
    ###########################################################################

    rm -rf -- "$new_target" "$old_target"


    ###########################################################################
    # Clone replacement first.
    #
    # Existing VueTorrent remains untouched while GitHub is being contacted.
    ###########################################################################

    export GIT_TERMINAL_PROMPT=0
    remote_commit=$(timeout "$VUETORRENT_CLONE_TIMEOUT" git ls-remote --exit-code --heads "$VUETORRENT_REPO" "refs/heads/$VUETORRENT_BRANCH") || {
        log error 'VUETORRENT: GitHub revision check failed; current WebUI retained'
        return 1
    }
    remote_commit="${remote_commit%%[[:space:]]*}"
    [[ "$remote_commit" =~ ^([a-f0-9]{40}|[a-f0-9]{64})$ ]] || return 1
    current_commit=$(git -C "$target" rev-parse --verify HEAD 2>/dev/null) || current_commit=""
    if [[ "$current_commit" == "$remote_commit" ]] && vuetorrent_valid "$target";then
        RUN_WEBUI_RESULT="current (${current_commit:0:12})"
        log info "VUETORRENT: already current at $current_commit; no download or replacement"
        return 0
    fi

    log info \
        "VUETORRENT: cloning '$VUETORRENT_BRANCH' branch"

    if ! timeout "$VUETORRENT_CLONE_TIMEOUT" \
        git clone \
            --quiet \
            --depth 1 \
            --single-branch \
            --branch "$VUETORRENT_BRANCH" \
            "$VUETORRENT_REPO" \
            "$new_target"
    then

        rm -rf -- "$new_target"

        log error \
            "VUETORRENT: clone failed or timed out"

        return 1
    fi


    if ! vuetorrent_valid "$new_target";then
        rm -rf -- "$new_target"
        log error 'VUETORRENT: staged HTML/JavaScript/CSS validation failed; working WebUI retained'
        return 1
    fi

    ###########################################################################
    # Move existing installation aside only after successful clone
    ###########################################################################

    if [[ -e "$target" ]]; then

        if ! mv -- "$target" "$old_target"; then

            rm -rf -- "$new_target"

            log error \
                "VUETORRENT: unable to stage existing installation"

            return 1
        fi
    fi


    ###########################################################################
    # Install replacement
    ###########################################################################

    if mv -- "$new_target" "$target"; then

        rm -rf -- "$old_target"

        RUN_WEBUI_RESULT="updated; HTML and referenced JS/CSS validated"
        log info \
            "VUETORRENT: update completed successfully"

        return 0
    fi


    ###########################################################################
    # Replacement failed - restore previous working installation
    ###########################################################################

    log error \
        "VUETORRENT: unable to activate new installation"

    rm -rf -- "$new_target"

    if [[ -e "$old_target" ]]; then

        if mv -- "$old_target" "$target"; then

            log warn \
                "VUETORRENT: previous installation restored"

        else

            log crit \
                "VUETORRENT: failed restoring previous installation"
        fi
    fi

    return 1
}


###############################################################################
# MAIN
###############################################################################

# Shared maintenance protocol. Hold through API/filesystem mutations so appdata
# cannot stop dependencies midway through this run. Export lock protects a
# consistent per-service operational-state snapshot, never bulk application data.
qbit_request() {
    local endpoint="$1" output="$2"
    local -a args=(--noproxy '*' --connect-timeout 4 --max-time 20 --max-filesize 16777216 --fail --silent --show-error)
    [[ "$QBIT_API_URL" == https://* && "$QBIT_API_URL" != *'@'* && "$QBIT_API_URL" != *'?'* ]] || return 1
    [[ -z "$QBIT_RESOLVE" ]] || args+=(--resolve "$QBIT_RESOLVE")
    [[ ! -f "$QBIT_HEADERS_FILE" ]] || args+=(--header "@$QBIT_HEADERS_FILE")
    curl "${args[@]}" "$QBIT_API_URL/api/v2/$endpoint" -o "$output"
}

# Small immutable-source manifest, not a media hash or original-file copy.
torrent_payload_manifest() {
    local source="$1" out="$2" raw
    raw=$(mktemp "$QBIT_RUNTIME/.payload-manifest.XXXXXX") || return 1
    find "$source" -type f -printf '%P\0%D:%i:%s:%T@:%C@\0' >"$raw" || { rm -f "$raw";return 1; }
    (( $(stat -c %s "$raw")<=2097152 )) || { rm -f "$raw";return 1; }
    jq -Rs 'split("\u0000")|.[0:-1]|. as $v|[range(0;length;2)|{path:(if $v[.]=="" then "." else $v[.] end),identity:$v[.+1],size:($v[.+1]|split(":")[2]|tonumber)}]|select(length<=10000)' "$raw" >"$out"
    local rc=$?;rm -f "$raw";return "$rc"
}
# Resolve a user share's actual primary pool/allowed array disks. Never rely on
# shfs aggregate free space. Unknown storage policy defers rather than guesses.
torrent_space_roots() {
    local path="$1" share cfg pool use includes excludes disk
    if [[ "$path" != /mnt/user/* ]];then
        local target;target=$(findmnt -n -o TARGET -T "$path") || return 1
        mountpoint -q "$target" && printf '%s\n' "$target";return
    fi
    share=${path#/mnt/user/};share=${share%%/*};[[ "$share" =~ ^[A-Za-z0-9_.-]+$ ]] || return 1
    cfg="${UNRAID_SHARE_CONFIG_ROOT:-/boot/config/shares}/$share.cfg";[[ -f "$cfg" && ! -L "$cfg" ]] || return 1
    pool=$(sed -n 's/^shareCachePool="\([A-Za-z0-9_-]*\)".*/\1/p' "$cfg")
    use=$(sed -n 's/^shareUseCache="\([a-z]*\)".*/\1/p' "$cfg")
    if [[ "$use" =~ ^(yes|prefer|only)$ && "$pool" =~ ^[A-Za-z0-9_-]+$ ]];then
        mountpoint -q "/mnt/$pool" || return 1;printf '/mnt/%s\n' "$pool";return 0
    fi
    [[ "$use" == no ]] || return 1
    includes=$(sed -n 's/^shareInclude="\([a-z0-9,]*\)".*/\1/p' "$cfg")
    excludes=$(sed -n 's/^shareExclude="\([a-z0-9,]*\)".*/\1/p' "$cfg")
    for disk in /mnt/disk[0-9]*;do
        [[ "${disk##*/}" =~ ^disk[0-9]+$ ]] || continue
        [[ -z "$includes" || ",$includes," == *",${disk##*/},"* ]] || continue
        [[ ",$excludes," != *",${disk##*/},"* ]] || continue
        mountpoint -q "$disk" && printf '%s\n' "$disk"
    done
}
torrent_space_ready() {
    local source="$1" destination="$2" roots source_roots root available maximum=0 required total largest
    roots=$(torrent_space_roots "$destination") || { log warn 'SPACE: destination storage policy unverified; payload retained';return 75; }
    [[ -n "$roots" ]] || return 75
    source_roots=$(torrent_space_roots "$source") || source_roots='unknown'
    read -r total largest < <(find "$source" -type f -printf '%s\n'|awk '{s+=$1;if($1>m)m=$1}END{printf "%.0f %.0f\n",s,m}')
    required=$total
    # Same verified single pool releases each source file after rsync succeeds.
    [[ "$roots" != *$'\n'* && "$roots" == "$source_roots" ]] && required=$largest
    local reserve="${TRANSFER_RESERVE_BYTES:-268435456}"
    [[ "$reserve" =~ ^[0-9]+$ && ${#reserve} -le 12 ]] || return 75
    required=$((required+reserve))
    while IFS= read -r root;do
        available=$(df -B1 --output=avail "$root"|awk 'NR==2{print $1}')
        [[ "$available" =~ ^[0-9]+$ ]] || return 75
        ((available<=maximum)) || maximum=$available
    done <<<"$roots"
    ((maximum>=required)) || { log warn "SPACE: need=$required bytes including reserve; eligible destination maximum=$maximum; payload retained";return 75; }
}
# Resume only unchanged remaining files from a recorded moving phase. Missing
# prior files are not reconstructed as verified transfer metrics.
torrent_resume_pending() {
    [[ "${TORRENT_PENDING_RESUME:-false}" == true ]] || return 0
    local file="$TRANSFER_STATE_DIR/state.json" source target category rel route='' name current rc=0
    source=$(jq -r .source "$file");target=$(jq -r .destination "$file")
    [[ "$source" == "$COMPLETE_DIR"/* && -e "$source" && ! -L "$source" ]] || { log error 'RESUME: recorded source absent/unavailable; no automatic outcome inferred';return 1; }
    rel=${source#"$COMPLETE_DIR"/};category=${rel%%/*};[[ "$rel" == */* && "${rel#*/}" != */* ]] || return 1
    if [[ "$category" == "$PORN_CATEGORY" ]];then route=$PORN_DEST;else
        local allowed;for allowed in "${PRIVATE_CATEGORIES[@]}";do [[ "$category" != "$allowed" ]] || route="$PRIVATE_DEST_ROOT/$category";done
    fi
    [[ -n "$route" ]] || return 1
    name=$(clean_name "${source##*/}" "$(if [[ -d "$source" ]];then echo directory;else echo file;fi)") || return 1
    [[ "$target" == "$route/$name" && $(realpath -m "$target") == "$target" ]] || return 1
    payload_completion_proven "$source" || return 1
    current="$QBIT_RUNTIME/resume-current.json";torrent_payload_manifest "$source" "$current" || return 1
    jq -e --slurpfile current "$current" '(.files|INDEX(.path)) as $old | (.files|type)=="array" and (.files|length)>0 and ($current[0]|length)>0 and all($current[0][]; . as $f|$old[$f.path].identity==$f.identity)' "$file" >/dev/null || { log error 'RESUME: source contents changed; ambiguous work preserved';return 1; }
    cp -p "$file" "$TRANSFER_STATE_DIR/previous-transfer.json" || return 1
    RUN_METRICS_INCOMPLETE=true
    log info 'RESUME: exact routing and unchanged remaining source files verified; prior partial bytes are not reconstructed'
    if [[ -d "$source" ]];then safe_move "$source" "$target" || rc=$?;else process_payload_file "$source" "$route" || rc=$?;fi
    ((rc==0)) || return "$rc"
    transfer_checkpoint category_complete "$source" "$target" || return 1
    TORRENT_PENDING_RESUME=false
}

transfer_checkpoint() {
    local phase="$1" source="${2:-}" target="${3:-}" temp manifest
    temp=$(mktemp "$TRANSFER_STATE_DIR/.checkpoint.XXXXXX") || return 1
    manifest="$QBIT_RUNTIME/checkpoint-files.json"
    if [[ "$phase" == moving ]];then torrent_payload_manifest "$source" "$manifest" || return 1;else printf '[]' >"$manifest";fi
    jq -n --slurpfile files "$manifest" --arg phase "$phase" --arg source "$source" --arg destination "$target" --argjson epoch "$(date +%s)" \
       '{schema:1,phase:$phase,source:$source,destination:$destination,epoch:$epoch,policy:"Console-only; safe resumption requires an exact unchanged-source manifest"} +
       (if $phase=="moving" then {files:$files[0]} else {} end)' >"$temp" &&
       sync -f "$temp" && mv "$temp" "$TRANSFER_STATE_DIR/state.json" && sync -f "$TRANSFER_STATE_DIR" || return 1
    case "$phase" in category_complete|complete|webui_failed) torrent_movement_publish RUNNING || log warn 'Movement evidence write deferred; prior totals retained';;esac
}

payload_completion_proven() {
    local source="$1" job native mapped state complete matched=false markers
    if [[ "${QBIT_API_UNAVAILABLE:-false}" == true ]]; then
        log warn "RETAIN: API unavailable earlier in this run; payload untouched: $source"
        return 1
    fi
    if ! qbit_request torrents/info "$QBIT_RUNTIME/jobs.json" ||
       ! jq -e 'type=="array" and all(.[]; (.hash|type)=="string" and (.hash|length)>0
          and (.content_path|type)=="string" and (.content_path|startswith("/"))
          and (.progress|type)=="number" and (.amount_left|type)=="number"
          and (.state|type)=="string")' "$QBIT_RUNTIME/jobs.json" >/dev/null 2>&1; then
        QBIT_API_UNAVAILABLE=true
        log error "RETAIN: qBittorrent API unavailable or invalid; no empty-list assumption; payload untouched: $source"
        return 1
    fi
    while IFS= read -r job; do
        native=$(jq -r '.content_path' <<<"$job") || return 1
        # This host has one verified payload bind mount. Unmapped/path-traversal
        # records cannot safely rule out ownership, so defer without guessing.
        if [[ "$native" != "$QBIT_CONTAINER_ROOT/"* || "$native" == *'/../'* || "$native" == */.. || "$native" == *'/./'* ]]; then
            log warn "RETAIN: qBittorrent path cannot be mapped through configured payload root; payload untouched: $source"
            return 1
        fi
        mapped=$(realpath -m -s -- "$QBIT_HOST_ROOT/${native#"$QBIT_CONTAINER_ROOT/"}") || return 1
        if [[ "$mapped" == "$source" || "$mapped" == "$source/"* || "$source" == "$mapped/"* ]]; then
            matched=true
            state=$(jq -r '.state' <<<"$job") || return 1
            complete=$(jq -r '.progress==1 and .amount_left==0' <<<"$job") || return 1
            if [[ "$complete" != true || ! "$state" =~ ^(stoppedUP|pausedUP)$ ]]; then
                log warn "RETAIN: payload overlaps registered torrent state=$state complete=$complete; other units remain eligible: $source"
                return 1
            fi
        fi
    done < <(jq -c '.[]' "$QBIT_RUNTIME/jobs.json")
    # Never move symlinks or obvious qBittorrent partial payloads, even if the
    # corresponding record has disappeared. No timers/stability counters used.
    markers=$(mktemp "$QBIT_RUNTIME/payload-markers.XXXXXX") || return 1
    : >"$markers.stats"
    if ! find "$source" \( -type l -o -name '*.\!qB' \) -print0 -o -type f -fprintf "$markers.stats" '%s\n' >"$markers"; then
        rm -f -- "$markers"; return 1
    fi
    if [[ -s "$markers" || ( ! -f "$source" && ! -d "$source" ) ]]; then
        rm -f -- "$markers"
        log warn "RETAIN: payload contains a symlink, partial-download marker, or unsupported entry: $source"
        return 1
    fi
    IFS=' ' read -r QBIT_PROVEN_FILES QBIT_PROVEN_BYTES < <(awk '{n++;b+=$1}END{printf "%.0f %.0f\n",n,b}' "$markers.stats")
    rm -f -- "$markers" "$markers.stats"
    if [[ "$matched" == true ]]; then
        log info "ELIGIBLE: exact registered torrent is complete and stopped: $source"
    else
        log info "ELIGIBLE: unregistered payload in configured completed category; immediate scheduled transfer: $source"
    fi
}

torrent_storage_ready() {
    mountpoint -q /mnt/user && mountpoint -q /mnt/vault || { log error 'Required user/vault storage unavailable; no changes performed.'; return 1; }
    mover_clear || return $?
    [[ ! -L "$TRANSFER_STATE_DIR" ]] || return 1
    mkdir -p "$TRANSFER_STATE_DIR" || return 1
    chmod 700 "$TRANSFER_STATE_DIR" || return 1
    if [[ -f "$TRANSFER_STATE_DIR/state.json" ]]; then
        jq -e '.schema==1 and (.phase|type)=="string"' "$TRANSFER_STATE_DIR/state.json" >/dev/null || return 1
        local phase
        phase=$(jq -r .phase "$TRANSFER_STATE_DIR/state.json")
        if [[ "$phase" != complete && "$phase" != webui_failed && "$phase" != category_complete && "$phase" != category_deferred ]]; then
            if [[ "$phase" == moving ]] && jq -e '(.files|type)=="array" and (.files|length)>0' "$TRANSFER_STATE_DIR/state.json" >/dev/null;then TORRENT_PENDING_RESUME=true
            else log error "Previous transfer checkpoint=$phase lacks safe resume proof; preserved for review";return 1;fi
        fi
    fi
    QBIT_RUNTIME=$(mktemp -d /tmp/media_torrent_management.XXXXXX) || return 1
    MOVEMENT_READY=true
    torrent_movement_publish RUNNING || log warn 'Movement tracking unavailable; movement remains console-only for this run'
    trap torrent_movement_cleanup EXIT
}

refresh_vuetorrent_if_due() {
    local last=0 now
    [[ ! -f "$TRANSFER_STATE_DIR/webui-updated-at" ]] || read -r last <"$TRANSFER_STATE_DIR/webui-updated-at"
    [[ "$last" =~ ^[0-9]+$ ]] || return 1
    now=$(date +%s)
    if (( now>=last && now-last<604800 )); then RUN_WEBUI_RESULT='not due';log info 'VueTorrent refresh not due; data processing outcome remains independent.'; return 0; fi
    update_vuetorrent || { RUN_WEBUI_RESULT="check/update failed; current WebUI retained";return 1; }
    printf '%s\n' "$now" >"$TRANSFER_STATE_DIR/.webui-updated-at" && mv "$TRANSFER_STATE_DIR/.webui-updated-at" "$TRANSFER_STATE_DIR/webui-updated-at"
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

acquire_operation_coordination() {
    local now until version_file="${UNRAID_VERSION_FILE:-/etc/unraid-version}" version
    if [[ -r "$version_file" ]]; then
        version=$(sed -n 's/^version="\([^"]*\)"/\1/p' "$version_file")
        if [[ "$version" != 7.* ]]; then printf 'Unvalidated Unraid version %s; mutations deferred pending compatibility validation.\n' "$version" >&2; return 75; fi
    fi
    exec {ARR_OPERATION_FD}>"${ARR_BACKUP_GATE:-/run/arr-appdata-coordination.lock}" || return 1
    flock -s -n "$ARR_OPERATION_FD" || return 75
    app_update_requested torrent && return 75
    now=$(date +%s)
    until=$(cat "${ARR_BACKUP_GRACE:-/run/arr-appdata-recovery-until}" 2>/dev/null || true)
    if [[ "$until" =~ ^[0-9]+$ ]] && (( until>now && until<=now+120 )); then return 75; fi
    exec {STATE_EXPORT_FD}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 1
    flock -s -n "$STATE_EXPORT_FD" || return 75
}

# SECTION: Run orchestration
# Coordinate completed-download work and publish console/movement outcomes.
main() {
    case "${1:-}" in
        --version) printf 'media_torrent_management.sh %s\n' "$SCRIPT_VERSION"; return 0;;
        --help|-h) printf '%s\n' 'Usage: bash script [--help|--version]' 'Normal run: console-only processing of configured categories, one top-level download/file at a time.' 'Unregistered completed-folder payloads move immediately at the schedule; no age or repeat-scan delay in either phase.' 'Active/incomplete/checking/seeding torrents, symlinks and partial markers are preserved. API failure defers transfers. Same-name destination files are replaced; no .dup copies are created. Unwanted files are removed before source renaming and rsync.' 'Moving-phase checkpoints resume only after exact routing, source-manifest and current torrent proofs; ambiguous work requires review. VueTorrent refresh is weekly and independent of transfers.' 'A single 35-day rolling receipt supplies weekly media_stack_report transfer totals and logical destination change; physical allocation may differ. Earlier transfers are not reconstructed.'; return 0;;
        "") ;;
        *) printf 'Unknown option: %s; use --help.\n' "$1" >&2; return 2;;
    esac
    ###########################################################################
    # Environment validation
    ###########################################################################

    local coordination_rc=0
    acquire_operation_coordination || coordination_rc=$?
    if (( coordination_rc==75 )); then printf 'MAINTENANCE: run deferred for appdata/startup/state export; no mutations performed.\n'; return 0; fi
    (( coordination_rc==0 )) || return 1

    require_commands \
        curl jq mountpoint pgrep mktemp realpath findmnt df sync \
        flock \
        find \
        grep \
        rsync \
        stat \
        sed \
        awk \
        sha256sum \
        numfmt \
        git \
        timeout \
        id \
        mkdir \
        mv \
        rm \
        chown \
        chmod \
        dirname \
        rmdir \
        basename ||
        finish 1 "Required command validation failed"

    torrent_discover_paths || finish 1 "Native download/WebUI path discovery unavailable"
    validate_configuration ||
        finish 1 "Configuration validation failed"


    ###########################################################################
    # Lock
    ###########################################################################

    exec 9>"$LOCK_FILE" ||
        finish 1 "Unable to open lock file: $LOCK_FILE"

    if ! flock -n 9; then

        finish 1 \
            "Another data management run is already active (lock: $LOCK_FILE)"
    fi


    local storage_rc=0
    torrent_storage_ready || storage_rc=$?
    if (( storage_rc==75 )); then return 0; fi
    (( storage_rc==0 )) || return 1

    ###########################################################################
    # Build filename cleanup rules
    ###########################################################################

    build_rename_rules


    ###########################################################################
    # Start
    ###########################################################################

    log info "============================================================"
    log info "Data Management v$SCRIPT_VERSION started"
    log info "Completed dir : $COMPLETE_DIR"
    log info "Destination   : $DEST_DIR"
    log info "============================================================"


    ###########################################################################
    # Nothing completed yet
    #
    # This is normal for a scheduled script and therefore exit 0.
    ###########################################################################

    if [[ ! -d "$COMPLETE_DIR" ]] ||
       ! has_files "$COMPLETE_DIR"
    then

        [[ "${TORRENT_PENDING_RESUME:-false}" != true ]] || finish 1 "Pending transfer has no current source; review required"
        refresh_vuetorrent_if_due || { transfer_checkpoint webui_failed; finish 0 "No completed files; VueTorrent refresh failed independently; existing Web UI retained"; }
        transfer_checkpoint complete || return 1
        finish 0 "No completed downloads found; nothing to process"
    fi


    ###########################################################################
    # Validate qBittorrent category routing BEFORE modifying anything
    ###########################################################################

    validate_complete_layout ||
        finish 1 \
            "Completed-download category validation failed"


    md_budget "${TORRENT_WORK_MAX_SECONDS:-7200}" media_torrent_management || return 1
    TORRENT_WORK_DEADLINE=$(( $(date +%s)+MD_WORK_SECONDS/MD_WORK_FACTOR ))
    ((MD_WORK_SECONDS>=60)) || finish 0 "Transfer admission deferred before protected maintenance; sources retained"
    local resume_rc=0
    torrent_resume_pending || resume_rc=$?
    ((resume_rc!=75)) || finish 0 'Transfer resume deferred for Mover or destination capacity; sources retained'
    ((resume_rc==0)) || finish 1 'Transfer resume proof incomplete; recorded work retained for review'

    ###########################################################################
    # Phase 1 - ポルノ
    ###########################################################################

    log info "PHASE 1: processing '$PORN_CATEGORY'"

    local transfer_rc=0
    process_category "$PORN_CATEGORY" "$PORN_DEST" || transfer_rc=$?
    ((transfer_rc!=75)) || finish 0 'Movement deferred by Mover, capacity or work-admission budget; remaining downloads retained; VueTorrent check deferred'
    ((transfer_rc==0)) || finish 1 "Processing failed for '$PORN_CATEGORY'; VueTorrent update skipped"


    ###########################################################################
    # Phase 2 - private performer categories
    ###########################################################################

    log info "PHASE 2: processing private performer categories"

    transfer_rc=0;process_private_categories || transfer_rc=$?
    ((transfer_rc!=75)) || finish 0 'Movement deferred by Mover, capacity or work-admission budget; remaining downloads retained; VueTorrent check deferred'
    ((transfer_rc==0)) || finish 1 'Private-category processing failed; VueTorrent update skipped'


    ###########################################################################
    # Phase 3 - VueTorrent
    #
    # This point is reached only if all data-processing phases succeeded.
    ###########################################################################

    log info "PHASE 3: checking VueTorrent"
    mover_clear || finish 0 'Mover detected; VueTorrent check deferred'

    if ! refresh_vuetorrent_if_due; then
        transfer_checkpoint webui_failed || return 1
        finish 0 "Data processing completed; VueTorrent update failed independently and existing Web UI was retained"
    fi
    transfer_checkpoint complete || return 1


    ###########################################################################
    # Complete
    ###########################################################################

    finish 0 \
        "Data Management v$SCRIPT_VERSION completed successfully"
}


if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
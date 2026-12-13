#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="3.28.2"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'media_stack_report.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Provide the single compact weekly media-stack report.
# WORKFLOW: Read native summaries, schedules and receipts; group findings; derive sufficiently
#   sampled freshness and protected-work horizons; compare timing with measured runtimes.
# SAFETY LIMITS: Reporting does not repair applications, edit configuration or infer success
#   from missing/stale evidence; retain bounded reports.
# COORDINATION: Combine MetaFusion, Kometa, Recyclarr, ImageMaid, pipeline, integrity, cleanup,
#   Plex, backup and update evidence.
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
# END SHARED PATH DISCOVERY
# BEGIN AUTOMATION EVIDENCE
# shellcheck shell=bash
ae_space_receipt() {
    # A bounded explanation, never an instruction to discard protected files.
    local root="$1" need="$2" reserve="$3" destination="$4" owner="$5" available tmp
    [[ "$need" =~ ^[0-9]+$ && "$reserve" =~ ^[0-9]+$ && -d "$root" && ! -L "$destination" ]] || return 1
    available=$(df -PB1 -- "$root" | awk 'NR==2{print $4}') || return 1
    [[ "$available" =~ ^[0-9]+$ ]] || return 1
    mkdir -p "${destination%/*}" || return 1
    tmp=$(mktemp "${destination%/*}/.space.XXXXXX") || return 1
    jq -nc --arg owner "$owner" --arg path "$root" --argjson at "$(date +%s)" --argjson available "$available" --argjson need "$need" --argjson reserve "$reserve" '
      {schema:1,owner:$owner,epoch:$at,path:$path,availableBytes:$available,requiredBytes:($need+$reserve),reserveBytes:$reserve,
       shortfallBytes:([0,$need+$reserve-$available]|max),status:(if $available>=$need+$reserve then "SUFFICIENT" else "SHORTFALL" end),
       protected:"Minimum successful backup generations, pending journals and unresolved recovery evidence remain protected",
       cleanup:"Only existing producer retention, expired partials and bounded log/report policies may reclaim space; no extra deletion authorized"}' >"$tmp" &&
      chmod 600 "$tmp" && mv -f "$tmp" "$destination" || { rm -f "$tmp";return 1; }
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

stack_discover_findings() {
    md_role kometa KOMETA_CONTAINER || KOMETA_CONTAINER=""
    md_role imagemaid REPORT_FALLBACK_CONTAINER || REPORT_FALLBACK_CONTAINER=""
    md_role metafusion METAFUSION_CONTAINER || { METAFUSION_PATH_DISCOVERY_ERROR="MetaFusion role absent or ambiguous";METAFUSION_FINDINGS_FILE="";return 0; }
    local paths
    METAFUSION_PATH_DISCOVERY_ERROR=""
    [[ -z "$METAFUSION_FINDINGS_FILE" ]] || return 0
    if paths=$(pd_query map "$METAFUSION_CONTAINER" "$METAFUSION_FINDINGS_NATIVE_PATH");then
        METAFUSION_FINDINGS_FILE=$(jq -er .hostPath <<<"$paths") || return 1
        [[ "${1:-false}" == true ]] || pd_record "$STATE_DIR/state/path-discovery.json" metafusion "$paths" || return 1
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
set -uo pipefail
STATE_DIR="${STATE_DIR:-/mnt/vault/cloud/logs/script/media_stack_report}"
STATUS_DIR="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}"
NOTIFY_BIN="${NOTIFY_BIN:-/usr/local/emhttp/webGui/scripts/notify}"
# Weekly reporting is read-only; native applications own metadata/artwork work.
# No extra schedule: Sunday 11:55 Singapore time matches an existing invocation.
# Watchdog retains Kometa scope history and bounded 14-day scheduled-job reviews; native logs are not
# copied/reparsed here. Never infer a fix from a skipped collection or one clean run.
KOMETA_CONTAINER="" # Resolved by verified installed role for each invocation.
REPORT_FALLBACK_CONTAINER="" # Optional discovered ImageMaid renderer.
STACK_REPORT_RENDERER_LOCK_DIR="${STACK_REPORT_RENDERER_LOCK_DIR:-/run/media-stack-report-renderers}"
STACK_REPORT_RENDERER='not_selected'
WATCHDOG_STATE_FILE="${WATCHDOG_STATE_FILE:-/mnt/vault/cloud/logs/script/docker_service_watchdog/state/state.json}"
WEEKLY_REPORT_TIMEZONE="${WEEKLY_REPORT_TIMEZONE:-Asia/Singapore}"
WEEKLY_REPORT_WEEKDAY="${WEEKLY_REPORT_WEEKDAY:-7}" # Monday=1, Sunday=7.
WEEKLY_REPORT_HOUR="${WEEKLY_REPORT_HOUR:-11}"
WEEKLY_REPORT_MINUTE="${WEEKLY_REPORT_MINUTE:-55}"
WEEKLY_REPORT_MAX_ITEMS=20
METAFUSION_FINDINGS_FILE="${METAFUSION_FINDINGS_FILE:-}"
METAFUSION_CONTAINER="" # Resolved by installed role; ambiguous matches are held.
METAFUSION_FINDINGS_NATIVE_PATH="${METAFUSION_FINDINGS_NATIVE_PATH:-/config/reports/findings-latest.json}"
METAFUSION_FINDINGS_MAX_BYTES=$((32*1024*1024))
# Existing producers supply workflow evidence. The bounded pipeline collector
# adds native read-only GETs; it never scans physical media or triggers app actions.
MEDIA_HEALTH_STATE_FILE="${MEDIA_HEALTH_STATE_FILE:-/mnt/vault/cloud/logs/script/media_health_monitor/state/state.json}"
MEDIA_INTEGRITY_RECEIPT_FILE="${MEDIA_INTEGRITY_RECEIPT_FILE:-$STATUS_DIR/media_integrity_audit.json}"
MEDIA_CLEANUP_RECEIPT_FILE="${MEDIA_CLEANUP_RECEIPT_FILE:-/mnt/vault/cloud/logs/script/media_cleanup/receipts/latest-full-run.json}"
PLEX_MAINTENANCE_RECEIPT_FILE="${PLEX_MAINTENANCE_RECEIPT_FILE:-$STATUS_DIR/media_plex_dbrepair.json}"
MEDIA_BACKUP_RECEIPT_FILE="${MEDIA_BACKUP_RECEIPT_FILE:-$STATUS_DIR/backup_media_remote.json}"
MEDIA_BACKUP_SUCCESS_FILE="${MEDIA_BACKUP_SUCCESS_FILE:-$STATUS_DIR/backup_media_remote.last-success.json}"
VAULT_BACKUP_RECEIPT_FILE="${VAULT_BACKUP_RECEIPT_FILE:-$STATUS_DIR/backup_vault_remote.json}"
VAULT_BACKUP_ACK_FILE="${VAULT_BACKUP_ACK_FILE:-$STATUS_DIR/iss-backup-delivered.json}"
VAULT_BACKUP_REQUEST_FILE="${VAULT_BACKUP_REQUEST_FILE:-$STATUS_DIR/iss-backup-request.json}"
RESTORE_DRILL_RECEIPT_FILE="${RESTORE_DRILL_RECEIPT_FILE:-$STATUS_DIR/backup_restore_drill.json}"
ISS_RESTORE_DRILL_RECEIPT_FILE="${ISS_RESTORE_DRILL_RECEIPT_FILE:-/mnt/vault/cloud/logs/script/backup_vault_remote/receipts/restore-drill-latest.json}"
MEDIA_UPDATE_STATE_FILE="${MEDIA_UPDATE_STATE_FILE:-/mnt/vault/cloud/logs/script/system_update_coordinator/state/state.json}"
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
    [[ ! -d "$STATE_DIR" ]] || usr_ops_append_log "$STATE_DIR/logs/media-stack-report.log" "$line"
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
    local program="$1" epoch="$2" input="$3" result="$4" preview="$5" renderer fd attempt rc bootstrap bytes seen='|'
    # Keep the renderer below Linux's per-argument limit. Code and JSON use a
    # bounded, length-framed stdin stream; neither is shell-evaluated.
    bytes=$(LC_ALL=C printf '%s' "$program" | wc -c) || return 1
    ((bytes>0 && bytes<=1048576)) || return 1
    [[ -f "$input" && ! -L "$input" ]] && (( $(stat -c %s "$input")<=67108864 )) || return 1
    bootstrap='import sys,io
n=sys.stdin.buffer.readline(16)
if not n.endswith(b"\n") or not n.strip().isdigit(): raise ValueError("Invalid renderer frame")
n=int(n)
if not 0<n<=1048576: raise ValueError("Renderer program exceeds limit")
p=sys.stdin.buffer.read(n)
d=sys.stdin.buffer.read(67108865)
if len(p)!=n or len(d)>67108864: raise ValueError("Incomplete/oversized renderer input")
sys.stdin=io.StringIO(d.decode("utf-8"))
exec(compile(p.decode("utf-8"),"<weekly-renderer>","exec"),{"__name__":"__main__"})'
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
        rc=0
        { printf '%s\n' "$bytes"; printf '%s' "$program"; cat "$input"; } |
        timeout --kill-after=3 25 docker exec -i "$renderer" python3 -c "$bootstrap" "$epoch" \
          "$WEEKLY_REPORT_TIMEZONE" "$WEEKLY_REPORT_WEEKDAY" "$WEEKLY_REPORT_HOUR" "$WEEKLY_REPORT_MINUTE" \
          "$WEEKLY_REPORT_MAX_ITEMS" "$preview" "$renderer" >"$attempt" 2>"$attempt.err" || rc=$?
        if ((rc==0)) && jq -e '.state.schema==1 and (.body|type=="string")' "$attempt" >/dev/null 2>&1;then
            mv "$attempt" "$result" || { rm -f "$attempt" "$attempt.err";exec {fd}>&-;return 1; }
            rm -f "$attempt.err";exec {fd}>&-
            STACK_REPORT_RENDERER="$renderer"
            [[ "$renderer" == "$KOMETA_CONTAINER" ]] || log INFO "Weekly report rendered by fallback worker $renderer"
            return 0
        fi
        rm -f "$attempt" "$attempt.err";exec {fd}>&-
        log WARNING "Renderer $renderer failed (exit=$rc) or returned invalid report evidence; trying the next configured worker"
    done
    return 1
}

# Stable, bounded producer snapshot. Invalid evidence is represented, never silently clean.
# SECTION: Producer evidence
# Read bounded saved receipts; missing evidence is not proof of success.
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

# BEGIN MEDIA PIPELINE COLLECTOR
# Read-only native GETs; keys remain inside PHP and are never returned to Bash.
stack_pipeline_collect() {
    local output="$1" previous="$2" rc=0
    MEDIA_PIPELINE_EMBEDDED=1 timeout --kill-after=3 110 php -d memory_limit=192M -d display_errors=stderr /dev/stdin "$previous" >"$output" 2>"$output.err" <<'PIPELINE_PHP'
<?php
// Read-only, bounded native API collector. Credentials never leave this process.
// Config paths are resolved from current Docker mounts, never guessed host paths.
function mpText($v,$max=500){
    return is_scalar($v)?mbSafe(preg_replace('/[\x00-\x1f]+/',' ',(string)$v),$max):'';
}
function mbSafe($v,$n){
    return function_exists('mb_strcut')?mb_strcut($v,0,$n,'UTF-8'):substr($v,0,$n);
}
function mpEpoch($v){
    if(is_numeric($v))return (int)$v;
    $t=is_string($v)?strtotime($v):false;
    return $t===false?0:$t;
}
function mpExec($args){
    $pipes=[];
    $p=proc_open(array_merge(['timeout','--kill-after=2','10'],$args),[0=>['pipe','r'],1=>['pipe','w'],2=>['file','/dev/null','a']],$pipes);
    if(!is_resource($p))throw new Exception('Docker inventory unavailable');
    fclose($pipes[0]);
    $v=stream_get_contents($pipes[1],16777217);
    fclose($pipes[1]);
    $rc=proc_close($p);
    if($rc||strlen($v)>16777216)throw new Exception('Docker inventory incomplete');
    return $v;
}
function mpConfig($c,$native){
    $best=null;
    $len=-1;
    foreach($c['Mounts']??[] as $m){
        $d=rtrim($m['Destination'],'/');
        if(($native===$d||str_starts_with($native,$d.'/'))&&strlen($d)>$len){
            $best=$m;
            $len=strlen($d);
        }
    }
    if(!$best||$best['Type']!=='bind')throw new Exception('Native configuration bind unavailable');
    $p=rtrim($best['Source'],'/').substr($native,$len);
    if(is_link($p)||!is_file($p)||!is_readable($p)||filesize($p)>8388608)throw new Exception('Native configuration unavailable');
    return file_get_contents($p);
}
function mpConnection($c,$port,$base='',$ssl=false,$headers=[],$query=[]){
    if(!is_numeric($port)||$port<1||$port>65535||($base!==''&&!preg_match('#^/[A-Za-z0-9/_-]*$#',$base)))throw new Exception('Native API route invalid');
    $routes=[];
    $bind=$c['NetworkSettings']['Ports'][$port.'/tcp']??[];
    foreach($bind as $b){
        $host=$b['HostIp'];
        if(in_array($host,['0.0.0.0','::','']))$host='127.0.0.1';
        if(filter_var($host,FILTER_VALIDATE_IP,FILTER_FLAG_IPV4))$routes[]=$host.':'.$b['HostPort'];
    }
    if(($c['HostConfig']['NetworkMode']??'')==='host')$routes[]='127.0.0.1:'.$port;
    foreach($c['NetworkSettings']['Networks']??[] as $n){
        $ip=$n['IPAddress']??'';
        if(filter_var($ip,FILTER_VALIDATE_IP,FILTER_FLAG_IPV4))$routes[]=$ip.':'.$port;
    }
    if(!$routes)throw new Exception('No verified native API route');
    return ['routes'=>array_values(array_unique($routes)),'base'=>rtrim($base,'/'),'ssl'=>$ssl,'headers'=>$headers,'query'=>$query];
}
function mpGet($conn,$path,$query=[],$xml=false){
    global $mpCalls,$mpStarted;
    $mpCalls++;
    if($mpCalls>90||microtime(true)-$mpStarted>85)throw new Exception('Bounded API budget reached');
    $error='Native API unavailable';
    foreach(array_slice($conn['routes'],0,2) as $route){
        $url=($conn['ssl']?'https':'http').'://'.$route.$conn['base'].$path;
        $q=array_merge($conn['query'],$query);
        if($q)$url.='?'.http_build_query($q);
        $ch=curl_init($url);
        $body='';
        $overflow=false;
        curl_setopt_array($ch,[CURLOPT_HTTPGET=>true,CURLOPT_RETURNTRANSFER=>false,CURLOPT_PROXY=>'',CURLOPT_CONNECTTIMEOUT=>2,CURLOPT_TIMEOUT=>5,CURLOPT_FOLLOWLOCATION=>false,CURLOPT_HTTPHEADER=>$conn['headers'],CURLOPT_WRITEFUNCTION=>function($ch,$chunk)use(&$body,&$overflow){
            if(strlen($body)+strlen($chunk)>16777216){
                $overflow=true;return 0;
            }
            $body.=$chunk;return strlen($chunk);
        }
        ]);
        $ok=curl_exec($ch);
        $status=curl_getinfo($ch,CURLINFO_RESPONSE_CODE);
        curl_close($ch);
        if(!$ok||$status!==200){
            $error=$overflow?'Native response exceeds limit':($status?'Native API HTTP '.$status:'Native API transport unavailable');
            continue;
        }
        if($xml){
            $v=@simplexml_load_string($body,'SimpleXMLElement',LIBXML_NONET);
            if(!$v)throw new Exception('Native XML invalid');
            return $v;
        }
        $v=json_decode($body,true,512,JSON_THROW_ON_ERROR);
        if(!is_array($v))throw new Exception('Native response schema invalid');
        return $v;
    }
    throw new Exception($error);
}
function mpIni($raw){
    $out=[];
    $section='';
    $sub=false;
    foreach(explode("\n",$raw) as $line){
        $line=trim($line);
        if(preg_match('/^\[\[/', $line)){
            $sub=true;
            continue;
        }
        if(preg_match('/^\[([^\]]+)\]$/',$line,$m)){
            $section=$m[1];
            $sub=false;
            continue;
        }
        if(!$sub&&$section!==''&&preg_match('/^([A-Za-z0-9_]+)\s*=\s*(.*)$/',$line,$m))$out[$section][$m[1]]=trim($m[2]," \t\r\"'");
    }
    return $out;
}
function mpSubtitleEpoch($value,$c){
    $zone='';
    foreach($c['Config']['Env']??[] as $e)if(str_starts_with($e,'TZ='))$zone=substr($e,3);
    if(!$zone||!is_string($value)||!preg_match('#^\d{2}/\d{2}/\d{2} \d{2}:\d{2}:\d{2}$#',$value))return 0;
    try{
        $d=DateTimeImmutable::createFromFormat('!m/d/y H:i:s',$value,new DateTimeZone($zone));
        return $d?$d->getTimestamp():0;
    }
    catch(Throwable $e){
        return 0;
    }
}
function mpFields($r,$fields){
    $v=[];
    foreach($fields as $k)$v[$k]=$r[$k]??null;
    return $v;
}
function mpPages($conn,$path,$kind,$extra=[],$cutoff=0){
    $rows=[];
    $complete=false;
    $total=null;
    for($i=0;$i<($kind==='seerr'?10:4);$i++){
        $q=$kind==='seerr'?['take'=>100,'skip'=>$i*100,'sort'=>'modified']:['start'=>$i*250,'length'=>250];
        $p=mpGet($conn,$path,array_merge($q,$extra));
        $part=$p[$kind==='seerr'?'results':'data']??null;
        if(!is_array($part)||!array_is_list($part))throw new Exception('Native page schema invalid');
        $total=$kind==='seerr'?($p['pageInfo']['results']??null):($p['total']??null);
        $rows=array_merge($rows,$part);
        if($cutoff&&$part&&mpEpoch(end($part)['updatedAt']??'')<$cutoff){
            $complete=true;
            break;
        }
        if(count($part)<($kind==='seerr'?100:250)||(is_numeric($total)&&count($rows)>=$total)){
            $complete=true;
            break;
        }
    }
    return ['rows'=>$rows,'complete'=>$complete,'total'=>$total];
}
function mpArr($c){
    $x=@simplexml_load_string(mpConfig($c,'/config/config.xml'),'SimpleXMLElement',LIBXML_NONET);
    if(!$x||(string)$x->ApiKey==='')throw new Exception('Arr native configuration invalid');
    $ssl=strtolower((string)$x->EnableSsl)==='true';
    $a=mpConnection($c,(int)($ssl?$x->SslPort:$x->Port),(string)$x->UrlBase,$ssl,['X-Api-Key: '.(string)$x->ApiKey]);
    $info=mpGet($a,'/api');
    $version=$info['current']??null;
    if(!in_array($version,['v3','v5'],true))throw new Exception('Arr API contract unsupported');
    $a['base'].='/api/'.$version;
    return $a;
}
function mpArrHistory($a,$kind,$cutoff,$fetch=null){
    global $mpCalls,$mpStarted;
    $fetch ??= 'mpGet';
    $pageSize=1000;$pageLimit=12;$pages=0;$oldest=null;
    $events=[];
    $complete=false;
    for($page=1;$page<=$pageLimit;$page++){
        // Reserve bounded runtime/calls for the remaining pipeline collectors.
        if(($mpCalls??0)>=40||microtime(true)-($mpStarted??microtime(true))>40)break;
        $h=$fetch($a,'/history',['page'=>$page,'pageSize'=>$pageSize,'sortKey'=>'date','sortDirection'=>'descending']);$pages++;
        if(($h['page']??$page)!=$page||($h['pageSize']??$pageSize)!=$pageSize)throw new Exception('Arr history pagination contract differs');
        $rs=$h['records']??null;
        if(!is_array($rs)||!array_is_list($rs)||count($rs)>$pageSize)throw new Exception('Arr history schema invalid');
        $old=false;
        foreach($rs as $row){
            $at=mpEpoch($row['date']??'');
            if(!$at||!isset($row['id'])||!is_int($row['id'])||$row['id']<=0)throw new Exception('Arr history identity/timestamp invalid');
            $oldest=$oldest===null?$at:min($oldest,$at);
            if($at<$cutoff){
                $old=true;
                continue;
            }
            $data=$row['data']??[];
            $events[]=['id'=>$kind.':'.($row['id']??''),'at'=>$at,'event'=>$row['eventType']??'','parentId'=>$row[$kind==='sonarr'?'seriesId':'movieId']??null,'targetId'=>$row[$kind==='sonarr'?'episodeId':'movieId']??null,'fileId'=>$row[$kind==='sonarr'?'episodeFileId':'movieFileId']??null,'downloadId'=>mpText($row['downloadId']??'',100),'reason'=>mpText($data['reason']??'',100)];
        }
        if($old||count($rs)<$pageSize||($h['totalRecords']??PHP_INT_MAX)<=$page*$pageSize){
            $complete=true;
            break;
        }
    }
    return ['events'=>$events,'complete'=>$complete,'limited'=>!$complete,'pages'=>$pages,'pageSize'=>$pageSize,'oldestAt'=>$oldest];
}
function mpCollect(){
    global $mpCalls,$mpStarted;
    $mpCalls=0;
    $mpStarted=microtime(true);
    $now=time();
    $previous=[];
    $previousFile=$GLOBALS['argv'][1]??'';
    if($previousFile&&is_file($previousFile)&&!is_link($previousFile)&&filesize($previousFile)<8388608){
        $saved=json_decode(file_get_contents($previousFile),true);
        $previous=$saved['pipeline']??[];
    }
    $out=['schema'=>1,'observedAt'=>$now,'coverage'=>[],'apps'=>[],'requests'=>[],'movies'=>[],'series'=>[],'episodes'=>[],'events'=>[],'subtitleWanted'=>[],'subtitleHealth'=>[],'plex'=>['complete'=>false,'items'=>[]],'playback'=>null];
    $ids=preg_split('/\s+/',trim(mpExec(['docker','ps','-aq'])),-1,PREG_SPLIT_NO_EMPTY);
    if(!$ids)return $out;
    $inventory=json_decode(mpExec(array_merge(['docker','inspect'],$ids)),true,512,JSON_THROW_ON_ERROR);
    if(count($inventory)!==count($ids))throw new Exception('Docker inventory changed');
    $profiles=[];
    foreach($inventory as $c){
        $name=ltrim($c['Name'],'/');
        $image=strtolower($c['Config']['Image']??'');
        foreach(['seerr','sonarr','radarr','bazarr','tautulli'] as $p)if(($c['Config']['Labels']['unraid.media.role']??'')===$p||preg_match('#(?:/|^)'.preg_quote($p,'#').'(?::|@|$)#',$image))$profiles[$p][]=$c;
        if(preg_match('~(?:^|/)(plex|plexmediaserver|pms-docker)(?::|@|$)~i',$image)||($c['Config']['Labels']['unraid.media.plex']??'')==='true'){
            $primaryId=$previous['primaryPlexMachineId']??'';
            if($primaryId!==''){
                try{$prefs=@simplexml_load_string(mpConfig($c,'/config/Library/Application Support/Plex Media Server/Preferences.xml'),'SimpleXMLElement',LIBXML_NONET);if((string)($prefs['MachineIdentifier']??'')===$primaryId)$profiles['plex'][]=$c;}catch(Throwable $ignored){}
            }elseif($name===(getenv('PIPELINE_PLEX_CONTAINER')?:'plex-media-server'))$profiles['plex'][]=$c;
        }
    }
    foreach($profiles as $profile=>$matches){
        $out['coverage'][$profile]=['complete'=>false,'detail'=>'Collection not completed'];
        if(count($matches)!==1){
            $out['coverage'][$profile]['detail']='Ambiguous installed application identity';
            continue;
        }
        $c=$matches[0];
        $out['apps'][$profile]=ltrim($c['Name'],'/');
        if(($c['State']['Running']??false)!==true){
            $out['coverage'][$profile]['detail']='Installed application is stopped';
            continue;
        }
        try{
            if(in_array($profile,['sonarr','radarr'])){
                $a=mpArr($c);
                $tagRows=mpGet($a,'/tag');
                $tags=[];
                foreach($tagRows as $tag)if(isset($tag['id'],$tag['label']))$tags[$tag['id']]=$tag['label'];
                $rows=mpGet($a,$profile==='sonarr'?'/series':'/movie');
                if(!array_is_list($rows))throw new Exception('Arr catalogue invalid');
                foreach($rows as $row){
                    $v=mpFields($row,['id','title','monitored','tmdbId','tvdbId','imdbId','hasFile','movieFileId','isAvailable','seasons','statistics','digitalRelease','physicalRelease','inCinemas','status','minimumAvailability']);
                    $v['tagLabels']=[];
                    foreach($row['tags']??[] as $tag)if(isset($tags[$tag]))$v['tagLabels'][]=$tags[$tag];
                    $v['importedAt']=mpEpoch($row['movieFile']['dateAdded']??'');
                    $v['fileId']=$row['movieFile']['id']??null;
                    $out[$profile==='sonarr'?'series':'movies'][]=$v;
                }
                $hist=mpArrHistory($a,$profile,$now-7*86400);
                $out['events']=array_merge($out['events'],$hist['events']);
                $out['coverage'][$profile.'History']=['complete'=>$hist['complete'],'limited'=>$hist['limited'],'pages'=>$hist['pages'],'oldestAt'=>$hist['oldestAt'],'detail'=>$hist['complete']?'Seven-day native history covered':'Weekly history counts are partial within the bounded collection budget; current workflow evidence remains available'];
                $out['_arr'][$profile]=$a;
            }
            elseif($profile==='seerr'){
                $d=json_decode(mpConfig($c,'/app/config/settings.json'),true,512,JSON_THROW_ON_ERROR);
                $out['seerrServerId']=$d['plex']['machineId']??null;
            $key=$d['main']['apiKey']??'';
                if(!$key)throw new Exception('Native request API key unavailable');
                $port=5055;foreach($c['Config']['Env']??[] as $env)if(preg_match('/^PORT=([0-9]+)$/',$env,$m))$port=(int)$m[1];
            $a=mpConnection($c,$port,'',false,['X-Api-Key: '.$key]);
                $combined=[];
                $requestComplete=true;
                foreach(['processing','failed','available'] as $filter){
                    $pg=mpPages($a,'/api/v1/request','seerr',['filter'=>$filter],$filter==='available'?$now-7*86400:0);
                    $requestComplete=$requestComplete&&$pg['complete'];
                    foreach($pg['rows'] as $q)$combined[$q['id']]=$q;
                }
                foreach($combined as $row){
                    $v=mpFields($row,['id','status','type','is4k','createdAt','updatedAt','seasons']);
                    $v['media']=mpFields($row['media']??[],['id','tmdbId','tvdbId','status','status4k','mediaType','plexRatingKey','externalServiceId','externalServiceId4k']);
                    $out['requests'][]=$v;
                }
                $out['coverage'][$profile]=['complete'=>$requestComplete,'detail'=>$requestComplete?'Active/failed requests and seven-day available requests covered':'Request page limit reached; older requests unverified'];
                continue;
            }
            elseif($profile==='bazarr'){
                $raw=mpConfig($c,'/config/config/config.yaml');
                $key='';
                $port=6767;
                $base='';
                $section='';
                foreach(explode("\n",$raw) as $line){
                    if(preg_match('/^([a-zA-Z_]+):\s*$/',$line,$m))$section=$m[1];
                    if(preg_match('/^  ([a-zA-Z_]+):\s*(.*?)\s*$/',$line,$m)){
                        $value=trim($m[2]," \t\r\"'");
                        if($section==='auth'&&$m[1]==='apikey')$key=$value;
                        if($section==='general'&&$m[1]==='port')$port=(int)$value;
                        if($section==='general'&&$m[1]==='base_url'&&!in_array($value,['null','None','~']))$base=$value;
                    }
                }
                if(!$key)throw new Exception('Subtitle API configuration unavailable');
                $a=mpConnection($c,$port,$base,false,['X-API-KEY: '.$key]);
                $health=mpGet($a,'/api/system/health');
                $out['subtitleHealth']=$health['data']??[];
                foreach(['episodes','movies'] as $kind){
                    $pg=mpPages($a,'/api/'.$kind.'/wanted','bazarr');
                    foreach($pg['rows'] as $row)$out['subtitleWanted'][]=array_merge(mpFields($row,['title','seriesTitle','episodeTitle','episode_number','missing_subtitles','sonarrSeriesId','sonarrEpisodeId','radarrId']),['kind'=>$kind]);
                    $out['coverage']['subtitles-'.$kind]=['complete'=>$pg['complete'],'detail'=>$pg['complete']?'Required subtitle wanted list covered':'Subtitle page limit; observed titles only'];
                    $hist=mpPages($a,'/api/'.$kind.'/history','bazarr');
                    foreach($hist['rows'] as $row){
                        $at=mpSubtitleEpoch($row['parsed_timestamp']??null,$c);
                        if($at>=$now-7*86400)$out['events'][]=['id'=>'subtitle:'.$kind.':'.($row['id']??''),'at'=>$at,'event'=>'subtitle-action','action'=>$row['action']??null,'targetId'=>$row[$kind==='episodes'?'sonarrEpisodeId':'radarrId']??null];
                    }
                    $out['coverage']['subtitle-history-'.$kind]=['complete'=>$hist['complete']||(!empty($hist['rows'])&&mpSubtitleEpoch(end($hist['rows'])['parsed_timestamp']??null,$c)>0&&mpSubtitleEpoch(end($hist['rows'])['parsed_timestamp']??null,$c)<$now-7*86400),'detail'=>'Native subtitle history; bounded pages'];
                }
            }
            elseif($profile==='plex'){
                $x=@simplexml_load_string(mpConfig($c,'/config/Library/Application Support/Plex Media Server/Preferences.xml'),'SimpleXMLElement',LIBXML_NONET);
                $out['plex']['machineId']=(string)($x['MachineIdentifier']??'');
            $token=(string)($x['PlexOnlineToken']??'');
                if(!$token)throw new Exception('Plex token unavailable');
                $a=mpConnection($c,32400,'',false,['X-Plex-Token: '.$token]);
                $sections=mpGet($a,'/library/sections',[],true);
                $complete=true;
                $unknownGuidTypes=[];
                foreach($sections->Directory as $dir){
                    $type=(string)$dir['type'];
                    if(!in_array($type,['movie','show']))continue;
                    $key=(string)$dir['key'];
                    if(!ctype_digit($key))throw new Exception('Plex section identity invalid');
                    $sectionComplete=false;
                    for($offset=0;$offset<8000;$offset+=500){
                        $doc=mpGet($a,'/library/sections/'.$key.'/all',['includeGuids'=>1,'X-Plex-Container-Start'=>$offset,'X-Plex-Container-Size'=>500],true);
                        $items=$type==='movie'?$doc->Video:$doc->Directory;
                        foreach($items as $item){
                            $guids=[];
                            foreach($item->Guid as $g)if(preg_match('#^(tmdb|tvdb|imdb)://[A-Za-z0-9]+$#',(string)$g['id']))$guids[]=(string)$g['id'];
                            if(!$guids)$unknownGuidTypes[$type]=true;
                            if($guids)$out['plex']['items'][]=['key'=>(string)$item['ratingKey'],'type'=>$type,'title'=>mpText((string)$item['title'],200),'guids'=>$guids,'addedAt'=>(int)$item['addedAt'],'section'=>$key];
                        }
                        $size=(int)$doc['size'];
                        $total=(int)($doc['totalSize']??$size);
                        if($offset+$size>=$total){
                            $sectionComplete=true;
                            break;
                        }
                        if(!$size)break;
                    }
                    $complete=$complete&&$sectionComplete;
                }
                $out['plex']['complete']=$complete;
                $out['plex']['unknownGuidTypes']=array_keys($unknownGuidTypes);
                $out['coverage'][$profile]=['complete'=>$complete,'detail'=>$complete?'Plex primary-library GUID catalogue covered':'Plex catalogue limit; absence not proven'];
                continue;
            }
            elseif($profile==='tautulli'){
                $d=mpIni(mpConfig($c,'/config/config.ini'));
                $g=$d['General']??[];
                if(empty($g['api_key'])||($g['api_enabled']??1)==0)throw new Exception('Playback history API disabled');
                $a=mpConnection($c,(int)($g['http_port']??8181),rtrim($g['http_root']??'','/'),($g['enable_https']??0)==1,[],['apikey'=>$g['api_key']]);
                $v=mpGet($a,'/api/v2',['cmd'=>'get_history','length'=>250,'start_date'=>date('Y-m-d',$now-7*86400)]);
                if(($v['response']['result']??'')!=='success')throw new Exception('Playback API response unverified');
                $h=$v['response']['data'];
                $out['playback']=['observed'=>count($h['data']??[]),'total'=>$h['recordsFiltered']??null,'complete'=>($h['recordsFiltered']??PHP_INT_MAX)<=250,'note'=>'Recorded playback sessions only; aborted playback is not automatically an error'];
            }
            $out['coverage'][$profile]=['complete'=>true,'detail'=>'Native read-only API response validated'];
        }
        catch(Throwable $e){
            $out['coverage'][$profile]=['complete'=>false,'detail'=>mpText($e->getMessage())];
        }
    }
    // Verify aired requested TV episodes only for a bounded exact-parent set.
    $needed=[];
    foreach($out['requests'] as $q){
        if(!in_array($q['status'],[2,4])||($q['type']??$q['media']['mediaType']??'')!=='tv')continue;
        foreach($out['series'] as $s)if(!empty($q['media']['tvdbId'])&&$s['tvdbId']===$q['media']['tvdbId']&&$s['monitored']&&(($s['statistics']['episodeFileCount']??0)<($s['statistics']['episodeCount']??1)))$needed[$s['id']]=true;
    }
    $targets=array_keys($needed);
    $offset=count($targets)?max(0,(int)($previous['episodeOffset']??0))%count($targets):0;
    $targets=array_merge(array_slice($targets,$offset),array_slice($targets,0,$offset));
    $out['episodeOffset']=count($targets)?($offset+24)%count($targets):0;
    foreach(array_slice($targets,0,24) as $id){
        try{
            $rows=mpGet($out['_arr']['sonarr'],'/episode',['seriesId'=>$id]);
            if(!array_is_list($rows))throw new Exception('Episode catalogue invalid');
            foreach($rows as $row)$out['episodes'][(string)$id][]=mpFields($row,['id','seriesId','tvdbId','seasonNumber','episodeNumber','monitored','hasFile','episodeFileId','airDateUtc']);
        }
        catch(Throwable $e){
            $out['coverage']['episodes-'.$id]=['complete'=>false,'detail'=>mpText($e->getMessage())];
        }
    }
    if(count($needed)>24)$out['coverage']['requested-episodes']=['complete'=>false,'detail'=>'Targeted episode budget reached; no missing-episode inference for uncollected shows'];
    $after=preg_split('/\s+/',trim(mpExec(['docker','ps','-aq'])),-1,PREG_SPLIT_NO_EMPTY);
    sort($ids);
    sort($after);
    if($ids!==$after)$out['coverage']['inventory']=['complete'=>false,'detail'=>'Docker inventory changed during observation; previous event evidence retained'];
    unset($out['_arr']);
    $out['apiCalls']=$mpCalls;
    $out['durationSeconds']=round(microtime(true)-$mpStarted,3);
    return $out;
}
if(realpath($GLOBALS['argv'][0]??'')===__FILE__ || getenv('MEDIA_PIPELINE_EMBEDDED')==='1'){
    try{
        echo json_encode(mpCollect(),JSON_THROW_ON_ERROR|JSON_INVALID_UTF8_SUBSTITUTE),"\n";
    }
    catch(Throwable $e){
        echo json_encode(['schema'=>1,'observedAt'=>time(),'coverage'=>['inventory'=>['complete'=>false,'detail'=>mpText($e->getMessage())]],'apps'=>[]]),"\n";
        exit(1);
    }
}
PIPELINE_PHP
    rc=$?
    if ((rc!=0)) || ! jq -e '.schema==1 and (.observedAt|type)=="number" and (.coverage|type)=="object"' "$output" >/dev/null 2>&1;then
        jq -n --argjson now "$(date +%s)" '{schema:1,observedAt:$now,apps:{},coverage:{collector:{complete:false,detail:"Read-only collector failed or exceeded its bounded runtime; existing workflow evidence retained"}}}' >"$output" || return 1
    fi
    rm -f "$output.err"
}
# END MEDIA PIPELINE COLLECTOR

# BEGIN MEDIA SCHEDULE CONFLICT COLLECTOR
# Read native schedules and completed timings only. Never install or edit schedules.
stack_schedule_collect() {
    local output="$1" epoch="$2"
    MEDIA_CONFLICT_COLLECTOR=1 timeout --kill-after=2 50 php -d memory_limit=128M /dev/stdin "$epoch" \
      "${USER_SCRIPTS_ROOT:-/boot/config/plugins/user.scripts/scripts}" \
      "${USER_SCRIPTS_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}" \
      "$WATCHDOG_STATE_FILE" "$STATUS_DIR" >"$output" 2>/dev/null <<'MEDIA_CONFLICT_PHP'
<?php
// Read-only schedule/runtime snapshot. Full configuration and credentials are never exported.
function scRead($path,$limit=33554432){if(is_link($path)||!is_file($path)||filesize($path)>$limit)return null;return json_decode(file_get_contents($path),true);}
function scRun(array $args){$p=proc_open($args,[0=>['pipe','r'],1=>['pipe','w'],2=>['file','/dev/null','w']],$pipes);if(!is_resource($p))return null;fclose($pipes[0]);$out=stream_get_contents($pipes[1],1048577);fclose($pipes[1]);$rc=proc_close($p);return $rc===0&&strlen($out)<=1048576?$out:null;}
function scClock($v){if(!is_string($v)||!preg_match('/^(\d{1,2}):(\d{2})$/D',trim($v),$m)||(int)$m[1]>23||(int)$m[2]>59)throw new Exception('Unsupported clock');return (int)$m[2].' '.(int)$m[1];}
function scCollect($now,$scriptRoot,$scheduleFile,$watchdog,$statusRoot,$run='scRun'){
 $out=['schema'=>1,'observedAt'=>$now,'jobs'=>[],'coverage'=>[]];$native=scRead($scheduleFile,1048576);
 if(!is_array($native))$out['coverage'][]='User Scripts schedule unavailable';
 $watch=scRead($watchdog);$watched=$watch['jobs']??[];
 foreach($native??[] as $row){
  $path=$row['script']??'';$name=basename(dirname($path));
  if(!preg_match('/^(media_[a-z_]+|backup_[a-z_]+)$/D',$name)||$path!==$scriptRoot.'/'.$name.'/script'||!is_file($path)||is_link($path)||($row['frequency']??'')==='disabled')continue;
  if(($row['frequency']??'')!=='custom'){$out['coverage'][]=$name.': event/non-custom timing not projected';continue;}
  $id='script/'.$name;$e=scRead($statusRoot.'/execution/'.$name.'.json',262144);$samples=[];
  foreach(is_array($e)&&($e['schema']??0)===1&&($e['name']??'')===$name?[$e,$e['previousRun']??null]:[] as $r)if(is_array($r)&&($r['executionStatus']??$r['status']??'')==='COMPLETED'&&($r['lastExitCode']??$r['exitCode']??-1)===0)$samples[]=['started'=>$r['startedAt']??0,'finished'=>$r['finishedAt']??0,'complete'=>true];
  $out['jobs'][$id]=['id'=>$id,'name'=>$name,'profile'=>$name,'kind'=>'script','identity'=>$path,'events'=>[['cron'=>$row['custom']??'','timezone'=>'Asia/Singapore']],'samples'=>$samples];
 }
 $before=$run(['timeout','8','docker','ps','-aq','--no-trunc']);
 if($before===null){$out['coverage'][]='Installed Docker inventory unavailable';return $out;}
 $ids=array_values(array_filter(explode("\n",trim($before))));if(count($ids)>256){$out['coverage'][]='Docker inventory limit reached';return $out;}
 $inventory=$ids?json_decode($run(array_merge(['timeout','10','docker','inspect'],$ids))??'',true):[];
 $after=$run(['timeout','8','docker','ps','-aq','--no-trunc']);$a=$ids;$b=array_values(array_filter(explode("\n",trim($after??''))));sort($a);sort($b);
 if(!is_array($inventory)||count($inventory)!==count($ids)||count(array_unique(array_column($inventory,'Id')))!==count($ids)||array_diff($ids,array_column($inventory,'Id'))||$after===null||$a!==$b){$out['coverage'][]='Docker inventory changed/unverified';return $out;}
 $deadline=microtime(true)+25;
 foreach($inventory as $c){
  $image=$c['Config']['Image']??'';$name=ltrim($c['Name']??'','/');
  if(!preg_match('/^[A-Za-z0-9][A-Za-z0-9_.-]*$/D',$name))continue;
  if(!preg_match('~(?:^|/)(kometa|metafusion|imagemaid|recyclarr|sabnzbd)(?::|@|$)~i',$image,$m))continue;
  $profile=strtolower($m[1]);$id='docker/'.$name;$env=[];
  foreach($c['Config']['Env']??[] as $v){$p=explode('=',$v,2);if(in_array($p[0],['TZ','KOMETA_TIME','KOMETA_RUN','SCHEDULE'],true))$env[$p[0]]=$p[1]??'';}
  $zone=$env['TZ']??'UTC';$events=[];$samples=[];$j=$watched[$name]??[];
  foreach(array_merge($j['runLog']['maintenance']['runs']??[] ,array_values($j['weeklyReview']['runs']??[])) as $r)if(is_array($r))$samples[]=['started'=>$r['started']??0,'finished'=>$r['finished']??0,'complete'=>($r['complete']??false)===true];
  if(in_array($j['result']??'', ['success','failed','errors'],true))$samples[]=['started'=>$j['started']??0,'finished'=>$j['finished']??0,'complete'=>true];
  try{
   if(microtime(true)>$deadline)throw new Exception('Collector budget reached');
   if($profile==='kometa'){
    if(in_array(strtolower($env['KOMETA_RUN']??'false'),['true','1'],true))throw new Exception('One-shot mode');
    $times=explode(',',$env['KOMETA_TIME']??'');foreach($times as $time)$events[]=['cron'=>scClock($time).' * * *','timezone'=>$zone];
   }elseif($profile==='imagemaid'){
    $days=['sunday'=>0,'monday'=>1,'tuesday'=>2,'wednesday'=>3,'thursday'=>4,'friday'=>5,'saturday'=>6];
    foreach(explode(',',$env['SCHEDULE']??'') as $spec){$parts=explode('|',trim($spec));$clock=scClock(array_shift($parts));$day='*';foreach($parts as $part){if(preg_match('/^weekly\((\w+)\)$/D',$part,$m)&&isset($days[strtolower($m[1])]))$day=(string)$days[strtolower($m[1])];elseif($part!=='daily'&&!preg_match('/^mode=[a-z]+$/D',$part))throw new Exception('Unknown schedule clause');}$events[]=['cron'=>$clock.' * * '.$day,'timezone'=>$zone];}
   }elseif($profile==='recyclarr'){
    $cron=$run(['timeout','5','docker','exec',$name,'cat','/tmp/crontab']);if($cron===null)throw new Exception('Cron unavailable');
    foreach(explode("\n",$cron) as $line)if(preg_match('~^\s*([^#\s]+\s+\S+\s+\S+\s+\S+\s+\S+)\s+(?:/bin/sh\s+)?/cron\.sh\s*$~D',$line,$m))$events[]=['cron'=>$m[1],'timezone'=>$zone];
   }else{
    $program=$profile==='metafusion'?"import json,yaml; from pathlib import Path; s=yaml.safe_load(Path('/config/kometa.yml').read_text()).get('settings',{}); assert isinstance(s.get('schedule'),bool); print(json.dumps({'enabled':s['schedule'],'times':s.get('run_times',[])}))":"import json,configobj; c=configobj.ConfigObj('/config/sabnzbd.ini',interpolation=False)['misc']; print(json.dumps({'rows':c.get('schedlines')}))";
    $v=json_decode($run(['timeout','5','docker','exec',$name,$profile==='sabnzbd'?'/lsiopy/bin/python3':'python3','-c',$program])??'',true);if(!is_array($v))throw new Exception('Native schedule unavailable');
    if($profile==='metafusion'){
     if(($v['enabled']??null)===false)continue;
     if(($v['enabled']??null)!==true||!is_array($v['times']??null))throw new Exception('Schedule unverified');
     foreach($v['times'] as $time)$events[]=['cron'=>scClock($time).' * * *','timezone'=>$zone];
    }else{
     if(!is_array($v['rows']??null))throw new Exception('SAB schedule unverified');
     foreach($v['rows'] as $row){$p=preg_split('/\s+/',trim($row));if(($p[0]??'')==='0')continue;if(($p[4]??'')!=='resume_post')continue;
      if(count($p)!==5||$p[0]!=='1'||!ctype_digit($p[1])||!ctype_digit($p[2])||(int)$p[1]>59||(int)$p[2]>23||!preg_match('/^(?:[1-7]+|\*)$/D',$p[3]))throw new Exception('SAB timing unverified');
      $events[]=['cron'=>$p[1].' '.$p[2].' * * '.($p[3]==='*'?'*':implode(',',array_map(fn($d)=>(int)$d%7,str_split($p[3])))),'timezone'=>$zone];
     }
    }
   }
   if(!$events){$out['coverage'][]=$name.': no recurring native slots';continue;}
   $out['jobs'][$id]=['id'=>$id,'name'=>$name,'profile'=>$profile,'kind'=>'docker','identity'=>$image,'events'=>$events,'samples'=>array_slice($samples,-192)];
  }catch(Throwable $e){$out['coverage'][]=$name.': native timing unavailable/unsupported';}
 }
 return $out;
}
if(getenv('MEDIA_CONFLICT_COLLECTOR')==='1'){
 try{$result=scCollect((int)$argv[1],$argv[2],$argv[3],$argv[4],$argv[5]);$result['jobs']=(object)$result['jobs'];echo json_encode($result,JSON_THROW_ON_ERROR),"\n";}catch(Throwable $e){echo json_encode(['schema'=>1,'observedAt'=>(int)$argv[1],'jobs'=>new stdClass,'coverage'=>['Schedule collector unavailable']]),"\n";exit(1);}
}
MEDIA_CONFLICT_PHP
    if ! jq -e '.schema==1 and (.jobs|type)=="object" and (.coverage|type)=="array"' "$output" >/dev/null 2>&1;then
        printf '{"schema":1,"jobs":{},"coverage":["Read-only schedule collector unavailable or timed out"]}' >"$output"
    fi
}
# END MEDIA SCHEDULE CONFLICT COLLECTOR

# SECTION: Weekly report assembly
# Combine current important findings and verified producer outcomes.
weekly_media_report() {
    local preview="${1:-false}" epoch input result saved mf watchdog report_state="$STATE_DIR/state/weekly-report-state.json" rc=0
    epoch=$(date +%s)
    usr_ops_storage_prepare "$STATE_DIR" || return 1
    mkdir -p "$STATE_DIR" || return 1
    stack_discover_findings "$preview" || return 1
    [[ ! -L "$report_state" && ! -L "$STATE_DIR/reports/weekly-report.txt" && ! -L "$WATCHDOG_STATE_FILE" ]] || return 1
    local space_receipt="$STATE_DIR/receipts/space-headroom.json"
    [[ "$preview" != true ]] || space_receipt=$(mktemp "$STATE_DIR/.preview-space.XXXXXX") || return 1
    ae_space_receipt "$STATE_DIR" 1843200 0 "$space_receipt" media_stack_report || { [[ "$preview" != true ]] || rm -f "$space_receipt";return 1; }
    local space_shortfall=false
    jq -e '.status=="SHORTFALL"' "$space_receipt" >/dev/null && space_shortfall=true
    [[ "$preview" != true ]] || rm -f "$space_receipt"
    if [[ "$space_shortfall" == true ]];then
      printf 'Weekly report held: insufficient report staging space; previous reports retained.\n' >&2;return 1
    fi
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
    local blockers_file="${MEDIA_CLEANUP_BLOCKERS_FILE:-/mnt/vault/cloud/logs/script/media_cleanup/state/sab/cleanup-blockers.json}"
    if [[ -f "$blockers_file" && ! -L "$blockers_file" ]] && jq -e '.schema==1 and (.downloads|type)=="object"' "$blockers_file" >/dev/null;then
        cp "$blockers_file" "$producer_dir/cleanup-blockers"
    else printf '{"schema":1,"downloads":{}}' >"$producer_dir/cleanup-blockers";fi
    if ! stack_report_read_producer "$MEDIA_HEALTH_STATE_FILE" '
      select(type=="object" and .version==17 and (.issues|type)=="object" and (.monitor|type)=="object") |
      . as $state | {version,epoch:.monitor.lastCompletedAt,status:.monitor.lastStatus,collectionCoverage:.monitor.collectionCoverage,
       sabCompletions:[.downloadLedger[]?|select((.sabCompletedAt // 0)>0)|{id,at:.sabCompletedAt}],
       archivedThisWeek:[(.monitor.historicalReviewArchive // {})[]|{app,title,archivedAt,reopenedAt,reason}],
       reconciledThisWeek:[.downloadLedger[]?|select((.arrReconciledAt // 0)>0)|{app,title,id,arrReconciledAt,reconciliationKind}],
       issues:[.issues|to_entries[]|.key as $key|.value|. as $issue|
        ($key|split(":")|last|ascii_downcase) as $download|
        ([$state.downloadLedger[$download].targets[]?|.seriesId // .movieId|select(type=="number" and .>0)]|unique) as $ids|
        {downloadId:$download,entity:(if ($ids|length)==1 then {app:($state.downloadLedger[$download].app // $issue.app),id:$ids[0]} else null end),app,title,classification,severity,stage,message,firstSeen,lastSeen,active,resolvedAt,resolutionKind,resolutionReason,ackId,
         acknowledged:((.acknowledgedSignature // "")!="" and .acknowledgedSignature==.signature)} |
        ($state.downloadLedger[$download] // {}) as $ledger |
        if .active==true and .classification=="DOWNLOAD_FLOW_REVIEW_REQUIRED" and ($state.monitor.reviewArchiveDays // 0)>0 and
          $ledger.flowEnrolled==true and ($ledger.targets|type)=="object" and ($ledger.targets|length)==0 and $ledger.reconciliationLastScanOk==true and
          ([$ledger.arrImportedAt,$ledger.arrFailedAt,$ledger.arrIgnoredAt,$ledger.arrReconciledAt,$ledger.sabCompletedAt,$ledger.sabFailedAt,$ledger.manuallyDismissedAt,$ledger.historicalArchivedAt]|map(. // 0)|max)==0 then
          ([$ledger.arrGrabbedAt,$ledger.sabQueuedAt,$ledger.arrQueueLastSeen,$ledger.sabQueueLastSeen,$ledger.firstSeen]|map(. // 0)|max) as $last |
          if $last>0 then .nativeSeverity=.severity | .severity="INFO" | .stage="awaiting-archival" |
            .message="Historical outcome unknown; no import/cancellation proven. Earliest administrative archival: "+(($last+$state.monitor.reviewArchiveDays*86400)|strflocaltime("%Y-%m-%d %H:%M %Z"))+"; complete healthy absence checks remain required." else . end
        else . end]}' "$producer_dir/health" ||
       ! stack_report_read_producer "$MEDIA_INTEGRITY_RECEIPT_FILE" 'select(type=="object" and .schema==1 and .evidenceSchema==2) |
      {schema,evidenceSchema,epoch,status,mode,coverage,stats,progress,recoveryEnabled,actionableFindings,replacementCandidates,recoveries,recoveryAttention,lastRealScanAt,lastDecodeProgressAt,body}' "$producer_dir/integrity" ||
       ! stack_report_read_producer "$MEDIA_CLEANUP_RECEIPT_FILE" 'select(type=="object" and .schema==1)|{schema,epoch,status,mode,dryRun,runId,modules}' "$producer_dir/cleanup" ||
       ! jq --slurpfile health "$producer_dir/health" --slurpfile integrity "$producer_dir/integrity" --slurpfile cleanup "$producer_dir/cleanup" \
         '.mediaProducers={health:$health[0],integrity:$integrity[0],cleanup:$cleanup[0]}' "$input" >"$producer_dir/input";then
        rm -rf "$producer_dir";rm -f "$input" "$result" "$saved";return 1
    fi
    if [[ -f /boot/config/plugins/user.scripts/scripts/media_torrent_management/script ]];then
        if ! stack_report_read_producer "${TORRENT_MOVEMENT_FILE:-/mnt/vault/cloud/logs/script/user_scripts_status/media_torrent_management.json}" 'select(.schema==1 and .name=="media_torrent_management" and (.runs|type)=="array")|{schema,trackingSince,epoch,droppedBeforeEpoch,runs}' "$producer_dir/torrent" ||
           ! jq --slurpfile torrent "$producer_dir/torrent" '.torrentMovement=$torrent[0]' "$producer_dir/input" >"$producer_dir/torrent-input";then
            rm -rf "$producer_dir";rm -f "$input" "$result" "$saved";return 1
        fi
        mv "$producer_dir/torrent-input" "$producer_dir/input"
    fi
    local handoff_file="${MEDIA_HEALTH_STATE_FILE%/*}/policy-actions.json"
    if [[ -f "$handoff_file" && ! -L "$handoff_file" ]] && (( $(stat -c %s "$handoff_file")<=8388608 )) && jq -e '.version==1 and (.actions|type)=="object"' "$handoff_file" >/dev/null;then
      jq --slurpfile policy "$handoff_file" '.handoffSummary=[$policy[0].actions[]|select(.handoff.schema==1)|{app,downloadId,workflow,stage:.handoff.stage,verifiedAt:.handoff.verifiedAt,missedEligibleOpportunities:.handoff.missedEligibleOpportunities}]' "$producer_dir/input" >"$producer_dir/with-handoffs" && mv "$producer_dir/with-handoffs" "$producer_dir/input" || return 1
    fi
    # Existing audit view only; this does not run any producer or scheduler.
    local work_view="${OPERATIONAL_WORK_FILE:-/mnt/vault/cloud/logs/script/backup_health_audit/reports/overdue-work.json}"
    if [[ -f "$work_view" && ! -L "$work_view" ]] && (( $(stat -c %s "$work_view")<=2097152 )) && jq -e '.schema==1 and (.work|type)=="array"' "$work_view" >/dev/null;then
      jq --slurpfile work "$work_view" '.operationalWork=$work[0]' "$producer_dir/input" >"$producer_dir/work-input" && mv "$producer_dir/work-input" "$producer_dir/input" || return 1
    fi
    printf '[]' >"$producer_dir/space"
    local space_file
    for space_file in /mnt/vault/cloud/logs/script/{backup_cache_appdata,backup_boot_disk,system_update_coordinator}/receipts/space-headroom.json;do
      if [[ -f "$space_file" && ! -L "$space_file" ]] && (( $(stat -c %s "$space_file")<65536 )) && jq -e '.schema==1 and (.owner|type)=="string"' "$space_file" >/dev/null;then
        jq --slurpfile row "$space_file" '.+[$row[0]]' "$producer_dir/space" >"$producer_dir/space.next" && mv "$producer_dir/space.next" "$producer_dir/space" || return 1
      fi
    done
    jq --slurpfile space "$producer_dir/space" '.spaceHeadroom=$space[0]' "$producer_dir/input" >"$producer_dir/with-space" && mv "$producer_dir/with-space" "$producer_dir/input" || return 1
    local current_integrity="${MEDIA_INTEGRITY_RECEIPT_FILE%/*}/media_integrity_priority.json"
    if [[ -f "$current_integrity" && ! -L "$current_integrity" ]];then
      if stack_report_read_producer "$current_integrity" 'select(.schema==1 and .evidenceSchema==2 and .mode=="priority")' "$producer_dir/priority";then
        jq --slurpfile priority "$producer_dir/priority" '
          if ($priority[0].epoch // 0)>(.mediaProducers.integrity.epoch // 0) then
            .mediaProducers.integrity as $scan | .mediaProducers.integrity=($priority[0]+{lastRealScanAt:$scan.lastRealScanAt,lastDecodeProgressAt:$scan.lastDecodeProgressAt})
          else . end' "$producer_dir/input" >"$producer_dir/merged" && mv "$producer_dir/merged" "$producer_dir/input" || return 1
      fi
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
          restore) file="$RESTORE_DRILL_RECEIPT_FILE"; if [[ -e "$ISS_RESTORE_DRILL_RECEIPT_FILE" || -L "$ISS_RESTORE_DRILL_RECEIPT_FILE" ]];then file="$ISS_RESTORE_DRILL_RECEIPT_FILE";fi;;
          updates) file="$MEDIA_UPDATE_STATE_FILE";;
        esac
        if [[ "$key" == updates ]];then
            stack_report_read_producer "$file" 'select(type=="object" and .schema==1 and (.items|type)=="object" and (.jobs|type)=="object") |
              {schema,epoch:.lastCompletedAt,items:[.items[]|{kind,name,identity,available,missingScans,checkStatus,checkedAt,candidateSeenAt,holds,scheduling}],
               jobs:[.jobs|to_entries[]|.value+{id:.key}|{id,kind,name,identity,status,reason,dispatchedAt,verifiedAt,verificationDetail}]}' "$producer_dir/$key" || { rm -rf "$producer_dir";rm -f "$input" "$result" "$saved";return 1; }
        else
            stack_report_read_producer "$file" 'select(type=="object") | {schema,name,status,summary,details,epoch,duration_seconds,phase,copy,verification,shutdown,mediaRestore,restoreDrill,restoreDrillEpoch,runId,policySha256,jobs,verifiedAt,requestId,source,generation,manifestSha256,completedAt,sourceGeneration,verificationComplete,cadenceSatisfied,restoreCoverage,databases}' "$producer_dir/$key" || { rm -rf "$producer_dir";rm -f "$input" "$result" "$saved";return 1; }
        fi
    done
    local producer_name execution_file execution_pid execution_start execution_actual execution_boot
    execution_boot=$(cat /proc/sys/kernel/random/boot_id) || return 1
    for key in mediaBackup vaultBackup;do
        case "$key" in mediaBackup) producer_name=backup_media_remote;; vaultBackup) producer_name=backup_vault_remote;; esac
        execution_file="$STATUS_DIR/execution/$producer_name.json"
        stack_report_read_producer "$execution_file" 'select(type=="object") | {schema,name,boot,executionStatus,startedAt,finishedAt,pid,processStart}' "$producer_dir/$key-execution" || return 1
        if jq -e --arg name "$producer_name" --arg boot "$execution_boot" '.status=="available" and .snapshot.schema==1 and .snapshot.name==$name and .snapshot.boot==$boot and .snapshot.executionStatus=="RUNNING" and .snapshot.finishedAt==null and (.snapshot.pid|type=="number" and .>0 and .==floor) and (.snapshot.processStart|type=="string" and test("^[0-9]+$"))' "$producer_dir/$key-execution" >/dev/null;then
            read -r execution_pid execution_start < <(jq -r '.snapshot|[.pid,.processStart]|@tsv' "$producer_dir/$key-execution")
            execution_actual=$(sed 's/.*) //' "/proc/$execution_pid/stat" 2>/dev/null | awk '{print $20}')
            if [[ "$execution_actual" == "$execution_start" ]] && kill -0 "$execution_pid" 2>/dev/null;then
                jq '.snapshot+{liveProof:true}' "$producer_dir/$key-execution" >"$producer_dir/live-execution" || return 1
                jq --slurpfile execution "$producer_dir/live-execution" '.snapshot.currentExecution=$execution[0]' "$producer_dir/$key" >"$producer_dir/with-execution" || return 1
                mv "$producer_dir/with-execution" "$producer_dir/$key"
            fi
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
    if ! stack_pipeline_collect "$producer_dir/pipeline" "$report_state" ||
       ! jq --slurpfile pipeline "$producer_dir/pipeline" '.pipelineSnapshot=$pipeline[0]' "$input" >"$producer_dir/pipeline-input";then
        rm -rf "$producer_dir";rm -f "$input" "$result" "$saved";return 1
    fi
    mv "$producer_dir/pipeline-input" "$input"
    if ! jq --slurpfile blockers "$producer_dir/cleanup-blockers" '
      .mediaProducers.health.snapshot.issues|=map(. as $issue |
        if .active==true and (.classification|startswith("SAB_STRANDED")) then
          (.downloadId // "") as $id |
          if ($blockers[0].downloads[$id].observedAt // 0)>=now-172800 then .message+=" Cleanup preserved: "+$blockers[0].downloads[$id].reason else . end
        else . end)' "$input" >"$input.next";then return 1;fi
    mv "$input.next" "$input"
    rm -rf "$producer_dir"
    # Compact read-only retirement view; never modifies Arr/state or grants permission.
    local retirement_input="$STATE_DIR/.retirement-review.$$"
    printf '{"rows":[],"available":false}' >"$retirement_input"
    if [[ -f /mnt/vault/cloud/logs/script/media_cleanup/state/arr/sonarr-state.json && -f /mnt/vault/cloud/logs/script/media_cleanup/state/arr/radarr-state.json ]];then
        jq -n --slurpfile s /mnt/vault/cloud/logs/script/media_cleanup/state/arr/sonarr-state.json --slurpfile r /mnt/vault/cloud/logs/script/media_cleanup/state/arr/radarr-state.json '
          def rows($state;$app;$actions;$holds):
            (($state[$actions] // {}|keys)+($state[$holds] // {}|keys)|unique)[] as $id |
            ($state[$actions][$id] // {}) as $action | ($state[$holds][$id] // {}) as $hold |
            {app:$app,id:($id|tonumber),title:($hold.title // $state.movies[$id].title // ([$state.episodes[]?|select((.seriesId|tostring)==$id)|.seriesTitle]|first) // ("ID "+$id)),
             startedAt:$hold.startedAt,cancelledAt:$hold.cancelledAt,removedAt:$hold.removedFromArrAt,reason:($action.retirementWait.reason // $hold.cancellationReason // ""),
             stage:(if ($hold.removedFromArrAt // "")!="" then "removed" elif ($action.retirementWait.reason // ""|contains("permission absent")) then "approval" elif ($action.retirementWait.reason // $hold.cancellationReason // ""|contains("keep-in-arr")) then "protected" elif ($action.retirementWait.reason // "")!="" then "blocked" elif ($hold.startedAt // "")!="" then "holding" else "retained" end)};
          {available:true,rows:([rows($s[0];"Sonarr";"seriesActions";"seriesRetirements"),rows($r[0];"Radarr";"movies";"movieRetirements")]|.[0:2000])}' >"$retirement_input" || return 1
    fi
    jq --slurpfile retirement "$retirement_input" '.retirementReview=$retirement[0]' "$input" >"$input.next" && mv "$input.next" "$input" || return 1
    rm -f "$retirement_input"
    local conflict_input="$STATE_DIR/.native-conflict-snapshot.$$"
    stack_schedule_collect "$conflict_input" "$epoch" || return 1
    jq --slurpfile schedules "$conflict_input" '.nativeSchedules=$schedules[0]' "$input" >"$input.next" && mv "$input.next" "$input" || return 1
    rm -f "$conflict_input"
    local native_schedule="$STATE_DIR/.native-weekly-schedule.$$"
    media_schedule_policy native "${USER_SCRIPTS_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}" "$epoch" media_stack_report "$WEEKLY_REPORT_TIMEZONE" "$WEEKLY_REPORT_WEEKDAY" "$WEEKLY_REPORT_HOUR" "$WEEKLY_REPORT_MINUTE" >"$native_schedule" || true
    jq --slurpfile schedule "$native_schedule" '.schedulePolicy=$schedule[0]' "$input" >"$input.next" && mv "$input.next" "$input" || return 1
    rm -f "$native_schedule"
    local program
    program="$(cat <<'PYWEEKLY'
import datetime, json, re, sys
from collections import defaultdict, Counter
from zoneinfo import ZoneInfo
now, zone, weekday, hour, minute, maximum, preview = sys.argv[1:8]
# BEGIN MEDIA SCHEDULE CONFLICT PROJECTION
"""Bounded read-only seven-day projection using native schedules and completed run times."""
def media_schedule_conflicts(snapshot, saved, now):
    import datetime, re
    from zoneinfo import ZoneInfo
    coverage=list(snapshot.get('coverage',[]))[:32];history={};jobs={};risks={}
    def field(text,lo,hi,value,dow=False):
        if not re.fullmatch(r'[0-9*,/\-]+',text):raise ValueError('Unsupported cron')
        matched=False
        for part in text.split(','):
            pieces=part.split('/')
            if len(pieces)>2:raise ValueError('Cron step')
            step=int(pieces[1]) if len(pieces)==2 else 1
            base=pieces[0]
            if base=='*':a,b=lo,hi
            elif re.fullmatch(r'\d+-\d+',base):a,b=map(int,base.split('-'))
            elif base.isdigit():a=int(base);b=hi if len(pieces)==2 else a
            else:raise ValueError('Cron range')
            if step<1 or not lo<=a<=b<=hi:raise ValueError('Cron bounds')
            matched=matched or any(a<=v<=b and (v-a)%step==0 for v in ([0,7] if dow and value==0 else [value]))
        return matched
    def slots(events,anchor=now):
        result=set()
        if not isinstance(events,list) or len(events)>128:raise ValueError('Event limit')
        for event in events:
            parts=event['cron'].split();zone=ZoneInfo(event['timezone'])
            if len(parts)!=5:raise ValueError('Cron count')
            for i,lo,hi in [(0,0,59),(1,0,23),(2,1,31),(3,1,12),(4,0,7)]:field(parts[i],lo,hi,lo,i==4)
            # A day/time lookup avoids scanning every minute for every event.
            start=anchor//60*60
            for day in range(9):
                date=datetime.datetime.fromtimestamp(start,zone).date()+datetime.timedelta(days=day)
                dom=field(parts[2],1,31,date.day);dow=field(parts[4],0,7,(date.weekday()+1)%7,True)
                valid=(dom or dow) if parts[2]!='*' and parts[4]!='*' else dom and dow
                if not valid or not field(parts[3],1,12,date.month):continue
                for hour in range(24):
                    if not field(parts[1],0,23,hour):continue
                    for minute in range(60):
                        if not field(parts[0],0,59,minute):continue
                        dt=datetime.datetime.combine(date,datetime.time(hour,minute),zone)
                        for fold in (0,1):
                            t=int(dt.replace(fold=fold).timestamp())
                            back=datetime.datetime.fromtimestamp(t,zone)
                            if (back.hour,back.minute)==(hour,minute) and anchor<=t<anchor+604800:result.add(t)
        return sorted(result)
    def integer(v):return isinstance(v,int) and not isinstance(v,bool)
    raw=snapshot.get('jobs',{})
    if not isinstance(raw,dict) or len(raw)>48:return {'risks':[],'coverage':['Schedule inventory invalid/oversized'],'history':{},'checked':0}
    for key,row in raw.items():
        if not isinstance(row,dict):continue
        try:
            identity=row['identity'];profile=row['profile'];events=slots(row['events'])
            if not events:raise ValueError('No slot within seven days')
            prior=saved.get(key,{}) if isinstance(saved,dict) else {}
            old=prior.get('samples',[]) if prior.get('identity')==identity else []
            samples={}
            for r in (old+row.get('samples',[]))[-384:]:
                a,b=r.get('started'),r.get('finished')
                if r.get('complete') is True and integer(a) and integer(b) and now-1209600<=b<=now and 0<b-a<=172800:samples[(a,b)]={'started':a,'finished':b,'complete':True}
            samples=sorted(samples.values(),key=lambda r:r['finished'])[-64:]
            history[key]={'identity':identity,'samples':samples}
            # A lone result is retained for enrollment, never treated as a reliable maximum.
            measured=max((r['finished']-r['started'] for r in samples),default=0)
            if len(samples)<3:coverage.append(row['name']+': '+str(len(samples))+'/3 recent completed runtimes');
            past=slots(row['events'],now-604800)
            cadence=sorted(set(past+events));gaps=[b-a for a,b in zip(cadence,cadence[1:])]
            jobs[key]=dict(row,slots=events,seconds=measured,sampleCount=len(samples),gapSeconds=max(gaps,default=0),lastDue=max(past,default=0),pastSlots=past)
        except (ValueError,KeyError,TypeError,AttributeError):coverage.append(str(row.get('name',key))+': timing evidence unverified')
    def risk(a,b,at,end,slot,protected,rule):
        if a['sampleCount']<3:return
        key=(a['id'],b['id'],rule)
        item=risks.setdefault(key,{'source':a['name'],'target':b['name'],'rule':rule,'protected':protected,'occurrences':0,'nextAt':slot,'sourceAt':at,'overlapSeconds':0,'runtimeSeconds':a['seconds'],'samples':a['sampleCount']})
        item['occurrences']+=1;item['overlapSeconds']=max(item['overlapSeconds'],end-slot)
    for key,a in jobs.items():
        if not a['seconds']:continue
        # Native slots are projections, not proof that guarded work actually ran.
        for at,next_at in zip(a['slots'],a['slots'][1:]):
            if at+a['seconds']>next_at:risk(a,a,at,at+a['seconds'],next_at,False,'runtime exceeds next invocation gap')
        for other,b in jobs.items():
            if key==other:continue
            protected=a['profile'] in ('backup_cache_appdata','media_plex_dbrepair') and b['profile'] in ('kometa','metafusion','imagemaid')
            sequence=a['profile']=='metafusion' and b['profile']=='kometa'
            if not (protected or sequence):continue
            for at in a['slots']:
                # Check only downstream starts during this measured duration.
                for slot in b['slots']:
                    if slot<at:continue
                    if slot>=at+a['seconds']:break
                    risk(a,b,at,at+a['seconds'],slot,protected,'maintenance may defer application run' if protected else 'MetaFusion may still be running when Kometa starts')
    limits={}
    for key,row in jobs.items():
        if row['sampleCount']>=3 and row['gapSeconds']>0:
            limits[row['name']]={'maxAgeSeconds':row['gapSeconds']+row['seconds']+max(900,min(7200,row['seconds']//4)),
                                'cadenceSeconds':row['gapSeconds'],'runtimeSeconds':row['seconds'],'samples':row['sampleCount']}
    report=jobs.get('script/media_stack_report',{})
    validity=min(86400,max(900,report.get('gapSeconds',14400)+1800))
    policy={'schema':1,'valid':bool(snapshot.get('jobs')) and not any(any(term in str(v).lower() for term in ('unverified','unavailable','unsupported')) for v in snapshot.get('coverage',[])),'observedAt':now,'validUntil':now+validity,'freshness':limits,
            'protectedSlots':[{'name':row['name'],'at':at} for row in jobs.values() if row['profile'] in ('backup_cache_appdata','media_plex_dbrepair') for at in row['slots']]}
    next_runs={}
    for row in jobs.values():
        if row.get('kind')!='script':continue
        grace=max(900,min(43200,int(row['seconds']*1.3)+30))
        next_runs[row['name']]={'nextAt':min(row['slots']),'previousAt':row['lastDue'],
            'lastEligibleAt':max((at for at in row['pastSlots'] if at<=now-grace),default=0),
            'cadenceSeconds':row['gapSeconds'],'finishGrace':grace}
    return {'nextRuns':next_runs,'dynamicPolicy':policy,'risks':sorted(risks.values(),key=lambda r:r['nextAt'])[:16], 'coverage':list(dict.fromkeys(coverage))[:32], 'history':history,'checked':len(jobs),'observedAt':snapshot.get('observedAt',0)}
# END MEDIA SCHEDULE CONFLICT PROJECTION

now, weekday, hour, minute, maximum = map(int, (now, weekday, hour, minute, maximum))
if not 1 <= weekday <= 7 or not 0 <= hour <= 23 or not 0 <= minute <= 59 or not 1 <= maximum <= 50:
    raise ValueError("Invalid weekly report schedule/size")
zone = ZoneInfo(zone)
data = json.load(sys.stdin)
saved, catalogue = data["saved"], data["catalogue"]
schedule_conflicts=media_schedule_conflicts(data.get('nativeSchedules',{}),saved.get('scheduleRuntimeSamples',{}),now)
data['scheduleConflicts']=schedule_conflicts
for key,name in [('plex','media_plex_dbrepair'),('mediaBackup','backup_media_remote')]:
    derived=schedule_conflicts.get('dynamicPolicy',{}).get('freshness',{}).get(name)
    if derived:data.setdefault('protectionLimits',{})[key]=derived['maxAgeSeconds']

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
    if data.get("schedulePolicy",{}).get("valid") is True:
        return int(data["schedulePolicy"]["nextDue"])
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

# BEGIN METAFUSION SUMMARY REVIEW
"""Weekly reporting from MetaFusion's compact schema-2 summary only."""


def metafusion_review():
    wrapper = data.get("metafusion") or {"status": "missing"}
    blocks, summaries, coverage, changes = [], [], {}, {}
    total = actionable = new_actionable = 0
    problems = []
    try:
        snapshot = wrapper.get("snapshot")
        if wrapper.get("status") != "available":
            raise ValueError(str(wrapper.get("status", "missing")))
        if (not isinstance(snapshot, dict) or type(snapshot.get("schema_version")) is not int
                or snapshot["schema_version"] != 2 or snapshot.get("kind") != "summary"):
            raise ValueError("expected compact schema-2 summary")
        total = snapshot.get("open_count")
        reasons = snapshot.get("open_by_reason")
        groups = snapshot.get("issue_groups")
        gaps = snapshot.get("provider_field_gaps")
        if (type(total) is not int or total < 0 or not isinstance(reasons, dict)
                or any(not isinstance(k, str) or not k or type(v) is not int or v < 0 for k, v in reasons.items())
                or sum(reasons.values()) != total or not isinstance(groups, dict)
                or type(gaps) is not int or not 0 <= gaps <= total):
            raise ValueError("invalid compact findings counts")
        for key, value in groups.items():
            if (not isinstance(key, str) or not isinstance(value, dict)
                    or type(value.get("count")) is not int or value["count"] < 0
                    or not isinstance(value.get("examples"), list)
                    or any(not isinstance(v, str) for v in value["examples"])):
                raise ValueError("invalid compact issue group")
        actionable = snapshot.get("actionable_count")
        new_actionable = snapshot.get("new_actionable_count")
        examples = snapshot.get("actionable_examples")
        if (type(actionable) is not int or not 0 <= actionable <= total
                or type(new_actionable) is not int or not 0 <= new_actionable <= actionable
                or not isinstance(examples, list) or len(examples) > 12 or len(examples) > actionable):
            raise ValueError("current compact actionability contract missing or invalid")
        seen = set()
        for item in examples:
            if (not isinstance(item,dict) or not isinstance(item.get("finding_id"),str) or not item["finding_id"]
                    or item["finding_id"] in seen or not isinstance(item.get("title"),str) or not item["title"]
                    or not isinstance(item.get("reason_code"),str) or not item["reason_code"]
                    or item.get("library") is not None and not isinstance(item["library"],str)):
                raise ValueError("invalid actionable title example")
            iso_epoch(item.get("last_checked_at"))
            seen.add(item["finding_id"])
        generated = iso_epoch(snapshot.get("generated_at"))
        run = snapshot.get("run")
        if (not isinstance(run, dict) or run.get("status") not in ("completed", "incomplete")
                or not isinstance(run.get("run_id"), str) or not run["run_id"]):
            raise ValueError("invalid run envelope")
        finished = iso_epoch(run.get("finished_at"))
        if abs(generated - finished) > 300:
            raise ValueError("export and run timestamps disagree")
        changes = run.get("changes", {})
        if (not isinstance(changes, dict)
                or any(not isinstance(k, str) or type(v) is not int or v < 0 for k, v in changes.items())):
            raise ValueError("invalid latest-run change counts")
        if now - min(generated, finished) > data.get('scheduleConflicts',{}).get('dynamicPolicy',{}).get('freshness',{}).get('metafusion',{}).get('maxAgeSeconds',8*3600):
            problems.append("Latest findings export is older than eight hours; these counts are historical, not current verification.")
        if run["status"] != "completed":
            problems.append("Latest MetaFusion run is incomplete; these counts do not establish complete coverage.")
        if run.get("unreadable_audits"):
            problems.append("MetaFusion reported unreadable application audits; inspect native reports.")
        def readable_counts(value):
            if not isinstance(value, dict):
                return "not supplied"
            entries=[]
            for key, val in sorted(value.items()):
                label=safe(key.replace("_", " "),100)
                if isinstance(val, dict):
                    entries.append(label+" ["+readable_counts(val)+"]")
                elif isinstance(val, (str, int, float, bool)):
                    entries.append(label+"="+safe(str(val).lower() if isinstance(val,bool) else val,180))
            return "; ".join(entries) or "no counts supplied"
        summaries = [
            "MetaFusion native findings: " + str(total) + " open; provider field gaps=" + str(gaps) + ".",
            "MetaFusion open reasons: " + safe("; ".join(k+"="+str(v) for k,v in sorted(reasons.items())), 1800),
            "MetaFusion export: " + stamp(generated) + "; latest run: " + run["status"] + "; mode: " + safe(run.get("mode", "unknown"), 30) + ".",
            "Latest native run changes: " + safe(readable_counts(changes), 1500) + ". These are this run's counts, not weekly totals or independently verified recoveries.",
            "Latest run libraries: " + safe(readable_counts(run.get("libraries", {})), 1500),
            "Latest run field actions: " + safe(readable_counts(run.get("fields_by_action", {})), 800),
            "Latest artwork-present actions: " + safe(readable_counts(run.get("artwork_present_by_action", {})), 800),
            "Latest cleanup counts: " + safe(readable_counts(run.get("cleanup", {})), 800),
            "Summary counts do not identify every affected item, prove Plex applied an output, or establish a weekly recovery total. MetaFusion owns corrective actions.",
        ]
        extraction_summary, extraction_problem, coverage = metafusion_extraction_review(run)
        summaries.extend(extraction_summary)
        if extraction_problem:
            problems.append(extraction_problem)
        summaries.insert(0, "MetaFusion actionable findings: "+str(actionable)+"; new in latest native run="+str(new_actionable)+". Passive provider waits are excluded from attention.")
        grouped = defaultdict(list)
        for item in examples:
            grouped[(item.get("library") or "Library not recorded", item["title"])].append(item)
        for (library,title),items in sorted(grouped.items()):
            counts = Counter(item["reason_code"] for item in items)
            blocks.append(["", "[MetaFusion] "+safe(title,180)+" | "+safe(library,80),
                "Related native findings: "+str(len(items))+"; "+"; ".join(safe(k,100)+"="+str(v) for k,v in sorted(counts.items())),
                "Finding: "+("Episode ordering cannot be resolved safely." if "episode_order_unresolved" in counts else "Plex output differs from the intended result." if "different" in counts else "Native processing requires review."),
                "Action taken: MetaFusion retained these findings; this report performed no corrective action.",
                "Recommended next step: "+("Review the affected series episode ordering in MetaFusion; do not force a mapping." if "episode_order_unresolved" in counts else "Check MetaFusion's native finding and automatic retry result; intervene only if the mismatch or processing failure persists."),
                "Last native check: "+stamp(max(iso_epoch(item["last_checked_at"]) for item in items)),
                "Reference: MetaFusion findings; "+", ".join(safe(item["finding_id"],12) for item in items)])
        if actionable > len(examples):
            blocks.append(["", "[MetaFusion] Additional actionable findings", "Finding: "+str(actionable-len(examples))+" findings exceed the producer example limit.",
                "Recommended next step: Review the remaining actionable queue in MetaFusion; no titles or resolutions were inferred."])
    except (ValueError, TypeError, KeyError, OverflowError) as error:
        problems = ["Native findings unavailable/unverified: " + safe(error, 200) + ". Await a current compact summary from MetaFusion; no missing or unsupported export is interpreted as a clean result."]
        blocks, coverage, changes, total, actionable, new_actionable = [], {}, {}, 0, 0, 0
        summaries = ["MetaFusion findings coverage: UNVERIFIED."]
    if problems:
        blocks.insert(0, ["", "[MetaFusion] COVERAGE UNVERIFIED", " ".join(problems),
            "Recommended next step: Check the producer run and compact findings export; no automatic fix was inferred."])
    return blocks, summaries, actionable, bool(problems), coverage, changes, total, new_actionable

# END METAFUSION SUMMARY REVIEW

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
            if app in ('Sonarr','Radarr') and str(identity[1]).isdigit():
                block.append('Entity key: '+('sonarr:series:' if app=='Sonarr' else 'radarr:movie:')+str(identity[1]))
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
                archived=[r for r in obj.get('archivedThisWeek',[]) if isinstance(r,dict) and number(r.get('archivedAt')) and max(cutoff,saved.get('lastReportAt',0)+1)<=r['archivedAt']<=now and not r.get('reopenedAt')]
                reconciled=[r for r in obj.get('reconciledThisWeek',[]) if isinstance(r,dict) and number(r.get('arrReconciledAt')) and max(cutoff,saved.get('lastReportAt',0)+1)<=r['arrReconciledAt']<=now]
                summary.append(f'Media health actions this period: exact-target reconciliations={len(reconciled)}; archived unknown attempts={len(archived)}. Archival does not prove import or cancellation.')
                group_rows(label,attention+recovered,'Current and recent media outcomes')
            elif key=='integrity':
                if obj.get('schema')!=1 or obj.get('evidenceSchema')!=2 or not isinstance(obj.get('coverage'),dict):
                    coverage(label,'Unsupported integrity receipt/coverage schema.');continue
                cov=obj['coverage'];stats=obj.get('stats',{});progress=obj.get('progress',{})
                attention=obj.get('actionableFindings');candidate=obj.get('replacementCandidates');recoveries=obj.get('recoveries')
                if 'sampledCurrent' in cov:
                    summary.append('Integrity sampling: current='+count(cov,'sampledCurrent')+'; awaiting samples='+count(cov,'sampleRemaining')+'; fully decoded='+count(cov,'fullyVerified')+'. Sample checks do not certify unchecked positions.')
                else:
                    summary.append('Integrity coverage: known='+count(cov,'knownFiles')+'; fully verified='+count(cov,'fullyVerified')+'; pending verification='+count(cov,'pendingVerification')+'. Incomplete coverage is not proof of corruption.')
                active+=int(attention) if number(attention) else 0
                summary.append('Integrity current findings='+integer(attention)+'; eligible replacement candidates='+integer(candidate)+'; producer-retained recovered actions='+integer(recoveries)+' (not weekly totals).')
                lines=['',f'[{label}] VERIFICATION AND REPLACEMENT',
                    'Finding: '+integer(attention)+' actionable check(s); '+integer(candidate)+' eligible replacement candidate(s); '+count(obj,'recoveryAttention')+' recovery blocker(s).',
                    'Recorded replacement policy at '+stamp(at)+': '+('ENABLED' if obj.get('recoveryEnabled') is True else 'DISABLED; original files retained')+'.',
                    'Latest observation: '+stamp(at)+'; last real scan: '+stamp(obj.get('lastRealScanAt',0))+'; last decode progress: '+stamp(obj.get('lastDecodeProgressAt',0))+'.',
                    'Latest run checks: files passing samples='+count(stats,'sampleFilesPassed')+'; sample ranges='+count(stats,'sampleRangesPassed')+'; deep ranges='+count(stats,'segmentsPassed')+'; full cycles='+count(stats,'cyclesCompleted')+'.',
                    'Decoder: GPU='+safe(stats.get('gpuStatus','not recorded'))+'; GPU sample ranges='+count(stats,'gpuSamplesPassed')+'; CPU sample ranges='+count(stats,'cpuSamplesPassed')+'; GPU-to-CPU retries='+count(stats,'gpuFallbacks')+'.',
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
                    if module.get('module')=='quarantine': continue
                    metrics=module.get('metrics',{})
                    if not isinstance(metrics,dict):continue
                    counts=('retired','sidecarsQuarantined','foldersRemoved','quarantined','purgedBytes','routineBackupsExpired')
                    compact={k:metrics[k] for k in counts if number(metrics.get(k))}
                    if isinstance(metrics.get('applications'),list):
                        compact['applications']=[{k:app[k] for k in counts if number(app.get(k))} for app in metrics['applications'][:8] if isinstance(app,dict)]
                    retained.append({'module':str(module.get('module','unknown'))[:40],'metrics':compact})
                history[run_id]={'epoch':at,'modules':retained}
                for module in obj['modules']:
                    if not isinstance(module,dict): coverage(label,'Invalid module result');continue
                    name=module.get('module','unknown');status=module.get('status','unknown');m=module.get('metrics',{})
                    if name=='quarantine': continue  # Native Arr now owns sidecar expiry.
                    lines=['',f'[{label}] {safe(name,40).upper()} | {safe(status,30)}',
                        'Latest production run: '+safe(run_id,100)+'; observed '+stamp(at)+'.',
                        'Reason: '+safe(module.get('reason','No reason published'),500)]
                    if status in ('FAILED','WARNING'):active+=1
                    if name=='arr':
                        for app in m.get('applications',[]):
                            lines.append('- '+safe(app.get('application','unknown'),30)+': episodes unmonitored='+count(app,'episodeActions')+'; seasons='+count(app,'seasonActions')+'; series='+count(app,'seriesActions')+'; entries retired='+count(app,'retired')+'; sidecars moved='+count(app,'sidecarsQuarantined')+'; empty folders removed='+count(app,'foldersRemoved')+'; pending folders='+count(app,'pendingFolderCleanup')+'; recorded errors='+count(app,'errors')+'.')
                    elif name=='sab':
                        lines.append('Payloads quarantined='+count(m,'quarantined')+'; expired application/NZB backups removed='+count(m,'routineBackupsExpired')+'; destination unverified/preserved='+count(m,'destinationUnverified')+'; active queue protected='+count(m,'protectedByQueue')+'; recorded errors='+count(m,'errors')+'.')
                    lines.append('Next action: '+('No intervention indicated by this module receipt.' if status=='COMPLETED' else 'The owning cleanup workflow retains pending checkpoints and rechecks next run; review the recorded reason for failed/manual cases. Budget or maintenance deferral is not a failed deletion.'))
                    blocks.append(lines)
        except (TypeError,ValueError,KeyError,AttributeError,OverflowError):
            coverage(label,"Malformed producer fields; remaining producers continue independently; no clean result inferred.")
    history=dict(sorted(history.items(),key=lambda item:item[1]['epoch'])[-64:])
    observed=[r for r in history.values() if cutoff<=r['epoch']<=now]
    totals={'retired':0,'sidecarsQuarantined':0,'foldersRemoved':0,'quarantined':0,'purgedBytes':0,'routineBackupsExpired':0}
    for run in observed:
        for module in run.get('modules',[]):
            if module.get('module')=='quarantine': continue
            metrics=module.get('metrics',{})
            for m in (metrics.get('applications',[]) if module.get('module')=='arr' else [metrics]):
                for key in totals:
                    if number(m.get(key)):totals[key]+=m[key]
    if 'cleanup' in producers:
        summary.append('Cleanup sampled seven-day known-counter totals ('+str(len(observed))+' distinct observed production run(s); missed runs are not reconstructed): retired='+integer(totals['retired'])+'; sidecars moved='+integer(totals['sidecarsQuarantined'])+'; empty folders removed='+integer(totals['foldersRemoved'])+'; SAB payloads quarantined='+integer(totals['quarantined'])+'; SAB quarantine bytes purged='+integer(totals['purgedBytes'])+'.')
    notify=bool(active or resolved or warnings or any(totals.values()))
    return blocks,summary,active,resolved,warnings,states,history,notify
# END MEDIA OPERATIONAL WEEKLY REPORT

# BEGIN COMPACT MEDIA PIPELINE
# Native IDs join request, Arr, subtitles and primary Plex evidence. No API writes.
# Event counts are observed native records, never reconstructed from queue totals.
def media_pipeline_review(data, now, cutoff, saved, safe, stamp):
    try:
        return media_pipeline_reduce(data,now,cutoff,saved,safe,stamp)
    except (TypeError,ValueError,KeyError,AttributeError,OverflowError):
        return [['','[Media pipeline] COVERAGE UNVERIFIED','Finding: Native pipeline fields are malformed; other producer reports remain independent.','Recommended next step: Review the affected collector/API contract; no import, request completion or subtitle recovery was inferred.']],[],0,1,(saved.get('pipeline',{}) if isinstance(saved.get('pipeline'),dict) else {}),True

def media_pipeline_reduce(data, now, cutoff, saved, safe, stamp):
    from collections import defaultdict
    native=data.get('pipelineSnapshot')
    if native is None:
        return [],[],0,0,{},False
    old=saved.get('pipeline',{}) if isinstance(saved.get('pipeline'),dict) else {}
    if old and old.get('schema')!=1:raise ValueError('Unsupported pipeline state; previous evidence retained')
    observations=old.get('observations',{}) if isinstance(old.get('observations'),dict) else {}
    events={k:v for k,v in (old.get('events',{}) if isinstance(old.get('events'),dict) else {}).items() if isinstance(v,dict) and isinstance(v.get('at'),(int,float)) and cutoff<=v['at']<=now}
    groups={};warnings=[];history_notes=[];attention=0;activity=False
    request_state=old.get('requests',{}) if isinstance(old.get('requests'),dict) else {}
    def number(v):return type(v) is int and v>0
    def epoch(v):
        try:
            if isinstance(v,(int,float)) and not isinstance(v,bool):return int(v)
            return int(datetime.datetime.fromisoformat(str(v).replace('Z','+00:00')).timestamp())
        except (ValueError,TypeError,OverflowError):return 0
    def observe(key,identity=None):
        row=observations.get(key,{})
        if identity is not None and row.get('identity')!=identity:row={}
        first=row.get('first',now);last=row.get('last',0);scans=row.get('scans',0)
        row={'first':first if isinstance(first,int) and 0<first<=now else now,'last':now,'scans':min(1000,scans+int(now>last))}
        if identity is not None:row['identity']=identity
        observations[key]=row;return row
    def add(key,title,status,line,step,entity=None):
        nonlocal attention
        row=groups.setdefault(key,{'title':safe(title,180),'status':status,'lines':[],'steps':[],'entity':entity})
        if status=='review':row['status']='review';attention+=1
        if line not in row['lines']:row['lines'].append(line)
        if step not in row['steps']:row['steps'].append(step)
    if (not isinstance(native,dict) or native.get('schema')!=1 or not isinstance(native.get('coverage'),dict)
            or not isinstance(native.get('apps'),dict) or not isinstance(native.get('observedAt'),int)
            or not now-8*3600<=native['observedAt']<=now+300):
        return [['','[Media pipeline] COVERAGE UNVERIFIED','Finding: Native pipeline evidence is missing, invalid or stale.','Recommended next step: Check the reporting collector; no missing media, successful request or subtitle recovery was inferred.']],[],0,1,old,True
    if any(key in native and not isinstance(native[key],list) for key in ('movies','series','requests','events','subtitleWanted','subtitleHealth')) or not isinstance(native.get('episodes',{}),dict) or not isinstance(native.get('plex',{}),dict):
        raise ValueError('Invalid native pipeline collections')
    apps=native['apps'];coverage=native['coverage']
    for owner,value in coverage.items():
        if not isinstance(value,dict) or value.get('complete') is not True:
            # Playback statistics are optional; their absence is not pipeline failure.
            if owner=='tautulli':continue
            if owner in ('sonarrHistory','radarrHistory') and isinstance(value,dict) and value.get('limited') is True:
                history_notes.append(owner.removesuffix('History').capitalize());continue
            warnings.append(safe(owner,60)+': '+safe(value.get('detail','Evidence unavailable') if isinstance(value,dict) else 'Invalid evidence',220))
    movies={r['id']:r for r in native.get('movies',[]) if isinstance(r,dict) and number(r.get('id'))}
    shows={r['id']:r for r in native.get('series',[]) if isinstance(r,dict) and number(r.get('id'))}
    by_tmdb=defaultdict(list);by_tvdb=defaultdict(list)
    for row in movies.values():
        if number(row.get('tmdbId')):by_tmdb[row['tmdbId']].append(row)
    for row in shows.values():
        if number(row.get('tvdbId')):by_tvdb[row['tvdbId']].append(row)
    plex=native.get('plex',{});plex_ids=defaultdict(list)
    for row in plex.get('items',[]):
        if isinstance(row,dict):
            for guid in row.get('guids',[]):
                if isinstance(guid,str):plex_ids[(row.get('type'),guid)].append(row)
    # Retain only small native event identities/timestamps; repeated scans deduplicate.
    for event in native.get('events',[]):
        if not isinstance(event,dict) or not isinstance(event.get('id'),str) or len(event['id'])>180:continue
        at=event.get('at')
        if type(at) is int and cutoff<=at<=now+300:
            events[event['id']]={k:event.get(k) for k in ('at','event','action','parentId','targetId','reason','downloadId')}
            events[event['id']]['source']=event['id'].split(':',1)[0]
    if len(events)>10000:
        events=dict(sorted(events.items(),key=lambda item:item[1]['at'],reverse=True)[:10000]);warnings.append('Event history limit reached; weekly counts are observed lower bounds')
    health=data.get('mediaProducers',{}).get('health',{}).get('snapshot',{})
    for job in health.get('sabCompletions',[]):
        if isinstance(job,dict) and isinstance(job.get('id'),str) and type(job.get('at')) is int and cutoff<=job['at']<=now:
            events['sab:'+job['id']]={'at':job['at'],'event':'sab-completed'}
    imports=[v for k,v in events.items() if k.startswith(('sonarr:','radarr:')) and v.get('event')=='downloadFolderImported']
    upgrades=defaultdict(list)
    for event in events.values():
        if event.get('event') in ('movieFileDeleted','episodeFileDeleted') and event.get('reason')=='Upgrade':
            upgrades[(event.get('source'),event.get('parentId'),event.get('targetId'))].append(event['at'])
    replacements=sum(number(imp.get('targetId')) and any(0<=imp['at']-at<=3600 for at in upgrades.get((imp.get('source'),imp.get('parentId'),imp.get('targetId')),[])) for imp in imports)
    subtitle_downloads=sum(v.get('event')=='subtitle-action' and v.get('action') in (1,2) for v in events.values())
    for req in native.get('requests',[]):
        if not isinstance(req,dict) or not number(req.get('id')):continue
        media=req.get('media',{});kind=req.get('type') or media.get('mediaType');status=req.get('status')
        if kind not in ('movie','tv') or status not in (2,4,5):continue
        matches=(by_tmdb if kind=='movie' else by_tvdb).get(media.get('tmdbId' if kind=='movie' else 'tvdbId'),[])
        if len(matches)!=1:
            if status==4 and media.get('status4k' if req.get('is4k') else 'status')!=5:add('request:'+str(req['id']),'Seerr request '+str(req['id']),'review','Request: native Seerr request failed; exact Arr title identity unavailable.','Review this failed request in Seerr; no title-based match or retry was attempted.')
            continue
        target=matches[0]
        if target.get('monitored') is not True or any(tag in ('retirement-pending','plex-deleted-series','automation-hold','automation-protected') or (kind=='movie' and tag=='plex-deleted') for tag in target.get('tagLabels',[])):continue
        key=('radarr:movie:' if kind=='movie' else 'sonarr:series:')+str(target['id']);title=target.get('title') or 'Native ID '+str(target['id'])
        created=epoch(req.get('createdAt'));request_at=epoch(req.get('updatedAt'))
        available=media.get('status4k' if req.get('is4k') else 'status')==5
        request_key=str(req['id']);identity=str(kind)+':'+str(media.get('tmdbId'))+':'+str(media.get('tvdbId'))+':'+str(bool(req.get('is4k')))
        previous=request_state.get(request_key,{})
        if available and previous.get('available') is False and previous.get('identity')==identity:
            events['request:'+request_key]={'at':now,'event':'request-available'}
        request_state[request_key]={'available':available,'identity':identity,'seen':now}
        expected_guid=('tmdb://' if kind=='movie' else 'tvdb://')+str(target.get('tmdbId' if kind=='movie' else 'tvdbId'))
        positive_plex=bool(plex_ids.get(('movie' if kind=='movie' else 'show',expected_guid)))
        stats=target.get('statistics') or {}
        has_current=(target.get('hasFile') is True and number(target.get('movieFileId') or target.get('fileId'))) if kind=='movie' else (type(stats.get('episodeCount')) is int and stats.get('episodeCount',0)>0 and stats.get('episodeFileCount',0)>=stats['episodeCount'])
        if status==4 and not (available and positive_plex and has_current):add(key,title,'review','Request: Seerr recorded a failed request.','Review the native Seerr failure and matching Arr connection/request outcome.',key)
        if kind=='movie':
            if target.get('isAvailable') is not True:continue
            # A future disc date does not veto a legitimately available digital release.
            released=[epoch(target.get(k)) for k in ('digitalRelease','physicalRelease') if 0<epoch(target.get(k))<=now]
            eligible=max(created,min(released)) if released and target.get('status')=='released' else 0
            has_file=target.get('hasFile') is True and number(target.get('movieFileId') or target.get('fileId'))
            if not has_file and eligible>0 and now-eligible>=7*86400:
                add(key,title,'waiting','Arr: native Radarr release evidence is past its grace period, but the monitored movie has no recorded media file.','Automatic acquisition remains owned by Radarr; review only a persistent download/profile blocker.',key)
        else:
            seasons={s['seasonNumber'] for s in req.get('seasons',[]) if isinstance(s,dict) and type(s.get('seasonNumber')) is int}
            monitored={s['seasonNumber'] for s in target.get('seasons',[]) if isinstance(s,dict) and s.get('monitored') is True}
            eps=native.get('episodes',{}).get(str(target['id']))
            if isinstance(eps,list):
                missing=[e for e in eps if isinstance(e,dict) and e.get('monitored') is True and (not seasons or e.get('seasonNumber') in seasons) and e.get('seasonNumber') in monitored and 0<epoch(e.get('airDateUtc'))<=now-7*86400 and (e.get('hasFile') is not True or not number(e.get('episodeFileId')))]
                if missing:add(key,title,'waiting','Arr: '+str(len(missing))+' released, monitored requested episode(s) remain missing.','Sonarr retains acquisition ownership; future episodes and unmonitored seasons are excluded.',key)
        # Check primary Plex visibility without asserting episode completeness or disk readability.
        guid=('tmdb://' if kind=='movie' else 'tvdb://')+str(target.get('tmdbId' if kind=='movie' else 'tvdbId'))
        visible=bool(plex_ids.get(('movie' if kind=='movie' else 'show',guid)))
        absent_key='plex-absent:'+key
        if visible or not has_current or not available:observations.pop(absent_key,None)
        elif available and has_current and native.get('seerrServerId') and native.get('seerrServerId')==plex.get('machineId') and plex.get('complete') is True and ('movie' if kind=='movie' else 'show') not in plex.get('unknownGuidTypes',[]) and coverage.get('plex',{}).get('complete') is True:
            obs=observe(absent_key,str(target.get('movieFileId') or target.get('fileId')) if kind=='movie' else 'complete-series:'+str(stats.get('episodeFileCount')))
            if now-obs['first']>=24*3600 and obs['scans']>=2:
                add(key,title,'review','Plex: Seerr marks this available, but its exact external ID remains absent from the primary server catalogue.','Review Plex library visibility or intentional deletion. No library scan, metadata write or media deletion was triggered.',key)
    wanted_count=0
    for wanted in native.get('subtitleWanted',[]):
        if not isinstance(wanted,dict):continue
        movie=wanted.get('kind')=='movies';parent=wanted.get('radarrId' if movie else 'sonarrSeriesId');target=(movies if movie else shows).get(parent)
        if not target or target.get('monitored') is not True:continue
        key=('radarr:movie:' if movie else 'sonarr:series:')+str(parent);suffix=str(wanted.get('sonarrEpisodeId') or parent)
        langs=wanted.get('missing_subtitles',[])
        if not isinstance(langs,list) or not langs:continue
        wanted_count+=1;obs=observe('subtitle:'+key+':'+suffix)
        # Native wanted list describes the enabled language profile, not optional languages.
        if now-obs['first']>=7*86400:
            names=', '.join(sorted({safe(l.get('name') or l.get('code2') or 'configured language',50) for l in langs if isinstance(l,dict)}))
            add(key,target.get('title') or 'Native ID '+str(parent),'waiting','Subtitles: '+names+' still wanted'+(' for '+safe(wanted.get('episode_number',''),30) if not movie else '')+'.','Bazarr continues native searches; missing provider availability alone is not a processing failure.',key)
    for issue in native.get('subtitleHealth',[]):
        if isinstance(issue,dict):message=issue.get('issue') or issue.get('message') or issue.get('description')
        else:message=issue if isinstance(issue,str) else None
        if message:add('subtitle-service','Pipeline subtitle service','review','Subtitles: '+safe(message,600),'Review the native subtitle health finding; existing media and language profiles were not changed.')
    # Import-only visibility checks catch additions outside Seerr too, bounded to this week.
    for imp in imports:
        if imp.get('source')!='radarr':continue
        parent=imp.get('parentId');target=movies.get(parent)
        if not target or target.get('monitored') is not True or target.get('hasFile') is not True:continue
        key='radarr:movie:'+str(parent);guid='tmdb://'+str(target.get('tmdbId'))
        if plex_ids.get(('movie',guid)) or plex.get('complete') is not True or 'movie' in plex.get('unknownGuidTypes',[]):continue
        if now-imp['at']>=24*3600 and now-observe('plex-absent:'+key,str(target.get('movieFileId') or target.get('fileId')))['first']>=24*3600:
            add(key,target.get('title','Movie'),'review','Plex: native movie import recorded, but exact TMDb identity remains absent from the primary library.','Check scan history or intentional deletion; no scan was forced.',key)
    observations={k:v for k,v in observations.items() if isinstance(v,dict) and v.get('last',0)>=now-14*86400}
    observations=dict(sorted(observations.items(),key=lambda item:item[1]['last'],reverse=True)[:5000])
    available_count=sum(v.get('event')=='request-available' for v in events.values())
    sab_completed=sum(v.get('event')=='sab-completed' for v in events.values())
    sums=['Compact pipeline (observed seven days): SAB completions='+str(sab_completed)+'; imports='+str(len(imports))+'; native upgrade/import pairs='+str(replacements)+'; requests marked available='+str(available_count)+'; subtitle download/upgrade events='+str(subtitle_downloads)+'.',
          'Pipeline current state: '+str(len(groups))+' title/service group(s); required subtitle items awaiting search='+str(wanted_count)+'. Intentional native SAB post-processing waits are not failures.']
    playback=native.get('playback')
    if isinstance(playback,dict):
        sums.append('Optional playback history (Tautulli): '+str(playback.get('observed','unknown'))+' recorded session(s); history coverage '+('complete' if playback.get('complete') is True else 'partial')+'. Session counts do not certify error-free playback or identify the primary server independently.')
    blocks=[]
    if history_notes:sums.append('Weekly native history partially captured: '+', '.join(history_notes)+'. Activity counts are observed lower bounds; current workflow checks remain available.')
    if warnings:blocks.append(['','[Media pipeline] COVERAGE UNVERIFIED','Finding: '+'; '.join(warnings[:8]),'Recommended next step: Review the affected API/configuration or capture limit. Partial history is not a complete weekly total.'])
    for key,row in sorted(groups.items(),key=lambda kv:(kv[1]['status']!='review',kv[1]['title'])):
        block=['','[Media pipeline] '+row['title']+' | '+('NEEDS ATTENTION' if row['status']=='review' else 'AUTOMATION PENDING'),'Pipeline stages:']
        if row['entity']:block.append('Entity key: '+row['entity'])
        block+=row['lines'][:8]+['Action taken: Read-only verification; acquisition, subtitle searches, imports and cleanup remain owned by their applications.','Recommended next step: '+' '.join(row['steps'][:2])]
        blocks.append(block)
    # Keep ordinary old acquisition/subtitle waits compact in email; full rows stay in fullBody.
    activity=bool(imports or available_count or subtitle_downloads)
    state={'schema':1,'observedAt':native['observedAt'],'primaryPlexMachineId':native.get('plex',{}).get('machineId') or old.get('primaryPlexMachineId',''),'episodeOffset':native.get('episodeOffset',0),'trackingSince':old.get('trackingSince',now),'events':events,'observations':observations,'requests':dict(sorted(((k,v) for k,v in request_state.items() if isinstance(v,dict) and v.get('seen',0)>=now-31*86400),key=lambda pair:pair[1]['seen'],reverse=True)[:2000])}
    if state['trackingSince']>cutoff:sums.append('Pipeline observation began during this week. Native retained history may backfill imports/subtitles; unavailable earlier request transitions are not reconstructed.')
    return blocks,sums,attention,int(bool(warnings)),state,bool(groups or warnings or activity)
# END COMPACT MEDIA PIPELINE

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
    outcomes=data['weeklyBackupOutcomes']={}
    def backup_outcome(key,label,obj,running,pending_ack=False):
        section='history';title='Verified';facts=[];step=''
        copy_ok=obj.get('copy')=='OK' and obj.get('verification')==('rsync_transfer_verified' if key=='mediaBackup' else 'sha256_verified')
        sample=obj.get('mediaRestore',{}).get('status','unknown') if key=='mediaBackup' and isinstance(obj.get('mediaRestore'),dict) else obj.get('restoreDrill','unknown')
        sample=str(sample).upper()
        pending=sample in ('UNKNOWN','UNVERIFIED','NOT_STARTED','NOT_EXPORTED','PENDING','DEFERRED')
        native=data.get('scheduleConflicts',{}).get('nextRuns',{}).get(obj['name'],{})
        next_at=native.get('nextAt');next_valid=number(next_at) and now<next_at<=now+604800;previous=native.get('lastEligibleAt');grace=native.get('finishGrace')
        # A vault poll is not a promised transfer or restore attempt. Only periodic
        # media copies and standalone drills can become overdue on their own slot.
        overdue=(key in ('mediaBackup','restore') and moment(previous) and number(grace)
            and previous>obj['epoch']+60 and now>previous+grace)
        retry=(' Waiting for the next scheduled backup retry'+(' at '+stamp(next_at) if next_valid else '')+'.') if key=='mediaBackup' else ' Waiting for the next eligible ISS backup retry.'
        if running:
            section='progress';title='Retry running';facts=['A newer backup retry is running. Its copy and verification results are not yet confirmed.'];step='No action needed while the retry is running.'
        elif key=='restore':
            if obj['status']=='OK':
                facts=['Selected restore checks passed. This is a sample, not a complete recovery test.']
                cov=obj.get('restoreCoverage',{})
                if isinstance(cov,dict) and isinstance(cov.get('applications'),list):facts.append('Checked: '+', '.join(safe(a,80) for a in cov['applications'][:8] if isinstance(a,str))+'.')
                if isinstance(obj.get('databases'),dict):facts.append('Databases: '+str(obj['databases'].get('passed',0))+' passed; '+str(obj['databases'].get('unverified',0))+' unverified.')
            elif obj['status'] in ('DEFERRED','PENDING','UNVERIFIED'):
                section='progress';title='Restore check pending';facts=['The restore sample is incomplete; existing backups are retained.'];step='Waiting for the next scheduled restore drill'+(' at '+stamp(next_at) if next_valid else '')+'. No action needed now.'
            else:
                section='attention';title='Restore check needs review';facts=['The selected restore checks did not pass; existing backups are retained.'];step='Review the failed restore check in the attached report before relying on that sample.'
        elif not copy_ok:
            section='attention';title='Copy needs review'
            if obj.get('copy')=='OK':facts=['The copy completed, but its transfer verification was not confirmed.']
            elif obj.get('copy') in ('not_started','NOT_STARTED'):facts=['The backup copy did not start; preflight or readiness checks did not complete.']
            else:facts=['The latest backup copy did not complete successfully.']
            step='Review the failed backup check in the attached report; scheduled checks continue.'
        else:
            facts=['Backup copied to ISS and '+('transfer verification passed.' if key=='mediaBackup' else 'SHA-256 verification passed.')]
            blockers=[]
            if obj.get('lastError'):blockers.append('The backup producer recorded another error; review its diagnostic evidence.')
            if obj.get('retention') in ('FAILED','WARNING','ERROR'):blockers.append('Backup retention cleanup needs review; the verified copy is retained.')
            if obj.get('shutdown')=='offline_observed':facts.append('ISS shutdown confirmed.')
            elif obj.get('shutdown') in ('requested_still_reachable','FAILED'):blockers.append('ISS shutdown was not confirmed.')
            if sample in ('FAILED','ERROR','CRITICAL','WARNING','ATTENTION'):blockers.append('The restore sample reported a failure or warning.')
            elif pending:
                section='progress';title='Restore check pending';facts.append('The restore sample was not completed.');step=retry.strip()+' No action needed now.'
            if pending_ack:
                facts[0]='The previous backup copy to ISS passed SHA-256 verification.'
                facts.append('The latest local backup is waiting for ISS transfer confirmation.')
                request=wrappers.get('vaultRequest',{}).get('snapshot',{})
                cadence=native.get('cadenceSeconds');due=request.get('completedAt')
                delivery_grace=max(900,grace) if number(grace) else 1800
                if moment(due) and number(cadence) and cadence>0 and now-due>2*cadence+delivery_grace:
                    blockers.append('ISS delivery has not been confirmed after two scheduled checks and their finish allowance.')
                else:
                    section='progress';title='ISS transfer pending';step='Waiting for the next eligible ISS backup check. No action needed now.'
            if blockers:
                section='attention';title='Follow-up needs review';facts+=blockers;step='Review the affected check in the attached report; the verified copy remains available.'
            elif key=='mediaBackup' and sample=='OK' and obj.get('mediaRestore',{}).get('resolvedPreviousUnverified') is True and obj['mediaRestore'].get('opportunistic') is True and bool(obj['mediaRestore'].get('sourceRunId')) and wrappers.get('mediaSuccess',{}).get('snapshot',{}).get('schema')==2 and obj['mediaRestore'].get('sourceRunId')==wrappers.get('mediaSuccess',{}).get('snapshot',{}).get('runId') and obj['mediaRestore'].get('policySha256')==wrappers.get('mediaSuccess',{}).get('snapshot',{}).get('policySha256') and moment(obj['mediaRestore'].get('epoch')):
                section='completed';title='Restore retry verified';facts.append('The pending restore sample passed during an owned ISS backup session.');step='No action needed for this sample. The original copy time is unchanged.'
            elif section=='history' and obj['status'] in ('WARNING','FAILED','ATTENTION','ERROR','CRITICAL'):
                if obj.get('notification')=='failed':section='progress';title='Delivery retry pending';facts.append('Notification delivery is pending.');step='Automatic notification retry remains pending; no action needed now.'
                else:section='attention';title='Producer warning';facts.append('The backup producer recorded another warning.');step='Review the producer warning in the attached report.'
        if overdue and (key=='mediaBackup' and pending or key=='restore' and section=='progress') and not running:
            section='attention';title='Restore retry overdue';facts.append('A scheduled retry and its finish allowance have passed without a new completed result.');step='Review why the scheduled backup or restore retry did not complete.'
        outcomes[label]={'section':section,'title':'['+label+'] '+title,'finding':' '.join(facts),'step':step}
        return section=='attention'
    for key,label,default in [('plex','Plex database maintenance',8*86400),('mediaBackup','Media backup',8*86400),('vaultBackup','Vault backup',3*86400),('restore','Restore drill',35*86400)]:
        try:
            obj=read(key,label)
            if obj is None:continue
            expected={'plex':'media_plex_dbrepair','mediaBackup':'backup_media_remote','vaultBackup':'backup_vault_remote','restore':'backup_restore_drill'}[key]
            if obj.get('name')!=expected or not isinstance(obj.get('status'),str):problem(label,'Producer identity/status mismatch.');continue
            if not timestamp(label,obj,age_limit(key,default)):continue
            pending_ack=False
            status=obj['status'];reason=safe(obj.get('summary','No producer summary supplied'),900)
            execution=obj.get('currentExecution',{})
            running=(key in ('mediaBackup','vaultBackup') and isinstance(execution,dict)
                and execution.get('schema')==1 and execution.get('name')==expected
                and execution.get('liveProof') is True and execution.get('executionStatus')=='RUNNING'
                and execution.get('finishedAt') is None and moment(execution.get('startedAt'))
                and execution['startedAt']>obj['epoch'])
            if running: status='RUNNING'
            operated=operated or (max(cutoff,saved.get('lastReportAt',0)+1)<=obj['epoch']<=now and status in ('OK','WARNING'))
            if status_attention(status) and key=='plex':active+=1
            summary.append(f'{label}: recorded status={safe(status,30)}; observed {stamp(obj["epoch"])}'+(' (historical)' if not states[label] else '')+'.')
            lines=['',f'[{label}] {safe(status,30)}','Observed: '+stamp(obj['epoch'])+'; runtime seconds='+count(obj,'duration_seconds')+'.',('Previous attempt: ' if running else 'Recorded outcome: ')+reason]
            if running:
                lines.append('Current execution: Newer backup retry is running since '+stamp(execution['startedAt'])+'; the previous attempt '+obj['status'].lower()+'. Completion and new protection remain unverified.')
            if key=='plex':
                if isinstance(obj.get('details'),str) and obj['details']:
                    lines.append('Producer findings and actions: '+safe(obj['details'],3500))
                # The native receipt currently supplies aggregate operational counters.
                counters=dict(re.findall(r'\b(processed|successful|failed|repaired|healthy|warnings|errors|recovered)=(\d+)\b',str(obj.get('summary',''))))
                if counters:lines.append('Latest maintenance counts: '+'; '.join(name+'='+value for name,value in counters.items())+'.')
                lines.append('Scope: latest recorded DBRepair run across its configured Plex instances; no new database check was performed by reporting.')
            elif key in ('mediaBackup','vaultBackup'):
                lines.append(('Previous completed attempt: copy=' if running else 'Latest execution: copy=')+safe(obj.get('copy','unverified'),40)+'; verification='+safe(obj.get('verification','unverified'),80)+'; phase='+safe(obj.get('phase','unknown'),40)+'; shutdown='+safe(obj.get('shutdown','not recorded'),40)+'.')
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
                                        pending_ack=True;lines.append('Pending ISS protection: the latest completed local generation has not been acknowledged by this receipt. The owning backup consumer handles delivery.')
                                    else:lines.append('Latest completed local generation matches the delivered request identity.')
                    lines.append('Vault-linked restore sample: '+safe(obj.get('restoreDrill','not exported'),40)+'; recorded sample time='+stamp(obj.get('restoreDrillEpoch',0))+'. A not-due/skipped sample is not a newly passed test.')
            else:
                coverage=obj.get('restoreCoverage',{})
                db=obj.get('databases',{})
                if isinstance(coverage,dict) and isinstance(coverage.get('applications'),list):
                    apps=', '.join(safe(a,80) for a in coverage['applications'][:12] if isinstance(a,str))
                    facts='Applications checked: '+(apps or 'none')+'.'
                    if isinstance(db,dict):facts+=' Database checks: passed='+str(db.get('passed',0))+'; failed='+str(db.get('failed',0))+'; unverified='+str(db.get('unverified',0))+'.'
                    lines.append(facts)
                lines.append('Scope: only the producer-selected restore sample. A passed sample does not prove every app, media file or boot recovery path.')
            if key!='plex':active+=int(backup_outcome(key,label,obj,running,pending_ack))
            if key!='plex':next_action=outcomes[label]['step'] or 'No intervention indicated by this recorded result.'
            else:next_action='Review the native Plex maintenance finding.' if status_attention(status) else 'No new maintenance action was performed by reporting.'
            lines.append('Next action: '+next_action)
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
                    if status=='VERIFICATION PENDING':lines.append('Review required outcomes: '+str(sum(r.get('status')=='ATTENTION' for r in rows))+'.')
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

pipeline_blocks,pipeline_summary,pipeline_active,pipeline_partial,pipeline_state,pipeline_notify=media_pipeline_review(data,now,cutoff,saved,safe,stamp)
mf_blocks,mf_summary,mf_active,mf_partial,mf_coverage,mf_changes,mf_open,mf_new=metafusion_review()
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
# Exact native optional-overlay and scheduled-file skips are operational detail.
# Apply the same policy to retained catalogue entries awaiting the next scan.
def informational_kometa_notice(issue):
    message = str(issue.get("message", "")).strip()
    return issue.get("severity") in ("INFO", "WARNING", "WARN") and (
        message == "This file not scheduled to run" or bool(re.fullmatch(
        r"No Items found for Overlay File \(\d+\) \S[^\r\n]*", message)))
issues = [dict(value) for value in catalogue.get("issues", {}).values()
          if not informational_kometa_notice(value) and not maintenance_only(value) and (not value.get("resolvedAt") or value.get("resolvedAt", 0) >= max(cutoff, saved.get("lastReportAt",0)+1))]
issues.sort(key=lambda issue: (bool(issue.get("resolvedAt")), issue.get("severity") not in ("FATAL", "CRITICAL", "ERROR"), -issue.get("lastSeen", 0)))
resolved = sum(bool(issue.get("resolvedAt")) for issue in issues)
runs = [run for run in catalogue.get("runs", []) if run.get("finished", 0) >= cutoff]
partial = bool(data.get("gap") or data.get("backlog") or catalogue.get("dropped") or catalogue.get("trackingSince", now)>cutoff)
latest_run = max(runs, key=lambda run: run.get("finished", 0), default={})
latest_start = latest_run.get("started", 0)
# Completed scoped runs, not log absence, decide native resolutions.
# Completed units only: interrupted rsync units are never counted as proven movement.
def torrent_movement_summary(wrapper):
    if not isinstance(wrapper,dict): return [],False
    snapshot=wrapper.get("snapshot")
    if wrapper.get("status")!="available" or not isinstance(snapshot,dict):
        return ["", "TORRENT MOVEMENT (7 DAYS)", "Awaiting measured movement evidence; earlier transfers are not reconstructed."],False
    def valid(v): return isinstance(v,int) and not isinstance(v,bool) and v>=0
    try:
        rows=snapshot["runs"]
        if not isinstance(rows,list) or len(rows)>512 or not valid(snapshot.get("trackingSince")): raise ValueError()
        dropped=snapshot.get("droppedBeforeEpoch")
        if dropped is None:dropped=0
        if not valid(dropped):raise ValueError()
        selected={}
        for row in rows:
            if not isinstance(row,dict) or not isinstance(row.get("id"),str) or not all(valid(row.get(k)) for k in ("epoch","files","bytes","replacedDestinationBytes")): raise ValueError()
            if row["epoch"]>now+300: raise ValueError()
            if row["epoch"]>=cutoff: selected[row["id"]]=row
        values=list(selected.values()); files=sum(x["files"] for x in values); size=sum(x["bytes"] for x in values)
        growth=size-sum(x["replacedDestinationBytes"] for x in values)
        partial=snapshot["trackingSince"]>cutoff or dropped>=cutoff or any(x.get("status") in ("RUNNING","FAILED") or x.get("partialTransferUncounted") for x in values)
        lines=["", "TORRENT MOVEMENT (7 DAYS)", f"Completed transfers: {files:,} file(s), {size/1073741824:.2f} GiB.", f"Logical destination change: {growth/1073741824:+.2f} GiB after replacing existing files; physical allocation may differ."]
        if partial: lines.append("Coverage is partial: tracking began during this week or a run is unfinished/failed. Totals include confirmed completed units only.")
        return lines,bool(files or size)
    except (KeyError,TypeError,ValueError):
        return ["", "TORRENT MOVEMENT (7 DAYS)", "Movement receipt invalid; totals unverified. Existing transfers are unchanged."],True
movement_lines,movement_notify=torrent_movement_summary(data.get("torrentMovement"))


# BEGIN WEEKLY ACTION PRESENTATION
"""Read-only weekly effectiveness from exact producer lifecycle records, not guesses."""
def automation_effectiveness(data, now, cutoff):
    def obj(v):return v if isinstance(v,dict) else {}
    def seq(v):return v if isinstance(v,list) else []
    def epoch(v):return isinstance(v,(int,float)) and not isinstance(v,bool) and 0<v<=now
    health=obj(obj(data.get('mediaProducers')).get('health'))
    issues=seq(health.get('issues'))
    if not issues: issues=seq(obj(health.get('snapshot')).get('issues'))
    automatic=[r for r in issues if isinstance(r,dict) and r.get('active') is False and epoch(r.get('resolvedAt')) and r['resolvedAt']>=cutoff and r.get('resolutionKind') in ('automatic','auto_reconciled','reconciled','import_verified','cleanup_verified')]
    reconciled=seq(health.get('reconciledThisWeek'))
    exact_reconciled={(r.get('app'),r.get('id'),r.get('arrReconciledAt')) for r in reconciled if isinstance(r,dict) and epoch(r.get('arrReconciledAt')) and r['arrReconciledAt']>=cutoff}
    # Different counters remain separate: lifecycle closures can refer to the
    # same exact download as a reconciliation; never add them into one total.
    work=obj(data.get('operationalWork'));fresh=work.get('schema')==1 and epoch(work.get('observedAt')) and now-work['observedAt']<=7200
    rows=[r for r in seq(work.get('work')) if isinstance(r,dict) and isinstance(r.get('missedEligibleOpportunities',0),int) and not isinstance(r.get('missedEligibleOpportunities'),bool) and r.get('missedEligibleOpportunities',0)>=0] if fresh else []
    progressing=[r for r in rows if r.get('pending') is True and not r.get('sourceUnverified') and r.get('missedEligibleOpportunities',0)<2]
    stalled=[r for r in rows if r.get('pending') is True and r.get('scheduled') is True and not r.get('sourceUnverified') and r.get('missedEligibleOpportunities',0)>=2]
    oldest=min((r for r in stalled if epoch(r.get('blockedSince'))),key=lambda r:r['blockedSince'],default=None)
    lines=['AUTOMATION EFFECTIVENESS',f'Exact download reconciliations this week: {len(exact_reconciled)}; explicitly automatic issue closures: {len(automatic)} (overlap possible; not added).']
    import statistics
    administrative=[r for r in issues if isinstance(r,dict) and r.get('active') is False and epoch(r.get('resolvedAt')) and r['resolvedAt']>=cutoff and any(x in str(r.get('resolutionKind','')).lower() for x in ('manual','operator','dismiss','archiv'))]
    durations=[r['resolvedAt']-r['firstSeen'] for r in automatic if epoch(r.get('firstSeen')) and r['resolvedAt']>=r['firstSeen']]
    median=(f"{statistics.median(durations)/60:.0f} min ({len(durations)} recorded samples)" if durations else 'not established from verified records')
    lines.append(f'Verified automatic resolution time: median {median}; user/administrative closures: {len(administrative)} (not automatic recoveries).')
    from collections import Counter
    blockers=Counter(str(r.get('classification','Unknown')).replace('_',' ').lower() for r in issues if isinstance(r,dict) and r.get('active') is True and r.get('severity') in ('WARNING','ERROR') and r.get('stage')!='awaiting-archival')
    if blockers: lines.append('Top current blocker groups: '+ '; '.join(f'{k}: {v}' for k,v in blockers.most_common(3))+'. Exact items/actions remain in their owner groups.')
    if fresh:
        lines.append(f'Pending workflows: {len(progressing)} without repeated eligible misses; {len(stalled)} repeatedly deferred despite eligible opportunities.')
        if oldest:
            import re
            reason=re.sub(r'(api[_-]?key|token|password)=([^\s&;]+)',r'\1=redacted',str(oldest.get('blocker','Owner evidence requires review')),flags=re.I)
            reason=re.sub(r'/(?:mnt|boot|run)/[^\s;]+','recorded path',reason).replace('\n',' ')[:180]
            lines.append('Oldest repeatedly blocked owner: '+str(oldest.get('name','unknown'))+' — '+reason+'. Saved --explain evidence gives the next retry.')
    else:lines.append('Pending-work coverage unavailable/stale; no healthy backlog result inferred.')
    handoffs=[r for r in seq(data.get('handoffSummary')) if isinstance(r,dict)]
    verified=sum(r.get('stage')=='verified' and epoch(r.get('verifiedAt')) and r['verifiedAt']>=cutoff for r in handoffs)
    repeated=sum(isinstance(r.get('missedEligibleOpportunities'),int) and r['missedEligibleOpportunities']>=2 and r.get('stage')!='verified' for r in handoffs)
    if handoffs:lines.append(f'Cleanup handoffs: {verified} verified this week; {repeated} repeatedly deferred after explicit admission. Accepted requests are not completed cleanup.')
    for record in seq(data.get('spaceHeadroom')):
        if not isinstance(record,dict) or record.get('schema')!=1 or not epoch(record.get('epoch')) or now-record['epoch']>7*86400:continue
        if record.get('status')=='SHORTFALL':lines.append(str(record.get('owner','Producer'))+': last admitted-space check lacked '+str(record.get('shortfallBytes',0))+' bytes; protected backups/recovery retained. This is recorded preflight evidence, not current free space.')
    return lines

"""Action-focused presentation of validated weekly producer blocks.

Adapters retain native identities and proof. This reducer changes reporting only:
no title-based cross-producer joins, absence-based recovery or corrective actions.
"""
def weekly_presentation(families, issues, latest_start, data, now, cutoff, safe, stamp,
                        advice, maximum, completed_updates, summaries):
    from collections import defaultdict
    import re, datetime
    buckets={name:{} for name in ('attention','progress','completed','history')}
    def add(section,key,title,finding,action='',step='',detail=()):
        group=buckets[section].setdefault(key,dict(title=title,findings=[],actions=[],steps=[],details=[]))
        for field,value in (('findings',finding),('actions',action),('steps',step)):
            if value and value not in group[field]:group[field].append(value)
        for line in detail:
            line=safe(line,4000)
            if line and line not in group['details']:group['details'].append(line)
    def value(block,prefixes):
        return next((line.split(':',1)[1].strip() for line in block[2:] if line.startswith(prefixes)), '')
    def compact_reason(text):
        text=re.sub(r'; reference: .*$', '',text)
        text=re.sub(r'(?:\(redacted\)|https?://\S+)?/library/sections/\S*\?\S+', 'Plex bulk request',text)
        text=re.sub(r'(?<![A-Za-z0-9])/(?:mnt|boot|run|config)/[^\s;]+', 'recorded path',text)
        return safe(text,300)
    def human_bytes(size):
        for scale,unit in ((1073741824,'GiB'),(1048576,'MiB'),(1024,'KiB')):
            if size>=scale:return str(round(size/scale,2))+' '+unit
        return str(size)+' B'
    def update_hold(text):
        labels=[]
        for pattern,label in (
            (r'observation hold|stability hold','Candidate stability period'),
            (r'protected scheduled|finish-by buffer','Scheduled work must finish first'),
            (r'outside.*window|next.*window','Approved update window'),
            (r'daily.*limit','Daily update limit'),
            (r'backup.*(required|overdue|unverified)|verified backup required','Verified backup required'),
            (r'producer|active.*job|transcod|application.*busy','Application work must finish first'),
            (r'unverified|unavailable|invalid','Update evidence needs review')):
            if re.search(pattern,text,re.I):labels.append(label)
        if labels:return '; '.join(labels[:3])+'.'
        clause=compact_reason(text.split(';',1)[0]).strip()
        return clause if len(clause)<=140 else clause[:140].rsplit(' ',1)[0]+'…'
    # Current native parent IDs are the only cross-producer join key. A title
    # remains local to its producer when no such proof is available.
    pipeline_ids={}
    for family,blocks in families.items():
        for block in blocks:
            if len(block)<2:continue
            heading=re.sub(r'^\d+\. ', '',block[1]);owner=heading.split(']',1)[0].lstrip('[')
            entity=value(block,('Entity key:',))
            title=heading.split('] ',1)[-1].split(' | ')[0]
            key=('entity',entity) if entity else (family,owner) if family=='protection' and owner in ('Media backup','Vault backup','Restore drill') else (family,heading)
            if family=='pipeline' and entity:pipeline_ids[entity]=heading.split(' | ')[0]
            if entity in pipeline_ids: title=pipeline_ids[entity]
            else:title=heading.split(' | ')[0] if family!='health' else heading
            details=[line for line in block[2:] if not line.startswith(('Entity key:','Action taken:','Next action:','Next step:','Recommended next step:'))]
            step=value(block,('Recommended next step:','Next step:','Next action:','Recommended action:'))
            if 'COVERAGE UNVERIFIED' in heading:
                add('attention',key,'['+owner+'] Evidence unavailable',compact_reason(value(block,('Finding:',)) or ' '.join(details)),step='Check the affected producer and its current evidence in the attachment.',detail=details);continue
            if family=='health':
                # Shorten release labels for display only. Identity keys above
                # remain exact native IDs or the original producer heading.
                if entity not in pipeline_ids:
                    display=heading.split(' | ',1)[-1]
                    match=re.match(r'^(.*?)[. _-]+(S[0-9]{1,2}(?:E[0-9]{1,3})?)(?:[. _-]|$)',display,re.I)
                    if match:title='['+owner+'] '+match[1].replace('.',' ')+' — '+match[2].upper()
                counts=re.search(r'Current findings: (\d+);.*?: (\d+)', '\n'.join(block))
                current=int(counts[1]) if counts else 0
                if not current:
                    # Lifecycle closure alone does not establish successful import.
                    add('history',key,title,'Producer closed reporting records; import/recovery is not inferred.',detail=details);continue
                reasons=[]
                for line in block:
                    m=re.match(r'- Review: (.*?); (\d+) related record',line)
                    if m:reasons.append(m[1].replace('_',' ').lower()+' ('+m[2]+')')
                evidence=next((compact_reason(line.strip()) for line in block if line.startswith('  ') and not line.lstrip().startswith('Additional')), '')
                add('attention',key,title,'; '.join(reasons) or str(current)+' current warning(s)',
                    '',
                    'Review the release-to-series/movie match in Arr before importing.' if any('manual' in r or 'pack' in r for r in reasons) else 'Confirm the historical import/cancellation before dismissing the attempt.' if any('download flow review required' in reason for reason in reasons) else 'Check the current library file/path; guarded cleanup retries automatically.' if any('sab stranded media' in reason for reason in reasons) else 'Review the native import/storage blocker shown above.',detail=details)
                if any('manual' in reason for reason in reasons) and 'matching series via grab history' in evidence:
                    evidence='Sonarr matched grab history, but release identity did not meet its automatic-import rules.'
                elif any('sab stranded media' in reason for reason in reasons):
                    evidence=('Last cleanup blocker: '+evidence.split('Cleanup preserved:',1)[1].strip()) if 'Cleanup preserved:' in evidence else 'Completed payload remains on disk; current import/destination proof remains unverified.'
                elif any('download flow review required' in reason for reason in reasons):
                    evidence='Download is absent from current queues/history; import or cancellation remains unverified.'
                if any('sab stranded media' in reason for reason in reasons):
                    buckets['attention'][key]['findings']=[]
                    evidence='Completed download retained because its current library destination is not verified.'
                if any('manual' in reason for reason in reasons) and evidence:
                    buckets['attention'][key]['findings']=[]
                    evidence=str(current)+' import warning(s): '+evidence
                if evidence:add('attention',key,title,evidence)
                continue
            if family=='pipeline':
                facts=[line for line in block[2:] if line and not line.startswith(('Entity key:','Pipeline stages:','Action taken:','Next step:','Recommended next step:'))]
                # Missing monitored media and subtitle waits belong to native
                # acquisition. Promote only explicit failed/error evidence.
                failure=any(re.search(r'\bfailed\b|\bunreachable\b|\berror\b',line,re.I) for line in facts)
                section='attention' if failure else 'progress'
                if key in buckets['attention']:section='attention'
                add(section,key,title,' '.join(facts),'',step if failure else '',detail=details);continue
            if family=='metafusion':
                codes=value(block,('Related native findings:',))
                finding=value(block,('Finding:',)) or 'Native processing requires review.'
                if 'episode_layout_conflict' in codes:finding='Episode layout conflicts with the expected ordering.';step="Review this series' episode layout in MetaFusion."
                elif 'episode_order_unresolved' in codes:finding='Episode ordering could not be resolved safely.';step="Review this series' ordering in MetaFusion; do not force a mapping."
                elif 'different' in codes:finding='Plex metadata/artwork differs from the intended output.';step='Review the remaining output mismatch in MetaFusion.'
                elif codes:
                    finding+=' Native reason: '+codes.split('; ',1)[-1]+'.'
                if 'Additional actionable' in title:
                    finding=re.sub(r' findings exceed the producer example limit\.', ' additional findings are available in MetaFusion.',finding)
                    step='Review the remaining queue in MetaFusion; these titles were not included in its export.'
                add('attention',key,title,finding,step=step,detail=details);continue
            if family=='jobs':
                terminal=bool(re.search(r'\] (?:RESOLVED|RECOVERED|COMPLETED|OK)\b',heading))
                section='completed' if terminal else 'attention'
                finding=value(block,('Message:','Reason:','Finding:','Condition:')) or 'Native job evidence needs review.'
                if terminal:finding=value(block,('Verified resolved:',)) or 'Native recovery was verified for the earlier job finding.'
                add(section,key,'['+owner+'] '+('Recovery recorded' if terminal else 'Job needs review'),compact_reason(finding),step=step if not terminal else '',detail=details);continue
            if family=='media':
                if owner=='Media integrity':
                    native=data.get('mediaProducers',{}).get('integrity',{}).get('snapshot',{})
                    actionable=any(type(native.get(k)) is int and native[k]>0 for k in ('actionableFindings','replacementCandidates','recoveryAttention')) or native.get('status')=='FAILED'
                    if not actionable:
                        add('history',key,'[Media integrity] Coverage',value(block,('Finding:',)),detail=details);continue
                    counts=[str(native[k])+' '+label for k,label in (('replacementCandidates','replacement candidate(s)'),('actionableFindings','check finding(s)'),('recoveryAttention','recovery blocker(s)')) if type(native.get(k)) is int and native[k]>0]
                    add('attention',key,'[Media integrity] Verification/replacement',('; '.join(counts)+'.') if counts else 'Audit/verifier evidence needs review; corruption is not established.',step='Review the affected verification or recovery blocker in the attachment; only confirmed corruption can qualify for replacement.',detail=details);continue
                if owner=='Media cleanup':
                    section='attention' if re.search(r'\bFAILED\b|\bWARNING\b',heading) else 'progress' if re.search(r'\bDEFERRED\b|\bRUNNING\b',heading) else 'completed'
                    if section=='completed':continue # Seven-day proven counters below.
                    add(section,key,title,value(block,('Reason:',)) or 'Cleanup has pending work.',step='Scheduled cleanup retries pending work.' if section=='progress' else 'Review the failed cleanup check in the attachment; completed work remains retained.',detail=details);continue
            if family=='protection':
                if owner=='Media container updates':
                    if 'VERIFIED INSTALLED' in heading:continue # One verified total, no job dump.
                    if 'CANDIDATE' in heading:
                        unknown='CHECK UNVERIFIED' in heading or any('stale/unverified' in x or 'older than 24 hours' in x for x in block)
                        prolonged='PROLONGED CANDIDATE' in heading and not re.search(r'\| (?:window|schedule|observation|stability)(?:,|$)',heading,re.I)
                        section='attention' if unknown or prolonged else 'progress'
                        # Age alone is not a continuous lock or failed update.
                        candidates=[]
                        for line in details:
                            if line.startswith('- '):candidates.append([line[2:].split(';',1)[0],'Awaiting the next eligible check.'])
                            elif line.strip().startswith('Recorded hold:') and candidates:candidates[-1][1]=update_hold(line.split(':',1)[1].strip())
                        finding=' '.join(name+': '+reason for name,reason in candidates[:3])
                        if len(candidates)>3:finding+=' '+str(len(candidates)-3)+' additional candidates in the attachment.'
                        add(section,(owner,'candidates',section),'[Media container updates] Waiting candidates',
                            finding or 'Update candidate evidence requires review.',
                            step='Review the recorded hold if it persists; the coordinator retries automatically.' if section=='attention' else 'Waiting for the next eligible maintenance check; no action needed now.',detail=details);continue
                    needs_review=any(re.match(r'Review required outcomes: [1-9][0-9]*\.',line) for line in block)
                    add('attention' if needs_review else 'progress',key,title,
                        'Installed update verification needs review. '+compact_reason(value(block,('  Evidence:','Evidence:'))) if needs_review else 'Update installed; follow-up verification is pending.',step='Review the coordinator verification check in the attachment.' if needs_review else 'Automatic verification continues; no action needed now.',detail=details);continue
                outcome=data.get('weeklyBackupOutcomes',{}).get(owner)
                if owner in ('Media backup','Vault backup','Restore drill') and isinstance(outcome,dict):
                    add(outcome['section'],key,outcome['title'],outcome['finding'],step=outcome['step'],detail=details)
                    continue
                if owner in ('Media backup','Vault backup','Restore drill'):
                    add('attention',key,'['+owner+'] Evidence unavailable','Current backup outcome could not be validated.',step='Review the producer receipt in the attached report.',detail=details)
                    continue
                if owner=='Plex database maintenance':
                    counts=dict(re.findall(r'\b(processed|successful|failed|repaired|healthy|warnings|errors|recovered)=([0-9]+)\b',' '.join(details)))
                    failed=bool(re.search(r'\bFAILED\b|\bWARNING\b|\bATTENTION\b|\bERROR\b',heading))
                    if failed:
                        finding='Plex database maintenance reported '+', '.join(v+' '+k for k,v in counts.items() if k in ('failed','warnings','errors') and int(v))+'.' if any(int(counts.get(k,0)) for k in ('failed','warnings','errors')) else 'Plex database maintenance recorded a warning or failure.'
                        add('attention',key,'[Plex database maintenance] Review needed',finding,step='Review the affected Plex instance and database check in the attachment.',detail=details)
                    elif any(int(counts.get(k,0)) for k in ('repaired','recovered')):
                        add('completed',key,'[Plex database maintenance] Repair/recovery completed','; '.join(v+' '+k for k,v in counts.items() if k in ('repaired','recovered') and int(v))+'.',detail=details)
                    else:add('history',key,title,'Latest recorded database maintenance evidence.',detail=details)
                else:add('attention',key,title,compact_reason(value(block,('Finding:','Recorded outcome:')) or 'Current producer outcome needs review.'),step=step,detail=details)
                continue
            add('attention',key,title,' '.join(details[:2]),step=step,detail=details)
    # Merge pending pipeline facts into a current blocker for the same proven ID.
    for key in list(buckets['progress']):
        if key in buckets['attention']:
            pending=buckets['progress'].pop(key);target=buckets['attention'][key]
            for field in ('findings','actions','steps','details'):
                target[field].extend(x for x in pending[field] if x not in target[field])
    for issue in issues:
        context=issue.get('context') or {};category,step,_=advice(issue.get('message',''),context)
        current=bool(latest_start and latest_start in issue.get('affectedRuns',[]))
        resolved=bool(issue.get('resolvedAt'))
        section='completed' if resolved else 'attention' if current else 'history'
        library=context.get('library') or 'Library not identified';item=context.get('item') or ''
        key=('kometa',library,item,category)
        title='[Kometa] '+library+' — '+category
        message='Earlier '+category.lower()+' finding cleared in two completed runs.' if resolved else compact_reason(str(issue.get('message','')))
        add(section,key,title,message,
            'Two completed runs checked the same scope without this finding.' if resolved else '',
            step if current and not resolved else '',
            ['Message: '+str(issue.get('message','')),'Last observed: '+stamp(issue.get('lastSeen',0)),
             'Reference: '+str(issue.get('id','not recorded')),
             'Status: '+('verified resolved' if resolved else 'observed in latest recorded run' if current else 'historical; not re-observed, resolution unverified')])
    if completed_updates:
        add('completed',('updates','verified'),'[Media container updates]',str(completed_updates)+' Docker update(s) installed and verified.')
    for summary in summaries:
        if summary.startswith('Media health actions this period:'):
            count=re.search(r'exact-target reconciliations=([0-9]+)',summary)
            if count and int(count[1]):add('completed',('health','reconciliations'),'[Media health]',count[1]+' download issue(s) automatically reconciled.',detail=[summary])
        if summary.startswith('Cleanup sampled seven-day'):
            measures=dict(re.findall(r'([A-Za-z -]+)=([0-9]+)',summary.split('):',1)[-1]))
            phrases=[]
            for field,label in (('retired','Arr entries retired'),('sidecars moved','sidecars sent to the recycle bin'),('empty folders removed','empty folders removed'),('SAB payloads quarantined','SAB payloads quarantined')):
                value_count=measures.get(field) or measures.get(' '+field)
                if value_count and int(value_count):phrases.append(value_count+' '+label)
            purged=measures.get(' SAB quarantine bytes purged') or measures.get('SAB quarantine bytes purged')
            if purged and int(purged):phrases.append(human_bytes(int(purged))+' of expired SAB quarantine removed')
            if phrases:add('completed',('cleanup','counters'),'[Media cleanup] Observed actions','; '.join(phrases)+'.',detail=[summary])
    invalid_movement=next((line for line in summaries if line.startswith('Movement receipt invalid')), '')
    if invalid_movement:add('attention',('torrent','evidence'),'[Torrent transfers] Evidence unavailable','Movement receipt invalid; totals unverified.',step='Review the torrent movement receipt; existing media remains unchanged.',detail=[invalid_movement])
    movement=next((line for line in summaries if line.startswith('Completed transfers:')), '')
    if movement and not re.search(r'^Completed transfers: 0 file\(s\), 0\.00 GiB',movement):
        growth=next((line for line in summaries if line.startswith('Logical destination change:')), '')
        partial=any(line.startswith('Coverage is partial:') for line in summaries)
        add('completed',('torrent','movement'),'[Torrent transfers]',movement+' '+growth+(' Coverage is partial; confirmed transfers only.' if partial else ''),detail=[line for line in summaries if line.startswith(('Completed transfers:','Logical destination change:','Coverage is partial:'))])
    archive_waits=defaultdict(list)
    for row in data.get('mediaProducers',{}).get('health',{}).get('snapshot',{}).get('issues',[]):
        if row.get('active') is True and row.get('stage')=='awaiting-archival':
            archive_waits[row.get('app','Arr')].append(row)
    for app,rows in archive_waits.items():
        add('progress',('archive-wait',app),'[Media health] Historical attempts awaiting archival',
            str(len(rows))+' '+app+' historical download record(s) await guarded automatic archival; original outcomes remain unverified.',
            step='No acknowledgement required; automatic checks continue.',detail=[str(r) for r in rows])
    retirement=data.get('retirementReview',{})
    if retirement.get('available') is True:
        stages=defaultdict(list)
        removed=[];cancelled=[]
        def retirement_epoch(value):
            try:
                parsed=datetime.datetime.fromisoformat(str(value).replace('Z','+00:00'))
                return int(parsed.timestamp()) if parsed.tzinfo is not None else 0
            except (ValueError,TypeError,OverflowError):return 0
        native=data.get('pipelineSnapshot',{})
        current_series={r.get('id'):r for r in native.get('series',[])}
        current_movies={r.get('id'):r for r in native.get('movies',[])}
        for row in retirement.get('rows',[]):
            if row.get('stage')=='removed':
                if cutoff<=retirement_epoch(row.get('removedAt'))<=now:removed.append(row)
                continue
            if cutoff<=retirement_epoch(row.get('cancelledAt'))<=now:cancelled.append(row)
            current=(current_series if row.get('app')=='Sonarr' else current_movies).get(row.get('id'))
            if current is not None:
                labels=current.get('tagLabels',[])
                row=dict(row,title=current.get('title',row.get('title')))
                if 'keep-in-arr' in labels:
                    row['stage']='protected';row['reason']='Current native keep-in-arr override; catalogue entry retained.'
                elif row.get('stage')=='approval' and ('retire-series' in labels or current.get('status')=='ended'):continue
                elif row.get('stage')=='protected':continue
                elif row.get('app')=='Sonarr' and row.get('stage')=='holding' and current.get('status')!='ended' and 'retire-series' not in labels:
                    row['stage']='approval';row['reason']='Current retire-series permission absent; pending hold cancellation on next cleanup.'
            if row.get('stage') in ('approval','protected','blocked'):stages[row['stage']].append(row)
        for stage,rows in stages.items():
            title={'approval':'[Media retirement] Continuing-series approvals','protected':'[Media retirement] Protected catalogue entries','blocked':'[Media retirement] Retirement blockers'}[stage]
            add('attention' if stage=='approval' else 'progress',('retirement',stage),title,
                str(len(rows))+' item(s): '+ '; '.join(str(r.get('title','Unknown title')) for r in rows[:4])+(' (more in attachment)' if len(rows)>4 else '')+'.',
                'Arr entries retained.',
                'Add retire-series only if you want future episodes abandoned and the series retired; keep-in-arr always prevents retirement.' if stage=='approval' else 'No action needed if protection is intentional; otherwise review the retirement blocker in the attachment.',
                detail=[str(r) for r in rows])
        if removed or cancelled:
            cleanup=buckets['completed'].get(('cleanup','counters'))
            # These are parallel summaries from the same cleanup owner. Keep the
            # retirement detail with its matching weekly count, not a second card.
            if cleanup and any(re.search(r'(?<![0-9])'+str(len(removed))+r' Arr entries retired(?:;|\.)',fact) for fact in cleanup['findings']):
                cleanup['actions'].append('Retirement removed Arr entries; library files were not deleted.')
                if cancelled:cleanup['findings'].append(str(len(cancelled))+' retirement hold cancellation(s) recorded.')
                cleanup['details'].extend(str(r) for r in removed+cancelled)
            else:
                add('completed',('retirement','outcomes'),'[Media retirement] Verified catalogue outcomes',
                    str(len(removed))+' entries removed; '+str(len(cancelled))+' hold cancellations recorded this week.',
                    'Removed entries from Arr; library files were not deleted by retirement.',
                    detail=[str(r) for r in removed+cancelled])
    conflicts=data.get('scheduleConflicts',{})
    for protected in (False,True):
        rows=[r for r in conflicts.get('risks',[]) if r.get('protected') is protected]
        if not rows:continue
        descriptions=[r['source']+' → '+r['target']+': next '+stamp(r['nextAt'])+'; measured maximum '+str(round(r['runtimeSeconds']/60,1))+'m from '+str(r['samples'])+' completed runs; projected overlap up to '+str(round(r['overlapSeconds']/60,1))+'m ('+str(r['occurrences'])+' slot(s)/7 days)' for r in rows]
        add('progress' if protected else 'attention',('schedule-conflicts',protected),
            '[Scheduling] Maintenance-protected waits' if protected else '[Scheduling] Potential run overlaps',
            '; '.join(r['source']+' may overlap '+r['target']+' at '+stamp(r['nextAt'])+' by up to '+str(round(r['overlapSeconds']/60,1))+' minutes' for r in rows[:3])+'.',
            'Forecast only; no observed failure or schedule change.',
            'Maintenance guards handle these waits; no action needed unless they are disruptive.' if protected else 'Review the timing gap if runs repeatedly overlap; schedules were not changed.',
            detail=descriptions)
    if conflicts.get('coverage'):
        add('history',('schedule-coverage',),'[Scheduling] Evidence limits',
            '; '.join(conflicts['coverage']),
            'No overlap is inferred where native timing or three recent completed runtimes are unavailable.',
            'Runtime samples accumulate on the existing report schedule; no additional job is installed.')
    if 'schedulePolicy' in data and data.get('schedulePolicy',{}).get('valid') is not True:
        add('attention',('schedule','unverified'),'[Weekly schedule] Native timing unverified','Read-only native schedule could not be validated; existing report deadline retained.','No cron entries changed.','Review the enabled User Scripts schedule.')
    attention=list(buckets['attention'].values());progress=list(buckets['progress'].values());completed=list(buckets['completed'].values());history=list(buckets['history'].values())
    attention.sort(key=lambda x:(not bool(re.search(r'backup|Evidence unavailable|Restore|verification',x['title'],re.I)),x['title']))
    def email_groups(groups):
        grouped={}
        for group in groups:
            owner=group['title'].split(']',1)[0]+']'
            signature=(owner,tuple(group['findings']),tuple(group['actions']),tuple(group['steps']))
            if signature not in grouped:grouped[signature]=dict(group,members=[])
            grouped[signature]['members'].append(group['title'])
        result=[]
        for group in grouped.values():
            if len(group['members'])>1:
                owner=group['title'].split(']',1)[0]+']'
                group['title']=owner+' '+str(len(group['members']))+' affected items'
            result.append(group)
        return result
    def render(group,detailed=False):
        facts=group['findings'] if detailed else group['findings'][:3]
        rows=['',group['title'],'Finding: '+safe(' '.join(facts),1800 if detailed else 500)]
        if not detailed and len(group.get('members',[]))>1:
            names=[title.split('] ',1)[-1] for title in group['members']]
            rows.append('Affected: '+safe('; '.join(names[:3]),240)+(' (others in attachment)' if len(names)>3 else ''))
        if group['actions']:rows.append('Action: '+safe(' '.join(group['actions']),900 if detailed else 220))
        if group['steps']:rows.append('Next step: '+safe(' '.join(group['steps']),900 if detailed else 260))
        if detailed:rows+=['Evidence:']+group['details']
        return rows
    limit=min(8,max(1,maximum));email=['MEDIA STACK WEEKLY REVIEW',
        'Period: '+stamp(cutoff)+' to '+stamp(now),str(len(attention))+' tracked issue group(s) need attention.']
    email_attention=email_groups(attention);selected=[];seen_owners=set()
    for group in email_attention:
        owner=group['title'].split(']',1)[0]
        if owner not in seen_owners and len(selected)<limit:selected.append(group);seen_owners.add(owner)
    for group in email_attention:
        if len(selected)>=limit:break
        if group not in selected:selected.append(group)
    if selected:
        email+=['','NEEDS YOUR ATTENTION']
        for group in email_attention:
            if group in selected:email+=render(group)
        if len(email_attention)>limit:email+=['',str(len(email_attention)-limit)+' additional review group(s) are in the attachment.']
    else:email+=['No action needed from you based on the available evidence.']
    native_waits=[g for g in progress if g['title'].startswith('[Media pipeline]')]
    others=email_groups([g for g in progress if g not in native_waits])
    if progress:
        email+=['','AUTOMATION IN PROGRESS']
        for group in others[:4]:email+=render(group)
        if len(others)>4:email.append(str(len(others)-4)+' additional in-progress group(s) are in the attachment.')
        if native_waits:email.append(str(len(native_waits))+' title group(s) await native acquisition/import/subtitles; no action needed for waiting alone.')
    if completed:
        email+=['','COMPLETED THIS WEEK']
        done=email_groups(completed)
        for group in done[:5]:email+=render(group)
        if len(done)>5:email.append(str(len(done)-5)+' additional completed action group(s) are in the attachment.')
    # One compact effectiveness view; per-item decisions remain in their owner groups.
    effectiveness=automation_effectiveness(data,now,cutoff)
    email+=['']+effectiveness
    detailed=['USER SCRIPT OUTCOME REPORT v1','Media Stack Weekly Review','Period: '+stamp(cutoff)+' to '+stamp(now)]
    for heading,groups in [('NEEDS YOUR ATTENTION',attention),('AUTOMATION IN PROGRESS',progress),('COMPLETED THIS WEEK',completed),('HISTORICAL / RECOVERY UNVERIFIED',history)]:
        detailed+=['',heading]
        for group in groups:detailed+=render(group,True)
    detailed+=['']+effectiveness
    detailed+=['','EVIDENCE COUNTS AND LIMITS']+list(dict.fromkeys(summaries))
    # Leave room below the attachment limit; omit whole evidence lines, never
    # truncate a Unicode character or mislabel a partial export as complete.
    bounded=[];used=0
    for line in detailed:
        size=len(line.encode('utf-8'))+1
        if used+size>880000:
            bounded+=['','Report size limit reached; remaining native detail stays in producer state.'];break
        bounded.append(line);used+=size
    detailed=bounded
    return {'body':'\n'.join(email),'fullBody':'\n'.join(detailed),'actionable':len(attention),
            'actionGroups':len(attention),'progressGroups':len(progress),'completedGroups':len(completed),
            'historicalGroups':len(history)}
# END WEEKLY ACTION PRESENTATION
families={'pipeline':pipeline_blocks,'metafusion':mf_blocks,'jobs':job_blocks,
          'health':[b for b in media_blocks if len(b)>1 and b[1].startswith('[Media health]')],
          'media':[b for b in media_blocks if len(b)>1 and not b[1].startswith('[Media health]')],
          'protection':protection_blocks}
if kometa_problem: families['jobs']=job_blocks+[['','[Kometa] COVERAGE UNVERIFIED',kometa_problem]]
presentation=weekly_presentation(families,issues,latest_start,data,now,cutoff,safe,stamp,advice,maximum,updates_completed,
    mf_summary+job_summary+media_summary+protection_summary+pipeline_summary+movement_lines)
body=presentation['body']+'\n\nDetails: see attached report.'
full_body=presentation['fullBody']
schedule_key = f"{zone}/{weekday}/{hour}/{minute}" + "|" + data.get("schedulePolicy",{}).get("signature","unverified-native-schedule")
next_due = saved.get("nextDue", next_review()) if saved.get("scheduleKey")==schedule_key or saved.get("nextDue",now+1)<=now else next_review()
if saved.get("scheduleKey")!=schedule_key and saved.get("lastReportAt",0)>0:
    eligible=data.get("schedulePolicy",{}).get("latestDue",0)
    if saved["lastReportAt"]<eligible<=now:next_due=min(next_due,eligible)
due = now >= next_due
new_state = { "schema":1, "presentationVersion":3, "scheduleRuntimeSamples":schedule_conflicts["history"], "dynamicPolicy":schedule_conflicts.get("dynamicPolicy",{}), "pipeline":pipeline_state, "scheduleKey":schedule_key, "lastCheckedAt":now, "nextDue":next_review() if due else next_due,
             "renderer":(sys.argv[8] if len(sys.argv)>8 else "not supplied"), "lastEvidenceAt":scan, "kometaEvidenceOk":not bool(kometa_problem),
             "metafusionEvidenceOk":not mf_partial,"metafusionChanges":mf_changes,"metafusionExtractionCoverage":mf_coverage,"producerEvidenceOk":job_handoff,"mediaEvidenceOk":media_states,"cleanupObservedRuns":cleanup_runs,"protectionEvidenceOk":protection_states,"reportCapabilities":["scheduled-job-review-v1","metafusion-summary-v2","metafusion-actionable-v1","weekly-notification-owner-v1","metafusion-extraction-coverage-v1","media-operations-review-v1","media-protection-review-v1","torrent-movement-v1","compact-pipeline-v1","action-groups-v3","measured-schedule-conflicts-v1"],"lastReportAt":saved.get("lastReportAt",0)}
if due:
    new_state["lastReportAt"] = now
print(json.dumps({"state":new_state,"due":due,"send":due and bool(presentation["actionGroups"] or presentation["progressGroups"] or presentation["completedGroups"] or movement_notify),"actionable":presentation["actionable"],"actionGroups":presentation["actionGroups"],"progressGroups":presentation["progressGroups"],"completedGroups":presentation["completedGroups"],"historicalGroups":presentation["historicalGroups"],"resolved":resolved+job_resolved,"lifecycleClosures":media_resolved,
                  "metafusionOpen":mf_open,"metafusionActionable":mf_active,"metafusionNewActionable":mf_new,"metafusionChanges":mf_changes,"metafusionExtractionCoverage":mf_coverage,
                  "coverageWarnings":int(bool(kometa_problem))+int(mf_partial)+job_partial+media_partial+protection_partial+pipeline_partial,"partial":partial or mf_partial or bool(kometa_problem) or bool(job_partial) or bool(media_partial) or bool(protection_partial) or bool(pipeline_partial),"verifiedMediaUpdates":updates_completed,"body":body,"fullBody":full_body,"preview":preview=="true"}))
PYWEEKLY
)" || { rm -f "$input" "$result" "$saved"; return 1; }
    stack_report_render "$program" "$epoch" "$input" "$result" "$preview" || rc=$?
    if ((rc!=0)) || ! jq -e '.state.schema==1 and (.body|type=="string")' "$result" >/dev/null 2>&1; then
        rm -f "$input" "$result" "$saved"; usr_ops_log_line ERROR reporting 'Weekly evidence collection failed; delivery deadline retained for retry; watchdog availability reporting remains active' >&2; return 1
    fi
    if [[ "$preview" == true ]]; then
        jq -r .fullBody "$result" >"$input" || return 1
        usr_report_format_file "$input" "$STATE_DIR/reports/weekly-report.txt" true || printf 'Report formatting unavailable; original report retained.\n' >&2
        jq -r .body "$result"; printf '\n--- ATTACHMENT PREVIEW ---\n'; cat "$input"; rm -f "$input" "$result" "$saved"; return 0
    fi
    local pending="$STATE_DIR/state/weekly-pending-notification.json" pending_temp previous_temp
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
        [[ ! -L "$STATE_DIR/reports/weekly-report.previous.txt" ]] || return 1
        jq -r .fullBody "$result" >"$input" || return 1
        if [[ -f "$STATE_DIR/reports/weekly-report.txt" ]];then
            previous_temp=$(mktemp "$STATE_DIR/.weekly-report.previous.XXXXXX") || return 1
            cp "$STATE_DIR/reports/weekly-report.txt" "$previous_temp" && mv "$previous_temp" "$STATE_DIR/reports/weekly-report.previous.txt" || return 1
            if [[ -f "$STATE_DIR/reports/weekly-report.txt.details.json" && ! -L "$STATE_DIR/reports/weekly-report.txt.details.json" ]];then
                previous_temp=$(mktemp "$STATE_DIR/.weekly-detail.previous.XXXXXX") || return 1
                cp "$STATE_DIR/reports/weekly-report.txt.details.json" "$previous_temp" && mv "$previous_temp" "$STATE_DIR/reports/weekly-report.previous.txt.details.json" || return 1
            else rm -f "$STATE_DIR/reports/weekly-report.previous.txt.details.json";fi
        fi
        usr_report_format_file "$input" "$STATE_DIR/reports/weekly-report.txt" || printf 'Report formatting unavailable; original report retained.\n' >&2
        mv "$input" "$STATE_DIR/reports/weekly-report.txt" || return 1
    else rm -f "$input";fi
    if [[ $(jq -r .send "$result") == true ]]; then
        local importance=warning
        if jq -e '.actionable==0 and .coverageWarnings==0' "$result" >/dev/null; then importance=normal; fi
        if [[ ! -x "$NOTIFY_BIN" ]] || ! USR_REPORT_FILE="$STATE_DIR/reports/weekly-report.txt" stack_report_notify timeout 30 "$NOTIFY_BIN" -i "$importance" -s 'Media Stack Weekly Review' -d "Weekly review: $(jq -r .actionable "$result") action group(s); $(jq -r .progressGroups "$result") in progress" -m "$(jq -r .body "$result")"; then
            rm -f "$result" "$saved"; usr_ops_log_line ERROR notification 'Notification delivery failed; exact report retained for retry; delivery deadline unchanged' >&2; return 1
        fi
        usr_ops_log_line INFO notification 'Completed weekly notification delivery'
    fi
    jq .state "$result" >"$saved" && mv -f "$saved" "$report_state" || { rm -f "$result" "$saved"; return 1; }
    local dynamic_next="$STATE_DIR/receipts/.dynamic-policy.$$"
    if jq -e '.dynamicPolicy.schema==1' "$report_state" >/dev/null;then
        jq '.dynamicPolicy' "$report_state" >"$dynamic_next" && mv "$dynamic_next" "$STATE_DIR/receipts/dynamic-policy.json" || return 1
    fi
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

# SECTION: Run orchestration
# Honour maintenance, collect evidence and deliver the eligible weekly report.
main() {
    if [[ ${1:-} == --version ]]; then printf 'media_stack_report.sh %s\n' "$SCRIPT_VERSION"; return; fi
    if [[ ${1:-} == --help ]]; then
        printf 'Usage: bash script [--version|--weekly-report|--report-preview]\nNormal and --weekly-report runs check the weekly reporting deadline. MetaFusion owns metadata/artwork maintenance; this script reads operational evidence only. --weekly-report checks the weekly deadline only; no YAML edits. --report-preview prints the current review without email, state updates or YAML edits. Native MetaFusion compact summary counts and latest-run changes join watchdog Kometa, Recyclarr and ImageMaid catalogues, media-health lifecycle state, integrity coverage and full-scope cleanup receipts; no second log scan or media scan. Similar issues are grouped with counts and examples; cleanup totals cover observed production receipts only. Plex DB maintenance, media/vault backup proof, restore samples and verified/pending media Docker updates are included from local receipts. Up-to-date apps are omitted; prolonged candidates default to 48 hours. No ISS wake, API mutation, library scan, update, database maintenance or restore is triggered. Bounded native GETs collect the request/import/subtitle/Plex pipeline. Latest-run resolved counts are not weekly recovery totals and do not generate all-clear mail. Only two weekly reports are retained. Read-only native schedules and recent completed runtimes identify potential overlaps; this report never changes Docker, application or cron schedules. This is the only weekly notification owner. Producers retain new/changed incident and verified-action alerts; passive MetaFusion provider waits and routine healthy detail do not require review. Healthy unchanged weeks are silent. Missing/stale exports are reported as unverified. Review defaults to Sunday 11:55 Asia/Singapore, first available invocation afterward.\n'; return
    fi
    case "${1:-}" in ''|--weekly-report|--report-preview) ;; *) return 2;; esac
    umask 077
    mountpoint -q /mnt/vault || return 1
    usr_ops_storage_prepare "$STATE_DIR" || return 1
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

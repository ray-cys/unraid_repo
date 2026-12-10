# shellcheck shell=bash
# Shared read-only path discovery. Embedded in standalone User Scripts.
# No filesystem-wide search, application configuration write or shell evaluation.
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

pd_translate() {
    # Recorded root/mount translation is read-only and does not stat media disks.
    local json="$1" native="$2"
    [[ "$native" == /* && "$native" != *'/../'* && "$native" != */.. && "$native" != *$'\n'* ]] || return 1
    jq -er --arg path "${native%/}" '
      [.roots[]|select(.native as $r|$path==$r or ($path|startswith($r+"/")))]|sort_by(.native|length)|last as $m|select($m!=null)|$m.host+($path|ltrimstr($m.native))' <<<"$json"
}

pd_arr() {
    local app="$1" container="$2" base="$3" key="$4" work record folders result url
    work=$(mktemp -d /tmp/arr-paths.XXXXXX) || return 1
    record="$work/contract.json";folders="$work/roots.json"
    if ! arr_contract_cached "$app" "$base" "$key" "$work" "$record" ||
       ! url=$(arr_contract_url "$app" "$(jq -r .root "$record")" /api/v3/rootfolder) ||
       ! arr_contract_get "$url" "$key" "$folders" ||
       ! jq -e 'type=="array" and length>0 and all(.[];(.path|type)=="string" and (.id|type)=="number")' "$folders" >/dev/null;then
        rm -rf "$work";printf '{"schema":1,"error":"Complete native Arr library-root inventory unavailable"}\n';return 1
    fi
    result=$(pd_query arr "$container" "$(cat "$folders")");local rc=$?
    rm -rf "$work";printf '%s\n' "$result";return "$rc"
}

pd_backup_artifact_valid() {
    local root="$1" artifact="$2" kind="$3" expected
    [[ "$root" == /*/* && "$artifact" == "$root/"* && "$artifact" != *'/../'* && "$artifact" != */.. && ! -L "$root" && ! -L "$artifact" && $(realpath -m "$root") == "$root" && $(realpath -m "$artifact") == "$artifact" ]] || return 1
    case "$root" in /mnt/user|/mnt/cache|/mnt/vault|/boot|/tmp|/mnt) return 1;;esac
    if [[ "$root" == /mnt/* ]];then
        local actual_mount
        actual_mount=$(findmnt -rn -T "$root" -o TARGET) || return 1
        [[ "$actual_mount" == /mnt/* && ( "$root" == "$actual_mount" || "$root" == "$actual_mount/"* ) ]] || return 1
    fi
    if [[ "$kind" == appdata ]];then
        [[ -f "$artifact/backup_manifest.tsv" && -f "$artifact/backup_manifest.tsv.sha256" && ! -L "$artifact/backup_manifest.tsv" && ! -L "$artifact/backup_manifest.tsv.sha256" ]] &&
        grep -Eq '^[a-fA-F0-9]{64}  backup_manifest.tsv$' "$artifact/backup_manifest.tsv.sha256" &&
        (cd "$artifact" && sha256sum -c --status backup_manifest.tsv.sha256)
    elif [[ "$kind" == boot ]];then
        [[ -f "$artifact" && -f "$artifact.sha256" && ! -L "$artifact.sha256" ]] || return 1
        expected=$(awk 'NR==1 {sub(/^[a-fA-F0-9]+  /,"");print}' "$artifact.sha256")
        [[ "$expected" == "${artifact##*/}" ]] && grep -Eq '^[a-fA-F0-9]{64}  [^/]+$' "$artifact.sha256"
    else return 1;fi
}

pd_backup_root() {
    local role="$1" override="${2:-}" file="${PATH_DISCOVERY_REGISTRY:-${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}/producer-paths.json}" record root artifact kind
    if [[ -n "$override" ]];then printf '%s\n' "$override";return 0;fi
    [[ -f "$file" && ! -L "$file" ]] || { printf 'Verified backup path registry unavailable: %s\n' "$file" >&2;return 1; }
    record=$(jq -ec --arg role "$role" 'select(.schema==1)|.producers[$role]|select(.verified==true and (.root|type)=="string" and (.artifact|type)=="string" and (.kind|IN("appdata","boot")))' "$file") || { printf '%s: producer discovery record missing or invalid\n' "$role" >&2;return 1; }
    root=$(jq -r .root <<<"$record");artifact=$(jq -r .artifact <<<"$record");kind=$(jq -r .kind <<<"$record")
    case "$role:$kind" in backup_cache_appdata:appdata|backup_boot_disk:boot) ;;*) return 1;;esac
    # Retention can remove the previously recorded generation while a newly
    # completed generation is already published in the producer request. Use
    # that exact manifest identity within the enrolled root; never scan guesses.
    if [[ "$kind" == appdata ]];then
        local request="${ISS_REQUEST_FILE:-${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}/iss-backup-request.json}" candidate digest
        if [[ -f "$request" && ! -L "$request" ]];then
            candidate=$(jq -er 'select(.schema==1 and (.completedAt|type)=="number" and .completedAt>0 and (.manifestSha256|type)=="string" and (.manifestSha256|test("^[a-f0-9]{64}$")))|.generation|select(type=="string")' "$request" 2>/dev/null) || candidate=''
            if [[ "$candidate" == "$root"/backup_* && "${candidate##*/}" =~ ^backup_[0-9]{8}_[0-9]{6}$ && $(realpath -e "$candidate" 2>/dev/null) == "$candidate" ]] &&
               pd_backup_artifact_valid "$root" "$candidate" appdata;then
                digest=$(jq -r .manifestSha256 "$request")
                [[ $(sha256sum "$candidate/backup_manifest.tsv"|awk '{print $1}') != "$digest" ]] || artifact="$candidate"
            fi
        fi
    fi
    # Only compact producer evidence is verified, never the archive payload.
    pd_backup_artifact_valid "$root" "$artifact" "$kind" || { printf '%s: recorded backup artifact unavailable or its manifest/checksum is invalid: %s\n' "$role" "$artifact" >&2;return 1; }
    printf '%s\n' "$root"
}

pd_publish_backup() {
    local role="$1" root="$2" artifact="$3" kind="$4" file="${PATH_DISCOVERY_REGISTRY:-${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}/producer-paths.json}" fd next
    # Fixture/repository runs must never publish production discovery evidence.
    if [[ -z "${PATH_DISCOVERY_REGISTRY:-}" ]];then case "$0" in /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) ;;*) return 0;;esac;fi
    [[ ! -L "$file" ]] && pd_backup_artifact_valid "$root" "$artifact" "$kind" || return 1
    mkdir -p "${file%/*}" || return 1
    exec {fd}>"${file}.lock";flock -w 5 "$fd" || { exec {fd}>&-;return 1; }
    next=$(mktemp "${file%/*}/.producer-paths.XXXXXX") || { exec {fd}>&-;return 1; }
    if [[ -f "$file" ]];then jq -e '.schema==1 and (.producers|type)=="object"' "$file" >/dev/null && cp "$file" "$next" || { rm -f "$next";exec {fd}>&-;return 1; };else printf '{"schema":1,"producers":{}}' >"$next";fi
    jq --arg role "$role" --arg root "$root" --arg artifact "$artifact" --arg kind "$kind" --argjson now "$(date +%s)" '.producers[$role]={root:$root,artifact:$artifact,kind:$kind,verified:true,observedAt:$now}' "$next" >"$next.new" && chmod 600 "$next.new" && mv "$next.new" "$file"
    local rc=$?;rm -f "$next" "$next.new";exec {fd}>&-;return "$rc"
}

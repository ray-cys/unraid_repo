# Normalize producer evidence for the common view; never grants action authority.
ow_normalize() {
    php -d auto_prepend_file= -d auto_append_file= /dev/stdin "$1" "$2" "$3" <<'OW_NORMALIZE'
<?php
[$role,$file,$now]=array_slice($argv,1);$now=(int)$now;
function owTime($v,$now){return is_numeric($v)&&$v>0&&$v<=$now+60?(int)$v:0;}
$v=[];if(is_file($file)&&!is_link($file)&&filesize($file)<=8388608){$x=json_decode(file_get_contents($file),true);if(is_array($x))$v=$x;}
if(isset($v['name'])&&$v['name']!==$role)$v=[];
$status=strtoupper((string)($v['status']??'UNKNOWN'));if($status==='COMPLETE')$status='COMPLETED';
$scope='producer_check';$progress=0;$pending=in_array($status,['DEFERRED','BLOCKED','PENDING'],true);$copy=0;$sample=0;
if($role==='host_health_monitor'){$scope='host_collection';$progress=owTime($v['lastCompleteEpoch']??0,$now);}
elseif($role==='media_integrity_audit'){$scope='decode_progress';$progress=owTime($v['lastDecodeProgressAt']??0,$now);}
elseif(in_array($role,['backup_media_remote','backup_vault_remote'])){
 $scope='verified_copy';$expected=$role==='backup_media_remote'?'rsync_transfer_verified':'sha256_verified';
 if(($v['copy']??'')==='OK'&&($v['verification']??'')===$expected)$copy=$progress=owTime($v['epoch']??0,$now);
 $r=$role==='backup_media_remote'?($v['mediaRestore']['status']??'UNKNOWN'):($v['restoreDrill']??'UNKNOWN');
 $pending=$pending||($copy&&in_array(strtoupper($r),['UNVERIFIED','FAILED','PENDING','NOT_STARTED']));
 if(strtoupper($r)==='OK')$sample=owTime($v['mediaRestore']['epoch']??$v['restoreDrillEpoch']??0,$now);
}elseif($role==='host_startup_audit'){$scope='boot_readiness';if(in_array($status,['READY','ATTENTION','INCOMPLETE']))$progress=owTime($v['finishedAt']??$v['epoch']??0,$now);}
elseif(!in_array($status,['FAILED','DEFERRED','RUNNING','STARTING','BLOCKED','UNKNOWN'])){
 foreach(['lastCompleteEpoch','finishedEpoch','completedAt','observedAt','epoch'] as $key){$progress=owTime($v[$key]??0,$now);if($progress)break;}
}
if($role==='media_cleanup'&&($v['dryRun']??true)===false&&in_array($v['mode']??'', ['all','--execute'])){
 foreach($v['modules']??[] as $module){$metrics=$module['metrics']??[];foreach(array_merge([$metrics],$metrics['applications']??[]) as $m)foreach(['retired','sidecarsQuarantined','foldersRemoved','quarantined','purgedBytes','episodeActions','seasonActions','seriesActions'] as $k)if(is_numeric($m[$k]??null)&&$m[$k]>0)$progress=max($progress,owTime($v['epoch']??0,$now));}
}
$reason=(string)($v['blocker']??$v['summary']??$v['reason']??'No detailed producer outcome');
$reason=preg_replace('/(api[_-]?key|token|password)=([^\s&;]+)/i','$1=redacted',$reason);$reason=substr(str_replace(["\r","\n"],' ',$reason),0,1200);
$def=$v['deferral']??null;
$eligible=$role!=='system_update_coordinator'&&is_array($def)&&($def['schema']??0)===1&&($def['eligible']??false)===true&&in_array($def['code']??'', ['RUNTIME_BUDGET','READ_BUDGET','WRITE_BUDGET','ACTION_LIMIT'],true);
$attempt=owTime($v['lastRealScanAt']??$v['epoch']??0,$now);
echo json_encode(['attemptAt'=>$attempt,'deferralCode'=>is_array($def)?($def['code']??'UNKNOWN'):'UNKNOWN','eligibleOpportunityVerified'=>(bool)$eligible,'schema'=>1,'role'=>$role,'status'=>$status,'progress'=>$progress,'scope'=>$scope,'pending'=>(bool)$pending,'blocker'=>$reason,'copyAt'=>$copy,'sampleAt'=>$sample],JSON_UNESCAPED_SLASHES|JSON_INVALID_UTF8_SUBSTITUTE);
OW_NORMALIZE
}
ow_pending_fields() {
    local previous="$1" name="$2" now="$3" progress="$4" due="$5" pending="$6" status="$7"
    [[ "${8:-true}" == true ]] || due=0
    jq -nc --slurpfile previous "$previous" --arg name "$name" --argjson now "$now" --argjson progress "$progress" --argjson due "$due" --argjson pending "$pending" --arg status "$status" '
      ([$previous[0].work[]?|select(.name==$name)][0]//{}) as $p |
      (if $pending then (if $progress>($p.lastUsefulProgressAt // 0) then $now else ($p.blockedSince // $now) end) else 0 end) as $since |
      (if $pending and $p.pending==true and $p.producerStatus==$status and $progress<=($p.lastUsefulProgressAt // 0) then ($p.lastCountedOpportunity // 0) else $due end) as $last |
      (if $pending and $p.pending==true and $p.producerStatus==$status and $progress<=($p.lastUsefulProgressAt // 0) then ($p.missedEligibleOpportunities // 0)+(if $due>$last and $due>$since then 1 else 0 end) else 0 end) as $missed |
      {pending:$pending,blockedSince:(if $pending then (if $since>0 then $since else $now end) else 0 end),lastCountedOpportunity:(if $pending then [$last,$due]|max else 0 end),missedEligibleOpportunities:$missed,
       nextStep:(if $pending and $missed>=2 then "Review repeated eligible deferral; original safety guards remain enforced" elif $pending then "Waiting for the owning script next eligible scheduled pass" else "No pending workflow inferred" end)} | if $status=="UNKNOWN" then .pending=($p.pending//false)|.blockedSince=($p.blockedSince//0)|.lastCountedOpportunity=($p.lastCountedOpportunity//0)|.missedEligibleOpportunities=($p.missedEligibleOpportunities//0)|.sourceUnverified=true|.nextStep="Producer result unavailable; prior work tracking retained for review" else . end'
}
# Purge only named derived files, after confirmed absence and a 30-day hold.
# Installed-but-disabled scripts may still be delegated consumers: retain them.
ow_retire_derived() {
    php -d auto_prepend_file= -d auto_append_file= /dev/stdin "${AUDIT_CATALOG_FILE:-}" "${STATUS_DIR}/deployments.json" "${OW_SCRIPT_DATA_ROOT:-/mnt/vault/cloud/logs/script}" "$STATE_DIR/receipts/disposable-retirement.json" "$NOW" <<'OW_RETIRE'
<?php
function orRead($f){if(!is_file($f)||is_link($f)||filesize($f)>8388608)return [];return json_decode(file_get_contents($f),true)?:[];}
[$catalog,$registry,$root,$ledger,$now]=array_slice($argv,1);$now=(int)$now;$c=orRead($catalog);$r=orRead($registry);$old=orRead($ledger);$tracked=[];$removed=[];
if(($c['valid']??false)!==true||!is_array($c['installed']??null)||!is_array($r['scripts']??null)||is_link($root)||is_link($ledger))exit(1);
foreach(array_slice(array_keys($r['scripts']),0,256) as $name){
 if(!preg_match('/^[a-z][a-z0-9_]*$/D',$name)||in_array($name,$c['installed'],true))continue;
 $prior=$old['scripts'][$name]??[];$first=$prior['firstAbsentAt']??$now;$count=($prior['observations']??0)+(($old['observedAt']??0)<$now?1:0);
 $tracked[$name]=['firstAbsentAt'=>$first,'observations'=>$count];if($count<2||$first>$now-2592000)continue;
 $base=$root.'/'.$name;if(is_link($base)||realpath($base)!==$base)continue;
 // Never discard a journal to make an absent operation look complete.
 $journals=array_merge(glob($base.'/state/*recovery*.json')?:[],glob($base.'/state/*pending*operation*.json')?:[],glob($base.'/state/*active*operation*.json')?:[]);if($journals)continue;
 foreach(['state/dynamic-timing.json','state/discovery-cache.json','reports/latest-report.txt','reports/weekly-report.previous.txt','receipts/dynamic-policy.json'] as $relative){
  $f=$base.'/'.$relative;$st=@lstat($f);if(!$st||!is_file($f)||is_link($f)||$st['nlink']!==1||realpath($f)!==$f||is_link(dirname($f)))continue;
  if(unlink($f))$removed[]=$name.'/'.$relative;
 }
}
// Removed container identities retire only disposable timing keys. A failed
// or changing native inventory retains every key; recovery journals are untouched.
$names=[];$complete=true;
for($pass=0;$pass<2;$pass++){
 $proc=proc_open(['timeout','8','docker','container','ls','-a','--format','{{.Names}}'],[0=>['pipe','r'],1=>['pipe','w'],2=>['file','/dev/null','w']],$pipes);
 if(!is_resource($proc)){$complete=false;break;}fclose($pipes[0]);$out=stream_get_contents($pipes[1],65537);fclose($pipes[1]);$rc=proc_close($proc);
 $current=array_values(array_filter(explode("\n",trim($out))));sort($current);
 if($rc||strlen($out)>65536||count($current)>256||($pass&&$current!==$names)){$complete=false;break;}$names=$current;
}
if($complete){
 $retired=orRead($root.'/system_update_coordinator/state/state.json')['retired']??[];$drop=[];
 foreach($retired as $row)if(($row['kind']??'')==='docker'&&($row['missingScans']??0)>=2&&($row['retiredAt']??$now)<=$now-2592000&&!in_array($row['name']??'', $names,true)&&preg_match('/^[A-Za-z0-9_.-]+$/D',$row['name']??''))foreach(['startup/','job/','probe/'] as $prefix)$drop[]=$prefix.$row['name'];
 $file=$root.'/docker_service_watchdog/state/dynamic-timing.json';$v=orRead($file);$lockPath=$file.'.lock';
 if($drop&&($v['schema']??0)===1&&is_array($v['samples']??null)&&!is_link($file)&&!is_link(dirname($file))&&!is_link($lockPath)){
  $lock=fopen($lockPath,'c');if($lock&&flock($lock,LOCK_EX|LOCK_NB)){
   $v=orRead($file);if(($v['schema']??0)===1&&is_array($v['samples']??null)){foreach($drop as $key)if(array_key_exists($key,$v['samples']??[])){unset($v['samples'][$key]);$removed[]='docker_service_watchdog/timing/'.$key;}
   $v['samples']=(object)$v['samples'];$tmp=tempnam(dirname($file),'.timing-retire-');if($tmp!==false){chmod($tmp,0600);if(file_put_contents($tmp,json_encode($v,JSON_THROW_ON_ERROR))!==false)rename($tmp,$file);if(is_file($tmp))unlink($tmp);}}flock($lock,LOCK_UN);fclose($lock);
  }
 }
}
$next=['schema'=>1,'observedAt'=>$now,'scripts'=>$tracked,'removedThisRun'=>$removed,'scope'=>'Derived allowlist only; journals, payloads, backups, configuration and current reports retained'];
$tmp=tempnam(dirname($ledger),'.retired-');if($tmp===false)exit(1);chmod($tmp,0600);if(file_put_contents($tmp,json_encode($next,JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR))===false||!rename($tmp,$ledger)){@unlink($tmp);exit(1);}echo count($removed)." obsolete derived file(s) retired; protected records retained\n";
OW_RETIRE
}

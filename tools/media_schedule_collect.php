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
  if(!preg_match('/^(media_[a-z_]+|backup_cache_appdata)$/D',$name)||$path!==$scriptRoot.'/'.$name.'/script'||!is_file($path)||is_link($path)||($row['frequency']??'')==='disabled')continue;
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

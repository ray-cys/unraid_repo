<?php
// Presentation only. Original event IDs remain the delivery acknowledgements.
declare(strict_types=1);
date_default_timezone_set('Asia/Singapore');
function text($v,int $limit=800):string {
 $s=is_scalar($v)?(string)$v:'';$s=preg_replace('/[\x00-\x08\x0b-\x1f\x7f]/','',$s);
 $s=preg_replace('/(https?:\/\/[^\s?#]+)[?#][^\s]+/i','$1?[REDACTED]',$s);
 $s=preg_replace('/(api[_-]?key|token|password|secret|authorization)\s*[=:]\s*[^\s,;]+/i','$1=[REDACTED]',$s);
 if(strlen($s)<=$limit)return $s;$short=substr($s,0,$limit);while($short!==''&&!preg_match('//u',$short))$short=substr($short,0,-1);return $short.' [details retained]';
}
function when($at):string {return is_numeric($at)&&(int)$at>0?date('d M H:i',(int)$at).' SGT':'not scheduled';}
// Classification is presentation only; image digest/configuration/readiness
// remain mandatory installation proof. Old journals without evidence stay unknown.
function applicationVersion(array $e):?string {
 $v=$e['applicationVersion']??(($e['versionSource']??'')==='native-api'?($e['version']??null):null);
 return is_string($v)&&preg_match('/^[A-Za-z0-9][A-Za-z0-9._+~-]{0,127}$/',$v)?preg_replace('/^v(?=[0-9])/','',$v):null;
}
function updateVersionLines(array $j):array {
 if(($j['kind']??'')==='plugin')return ['Version: '.text($j['previous']??'unknown',150).' -> '.text($j['candidate']??'unknown',150)];
 $before=$j['versionBefore']??[];$after=$j['versionAfter']??[];$a=applicationVersion($before);$b=applicationVersion($after);
 if($a!==null&&$b!==null&&$a!==$b)$lines=['Application version: '.$a.' -> '.$b];
 elseif($a!==null&&$b!==null&&isset($j['previous'],$j['candidate'])&&$j['previous']!==$j['candidate'])$lines=['Image rebuild; application version unchanged: '.$b];
 else $lines=['Image updated; application version comparison unavailable.'];
 if(isset($before['imageVersion'])||isset($after['imageVersion']))$lines[]='Image build: '.text($before['imageVersion']??'unavailable',150).' -> '.text($after['imageVersion']??'unavailable',150);
 if(($before['applicationVersionSource']??'')==='linuxserver-image-label'||($after['applicationVersionSource']??'')==='linuxserver-image-label')$lines[]='Application version source includes publisher image labels.';
 return $lines;
}
try {
 $input=json_decode(file_get_contents($argv[1]),true,512,JSON_THROW_ON_ERROR);
 $state=$input['state'];$policy=$input['policy'];$now=(int)$input['now'];$start=strtotime(date('Y-m-d 00:00:00',$now));
 $events=$input['events']??[];$mode=$argv[2];$items=$state['items']??[];$jobs=$state['jobs']??[];$retired=$state['retired']??[];
 $byItem=[];foreach($jobs as $id=>$job){$job['id']=$id;$key=$job['item']??(($job['kind']??'docker').':'.($job['name']??''));$byItem[$key][]=$job;}
 foreach($byItem as &$list)usort($list,fn($a,$b)=>($b['startedAt']??0)<=>($a['startedAt']??0));unset($list);
 $linked=[];$extra=[];
 foreach($events as $event){
  $key=$event['entityKey']??null;$job=$jobs[$event['jobId']??'']??null;
  if($key===null&&$job!==null)$key=$job['item']??($job['kind'].':'.$job['name']);
  if($key===null)foreach(array_unique(array_merge(array_keys($items),array_keys($byItem),array_keys($retired))) as $candidate){
   [$kind,$name]=array_pad(explode(':',$candidate,2),2,'');$detail=$event['detail']??'';
   if($name!==''&&(str_starts_with($detail,$name.':')||str_starts_with($detail,$kind.'/'.$name.':')||($event['eventKey']??'')==='retired-update:'.$candidate)){$key=$candidate;break;}
  }
  if($key!==null)$linked[$key][]=$event;else $extra[]=$event;
 }
 $keys=array_keys($linked);
 if($mode==='daily'||$mode==='preview'){
  foreach($items as $key=>$i)if(($i['available']??false)||($i['checkStatus']??'')!=='VERIFIED'||($i['missingScans']??0)>0)$keys[]=$key;
  foreach($byItem as $key=>$list)foreach($list as $job)if(in_array($job['status'],['INTENT','VERIFYING','ATTENTION'],true)||($job['status']==='COMPLETED'&&($job['verifiedAt']??0)>=$start)){$keys[]=$key;break;}
 }
 $groups=[];
 foreach(array_unique($keys) as $key){
  [$kind,$name]=array_pad(explode(':',$key,2),2,'');$i=$items[$key]??null;$list=$byItem[$key]??[];$source=$linked[$key]??[];
  $active=array_values(array_filter($list,fn($j)=>in_array($j['status'],['ATTENTION','INTENT','VERIFYING'],true)));
  usort($active,fn($a,$b)=>(($a['status']==='ATTENTION'?0:1)<=>($b['status']==='ATTENTION'?0:1))?:($b['startedAt']??0)<=>($a['startedAt']??0));
  $done=null;foreach($list as $j)if($j['status']==='COMPLETED'){$done=$j;break;}
  $category='other';$lines=[];$next=null;$importance='normal';$linkedJob=false;
  foreach($source as $e)if(isset($e['jobId'])&&isset($jobs[$e['jobId']]))$linkedJob=true;
  if($active){
   $j=$active[0];
   if($j['status']==='ATTENTION'){
    $category='attention';$gate=$j['lastVerification']['gate']??'';
    if($gate==='image_not_applied'){
     $lines[]='Update not applied; previous container and image remain in place.';
     if(isset($j['versionBefore']['version']))$lines[]='Retained version: '.text($j['versionBefore']['version'],150).'.';
     if(!empty($j['nativeDiagnostic']))$lines[]='Native updater: '.text($j['nativeDiagnostic'],600);
     $lines[]='Next step: Review native update evidence; one controlled retry can be approved only after unchanged image/settings and completed-installer checks.';
    }else{
     $detail=$j['reason']??$j['lastVerification']['detail']??'Installation or verification could not be confirmed.';
     if($gate==='digest_mismatch')$detail='Installed image does not match the approved update; detailed digests are retained in the update evidence.';
     $lines[]='Update outcome needs review: '.text($detail);
     $lines[]='Next step: Review the failed check; automatic replay remains blocked.';
    }
    $importance='warning';
   }
   else{$category='verifying';$lines[]=$j['status']==='INTENT'?'Installation outcome has not yet been confirmed.':(($j['verifiedScans']??0)>0?'Update applied; waiting for the second successful verification check.':'Startup/image/configuration verification is still in progress.');$lines[]='Next step: Automatic verification will continue; no action currently required.';}
   if(count($active)>1)$lines[]='Additional unresolved update jobs: '.(count($active)-1).'; details retained in the journal.';
  }elseif($i!==null&&(($i['available']??false)||($i['checkStatus']??'')!=='VERIFIED'||($i['missingScans']??0)>0)){
   // A new candidate can coexist with an earlier verified update of this app.
   $category='waiting';$reasons=[];
   if(($i['missingScans']??0)>0)$reasons[]='Waiting for complete inventory confirmation.';
   elseif(($i['checkStatus']??'')!=='VERIFIED'){
    $reasons[]=$i['checkStatus']==='PINNED_OR_UNMANAGED'?'Image is pinned/unmanaged; automatic updates are unavailable.':'Update check unavailable; scheduled retries continue.';
    if(($i['checkFailures']??0)>=3){$category='attention';$importance='warning';}
   }elseif($name==='unRAIDServer.plg'){$reasons[]='Unraid OS update is available; installation requires your decision.';$category='attention';$importance='warning';}
   else{
    $approval=($kind==='docker'?($policy['docker'][$name]??[]):($policy['plugins'][$name]??[]));
    if(($approval['allow']??false)!==true||($approval['identity']??null)!==($i['identity']??null)){$reasons[]='Update approval is required for this installed identity.';$category='attention';$importance='warning';}
    elseif(($policy['enabled']??false)!==true)$reasons[]='Automatic installation is paused.';
    if(($i['holds']['candidate']??null)===($i['candidate']??null)){
     $holds=$i['holds']['reasons']??[];
     // Keep the actionable hold; the shared next-check time explains the window.
     $specific=array_values(array_filter($holds,fn($r)=>($r['code']??'')!=='window'));
     foreach($specific?:$holds as $hold){
      $reason=preg_replace('/; evidence checked.*$/','',text($hold['reason']??'',600));
      if(($hold['code']??'')==='window')$reason='Outside the installation window.';
      elseif(($hold['code']??'')==='candidate-age')$reason='Candidate stability hold; earliest eligibility: '.when(($i['candidateSeenAt']??$now)+3600*($approval['candidateHoldHours']??$policy['limits']['candidateHoldHours']??24)).'.';
      elseif(preg_match('/^(\d+) transcoding session/',$reason,$m))$reason='Active transcoding ('.$m[1].' session'.($m[1]==='1'?'':'s').').';
      if($reason!=='')$reasons[]=$reason;
     }
     $next=$i['holds']['nextAttemptAt']??null;
    }
    if(!$reasons){
     $hours=$approval['candidateHoldHours']??$policy['limits']['candidateHoldHours']??24;$seen=$i['candidateSeenAt']??$now;
     if($now-$seen<$hours*3600)$reasons[]='Candidate stability hold: '.max(0,(int)floor(($now-$seen)/3600)).'/'.$hours.'h.';
     elseif(isset($i['decision']['reason']))$reasons[]=text($i['decision']['reason'],600);
     else $reasons[]='Queued for the next eligible installation slot.';
    }
   }
   foreach(array_unique($reasons) as $reason)$lines[]=$reason;
   if($done&&($done['verifiedAt']??0)>=$start)$lines[]='Earlier update verified at '.when($done['verifiedAt']).'; another candidate remains waiting.';
   $lines[]=$category==='attention'?'Next step: Review the stated check or OS update; scheduled checks continue.':'Next step: Automatic retry; no action currently required.';
  }elseif($done&&(($done['verifiedAt']??0)>=$start||$linkedJob)){
   $category='updated';$lines[]='Update verified at '.when($done['verifiedAt']).'.';
   foreach(updateVersionLines($done+['kind'=>$kind]) as $line)$lines[]=$line;
   if(array_filter($source,fn($e)=>($e['importance']??'normal')!=='normal'||str_starts_with($e['eventKey']??'','recovered:')))$lines[]='The earlier verification warning is resolved.';
  }elseif(isset($retired[$key])||array_filter($source,fn($e)=>str_starts_with($e['eventKey']??'','retired-update:'))){$category='inventory';$lines[]='Removed from update tracking after confirmed removal.';}
  else{
   // Unknown administrative events retain all paginated detail, not a guessed outcome.
   foreach($source as $e)$extra[]=$e;continue;
  }
  // A verified job cannot resolve an unrelated configuration/check warning.
  $unboundAlerts=array_values(array_filter($source,fn($e)=>($e['importance']??'normal')!=='normal'&&!isset($jobs[$e['jobId']??''])));
  if($unboundAlerts&&$category!=='inventory'){
   $category='attention';$importance='warning';$notices=[];
   foreach($unboundAlerts as $e)$notices[text($e['subject']??'Recorded warning',150).' — '.text($e['detail']??'',600)]=true;
   foreach(array_slice(array_keys($notices),0,4) as $notice)$lines[]='Recorded warning: '.$notice;
   if(count($notices)>4)$lines[]=(count($notices)-4).' additional warning(s) retained in the technical report.';
   $lines[]='Next step: Review these recorded warnings; a completed update does not resolve an unrelated finding.';
  }
  if($category==='attention'&&array_filter($source,fn($e)=>($e['importance']??'')==='alert'))$importance='alert';
  $groups[]=['key'=>$key,'name'=>$name,'kind'=>$kind,'category'=>$category,'lines'=>$lines,'next'=>$next,'importance'=>$importance,'ids'=>array_column($source,'id')];
 }
 foreach($extra as $e)$groups[]=['key'=>'event:'.$e['id'],'name'=>text($e['subject']??'Coordinator notice',250),'kind'=>'notice','category'=>($e['importance']??'normal')==='normal'?'other':'attention','lines'=>explode("\n",text($e['detail']??'',1000000)),'next'=>null,'importance'=>$e['importance']??'normal','ids'=>[$e['id']]];
 $rank=['attention'=>0,'verifying'=>1,'updated'=>2,'waiting'=>3,'inventory'=>4,'other'=>5];
 usort($groups,fn($a,$b)=>($rank[$a['category']]<=>$rank[$b['category']])?:strcmp($a['key'],$b['key']));
 if($mode==='daily'){echo json_encode($groups,JSON_THROW_ON_ERROR|JSON_UNESCAPED_SLASHES);exit;}
 $selected=[];$used=2000;
 foreach($groups as $g){$bytes=strlen($g['name'].implode("\n",$g['lines']))+150;if($mode!=='delivery'||$used+$bytes<=18000){$selected[]=$g;$used+=$bytes;}}
 $counts=array_fill_keys(array_keys($rank),0);$ids=[];$importance='normal';$times=[];
 foreach($selected as $g){$counts[$g['category']]++;$ids=array_merge($ids,$g['ids']);if($g['importance']==='alert')$importance='alert';elseif($g['importance']==='warning'&&$importance!=='alert')$importance='warning';if(is_numeric($g['next'])&&$g['next']>$now)$times[]=(int)$g['next'];}
 $parts=[];
 foreach(['attention'=>'need attention','verifying'=>'being verified','updated'=>'verified','waiting'=>'waiting'] as $key=>$label)if($counts[$key])$parts[]=$counts[$key].' '.($key==='attention'&&$counts[$key]===1?'needs attention':$label);
 $summary=$parts?'Updates: '.implode(', ',$parts):($counts['inventory']?'Update tracking: '.$counts['inventory'].' removed from tracking':($counts['other']?'Coordinator: '.$counts['other'].' notice'.($counts['other']===1?'':'s'):'System updates: no reportable changes'));
 $lines=['SYSTEM UPDATE REPORT — '.date('d M Y H:i',$now).' SGT',$summary];
 $titles=['attention'=>'NEEDS ATTENTION','verifying'=>'VERIFICATION IN PROGRESS','updated'=>'UPDATED SUCCESSFULLY','waiting'=>'WAITING FOR AUTOMATIC RETRY','inventory'=>'INVENTORY CHANGES','other'=>'OTHER NOTICES'];
 foreach($titles as $category=>$title){if(!$counts[$category])continue;$lines[]='';$lines[]=$title;foreach($selected as $g)if($g['category']===$category){$lines[]='- '.$g['name'].($g['kind']==='plugin'?' (plugin)':'');foreach($g['lines'] as $line)if(!in_array($line,['Next step: Automatic verification will continue; no action currently required.','Next step: Automatic retry; no action currently required.'],true))$lines[]='  '.$line;}}
 if($times){$lines[]='';$lines[]='Next scheduled reassessment: '.when(min($times)).'. Eligibility will be checked again.';}
 $lines[]='';$lines[]=$counts['attention']?'Required action: Review the needs-attention entries above. Other work continues automatically.':'Automatic follow-up: waiting updates and verification continue on schedule.';
 $remaining=count($groups)-count($selected);if($remaining)$lines[]=$remaining.' additional application/report item(s) remain queued for the next delivery.';
 echo json_encode(['groups'=>$selected,'ids'=>array_values(array_unique($ids)),'body'=>implode("\n",$lines),'summary'=>$summary,'importance'=>$importance,'remainingGroups'=>$remaining],JSON_THROW_ON_ERROR|JSON_UNESCAPED_SLASHES);
}catch(Throwable $e){fwrite(STDERR,"Update report could not be rendered; original events retained.\n");exit(1);}

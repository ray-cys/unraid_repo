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

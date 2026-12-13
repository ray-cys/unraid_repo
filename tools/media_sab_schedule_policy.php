<?php
// Read-only schedule evidence. No eval, cron installation or application writes.
function msPolicy(string $mode,array $input,int $now,string $zone='Asia/Singapore'):array {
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
 throw new RuntimeException('Monitor accepts SAB post-processing schedule evidence only');
}
if(realpath($_SERVER['SCRIPT_FILENAME']??'')===realpath(__FILE__)||getenv('MEDIA_SCHEDULE_EMBEDDED')==='1'){
 try{$file=$argv[2];if(is_link($file)||!is_file($file)||filesize($file)>1048576)throw new RuntimeException('Schedule input unsafe/oversized');$v=json_decode(file_get_contents($file),true,512,JSON_THROW_ON_ERROR);echo json_encode(msPolicy($argv[1],$v,(int)$argv[3]),JSON_THROW_ON_ERROR),"\n";}
 catch(Throwable $e){echo json_encode(['schema'=>1,'valid'=>false,'reason'=>$e->getMessage()]),"\n";exit(1);}
}

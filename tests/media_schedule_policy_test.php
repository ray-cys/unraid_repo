<?php
require dirname(__DIR__).'/tools/media_schedule_policy.php';
function check($v){if(!$v)throw new Exception('Schedule fixture failed');}
$n=(new DateTimeImmutable('2026-12-10 17:10:00',new DateTimeZone('Asia/Singapore')))->getTimestamp();
$rows=[];for($h=1;$h<24;$h+=2){$rows[]="1 5 $h 1234567 resume_post ";$rows[]="1 35 $h 1234567 pause_post ";}
$p=msPolicy('sab',['schedlines'=>$rows],$n);check($p['maxGapMinutes']===120&&$p['waitMinutes']===180&&$n-$p['lastResumeAt']===300);
$p=msPolicy('sab',['schedlines'=>['0 5 1 1234567 resume_post','1 0 2 1 resume_post']],$n);check($p['maxGapMinutes']===10080);
try{msPolicy('sab',['schedlines'=>['1 35 1 1234567 pause_post']],$n);throw new Exception('Unsafe pause accepted');}catch(RuntimeException $e){}
$p=msPolicy('sab',['schedlines'=>[]],$n);check($p['mode']==='continuous');
$native=['x'=>['script'=>'/boot/config/plugins/user.scripts/scripts/media_stack_report/script','frequency'=>'custom','custom'=>'25 0,4,8,12,16,20 * * *']];
$p=msPolicy('native',$native,$n);check((new DateTimeImmutable('@'.$p['nextDue']))->setTimezone(new DateTimeZone('Asia/Singapore'))->format('N H:i')==='7 12:25'&&$p['runsPerWeek']===42);
$native['x']['custom']='0 7 * * 0,3';$native['x']['script']='/boot/config/plugins/user.scripts/scripts/media_integrity_audit/script';$p=msPolicy('native',$native,$n,'media_integrity_audit');check($p['runsPerWeek']===2);
$native['x']['custom']='$(touch /tmp/unsafe)';try{msPolicy('native',$native,$n,'media_integrity_audit');throw new Exception('Unsafe cron accepted');}catch(RuntimeException $e){}
echo "Native SAB schedule, enabled-day gaps, continuous mode, weekly cron alignment and unsafe-input rejection passed\n";

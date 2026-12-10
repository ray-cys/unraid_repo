<?php
require dirname(__DIR__).'/tools/media_schedule_collect.php';
function check($v){if(!$v)throw new Exception('Schedule collection fixture failed');}
$f=sys_get_temp_dir().'/media-schedule-fixture-'.getmypid();mkdir($f);mkdir($f.'/scripts');mkdir($f.'/scripts/media_cleanup');file_put_contents($f.'/scripts/media_cleanup/script','stub');mkdir($f.'/execution');
file_put_contents($f.'/schedules',json_encode([['script'=>$f.'/scripts/media_cleanup/script','frequency'=>'custom','custom'=>'15 22 * * *'],['script'=>$f.'/scripts/removed/script','frequency'=>'custom','custom'=>'* * * * *']]));
file_put_contents($f.'/execution/media_cleanup.json',json_encode(['schema'=>1,'name'=>'media_cleanup','executionStatus'=>'COMPLETED','lastExitCode'=>0,'startedAt'=>100,'finishedAt'=>200]));
file_put_contents($f.'/watchdog','{}');
function fakeRead($args){
 if(in_array('ps',$args,true))return 'abc';
 if(in_array('inspect',$args,true))return json_encode([['Id'=>'abc','Name'=>'/renamed-kometa','Config'=>['Image'=>'kometateam/kometa:nightly','Env'=>['TZ=Asia/Singapore','KOMETA_TIME=00:30,02:30','API_KEY=private-fixture-do-not-export']]]]);
 throw new Exception('Unexpected command');
}
$r=scCollect(1000,$f.'/scripts',$f.'/schedules',$f.'/watchdog',$f,'fakeRead');
check(count($r['jobs'])===2&&isset($r['jobs']['docker/renamed-kometa']));check(count($r['jobs']['docker/renamed-kometa']['events'])===2);check(!str_contains(json_encode($r),'private-fixture'));
check(count($r['jobs']['script/media_cleanup']['samples'])===1);
unlink($f.'/scripts/media_cleanup/script');$r=scCollect(1000,$f.'/scripts',$f.'/schedules',$f.'/watchdog',$f,'fakeRead');check(count($r['jobs'])===1);
foreach([$f.'/schedules',$f.'/watchdog',$f.'/execution/media_cleanup.json'] as $p)unlink($p);rmdir($f.'/execution');rmdir($f.'/scripts/media_cleanup');rmdir($f.'/scripts');rmdir($f);
echo "Installed/removed script discovery, renamed apps, native clocks, bounded runtime export and credential exclusion passed\n";

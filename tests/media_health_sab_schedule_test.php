<?php
// The health monitor owns SAB batching evidence, not weekly report delivery.
require __DIR__.'/../tools/media_schedule_policy.php';
$source=file_get_contents(__DIR__.'/../user_script/media_health_monitor.sh');
preg_match("/<<'MEDIA_SCHEDULE_PHP'\\n(.*?)\\nMEDIA_SCHEDULE_PHP/s",$source,$m);
if(empty($m[1])||str_contains($m[1],'function msField')||str_contains($m[1],'Weekly deadline')||str_contains($m[1],'nextDue'))throw new RuntimeException('Unused weekly calculator retained');
$dir=sys_get_temp_dir().'/monitor-sab-'.bin2hex(random_bytes(8));mkdir($dir,0700);
try{
 file_put_contents($dir.'/policy.php',$m[1]);
 foreach([['schedlines'=>['1 0 0 1234567 resume_post','1 10 0 1234567 pause_post']],['schedlines'=>[]],['schedlines'=>['1 0 1 1234567 pause_post']]] as $input){
  file_put_contents($dir.'/input.json',json_encode($input));$now=1797120000;
  $p=proc_open([PHP_BINARY,'-d','auto_prepend_file=','-d','auto_append_file=',$dir.'/policy.php','sab',$dir.'/input.json',(string)$now],[1=>['pipe','w'],2=>['pipe','w']],$pipes);
  $actual=json_decode(stream_get_contents($pipes[1]),true);fclose($pipes[1]);fclose($pipes[2]);$rc=proc_close($p);
  try{$expected=msPolicy('sab',$input,$now);if($rc!==0||$actual!==$expected)throw new RuntimeException('SAB projection differs');}
  catch(RuntimeException $e){if($rc!==1||($actual['valid']??null)!==false)throw $e;}
 }
 echo "Monitor SAB batching policy matches canonical source; unused weekly calculator absent\n";
}finally{foreach(glob($dir.'/*') as $f)unlink($f);rmdir($dir);}

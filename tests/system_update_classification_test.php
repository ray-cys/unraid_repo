<?php
// Execute only the presentation reducer with synthetic immutable version evidence.
declare(strict_types=1);
$root=dirname(__DIR__);$file=tempnam(sys_get_temp_dir(),'update-classification.');
try {
 $job=['kind'=>'docker','name'=>'bazarr','item'=>'docker:bazarr','status'=>'COMPLETED','previous'=>'old','candidate'=>'new','startedAt'=>time()-100,'verifiedAt'=>time(),
 'versionBefore'=>['applicationVersion'=>'1.6.2','applicationVersionSource'=>'linuxserver-image-label','imageVersion'=>'v1.6.2-ls374'],
 'versionAfter'=>['applicationVersion'=>'1.6.2','applicationVersionSource'=>'linuxserver-image-label','imageVersion'=>'v1.6.2-ls375']];
 foreach(['rebuild','release','unknown'] as $case){
  if($case==='release')$job['versionAfter']['applicationVersion']='1.6.3';
  if($case==='unknown'){$job['versionBefore']=[];$job['versionAfter']=[];}
  file_put_contents($file,json_encode(['now'=>time(),'state'=>['jobs'=>['test'=>$job]],'policy'=>[],'events'=>[]],JSON_THROW_ON_ERROR));
  exec(escapeshellarg(PHP_BINARY).' '.escapeshellarg($root.'/tools/system_update_report.php').' '.escapeshellarg($file).' preview',$out,$rc);
  if($rc!==0)throw new RuntimeException('Renderer failed');
  $report=json_decode(implode("\n",$out),true,512,JSON_THROW_ON_ERROR);$out=[];$body=$report['body'];
  $expected=['rebuild'=>'Image rebuild; application version unchanged: 1.6.2','release'=>'Application version: 1.6.2 -> 1.6.3','unknown'=>'Image updated; application version comparison unavailable.'][$case];
  if(!str_contains($body,$expected))throw new RuntimeException('Incorrect '.$case.' classification');
 }
 echo "Grouped report classifies publisher rebuilds, application changes and unknown versions correctly\n";
} finally {unlink($file);}

<?php
require __DIR__.'/../tools/media_pipeline_collect.php';
$mpCalls=0;$mpStarted=microtime(true);$calls=0;$cutoff=1700000000;
$fetch=function($a,$path,$q)use(&$calls,$cutoff){
 $calls++;if($q['pageSize']!==1000||$q['page']!==$calls)throw new Exception('Paging differs');
 $rows=[];for($i=0;$i<1000;$i++)$rows[]=['id'=>($calls-1)*1000+$i+1,'date'=>gmdate('c',$cutoff+3000-(($calls-1)*1000+$i)),'eventType'=>'grabbed'];
 return ['page'=>$q['page'],'pageSize'=>1000,'totalRecords'=>50000,'records'=>$rows];
};
$r=mpArrHistory([],'sonarr',$cutoff,$fetch);
if(!$r['complete']||$r['limited']||$calls!==4||count($r['events'])!==3001)throw new Exception('Seven-day cutoff not covered beyond previous 1000-row limit');
$mpStarted=microtime(true)-41;$r=mpArrHistory([],'sonarr',$cutoff,$fetch);
if($r['complete']||!$r['limited']||$r['pages']!==0)throw new Exception('Collection budget not retained');
$mpStarted=microtime(true);
try{mpArrHistory([],'sonarr',$cutoff,fn()=>['page'=>1,'pageSize'=>250,'records'=>[]]);throw new Exception('Contract accepted');}
catch(Exception $e){if($e->getMessage()==='Contract accepted')throw $e;}
echo "History covers high-volume weeks, stops at cutoff, reserves collector budget and rejects pagination drift\n";

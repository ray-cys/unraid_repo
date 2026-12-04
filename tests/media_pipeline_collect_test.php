<?php
// Pure native config/route fixtures; no Docker commands or network calls.
require __DIR__.'/../tools/media_pipeline_collect.php';
function check($ok,$message){if(!$ok)throw new Exception($message);}
$c=['NetworkSettings'=>['Ports'=>['6767/tcp'=>[['HostIp'=>'0.0.0.0','HostPort'=>'8980']]],'Networks'=>['bridge'=>['IPAddress'=>'172.17.0.9']]],'HostConfig'=>['NetworkMode'=>'bridge'],'Config'=>['Env'=>['TZ=Asia/Singapore']]];
$r=mpConnection($c,6767,'/subtitles',false,['X-API-KEY: fixture']);check($r['routes']===['127.0.0.1:8980','172.17.0.9:6767'],'Native published/internal routes');
try{mpConnection($c,0);throw new Exception('Invalid port accepted');}catch(Exception $e){check($e->getMessage()!=='Invalid port accepted','Invalid port rejected');}
$ini=mpIni("[General]\napi_key = \"private-fixture\"\nhttp_port = 8181\n[[nested]]\napi_key = must-not-replace\n[Other]\napi_key = other\n");check($ini['General']['api_key']==='private-fixture'&&$ini['General']['http_port']==='8181','ConfigObj nested section handling');
check(mpSubtitleEpoch('12/04/26 07:00:00',$c)===strtotime('2026-12-04 07:00:00 +0800'),'Subtitle producer timezone');
check(mpSubtitleEpoch('4 hours ago',$c)===0,'Relative subtitle timestamps rejected');
check(mpSubtitleEpoch('12/04/26 07:00:00',['Config'=>['Env'=>[]]])===0,'Unknown timezone not guessed');
$root=sys_get_temp_dir().'/pipeline-config-'.bin2hex(random_bytes(5));mkdir($root);file_put_contents($root.'/settings.json','fixture');$m=['Mounts'=>[['Type'=>'bind','Destination'=>'/app/config','Source'=>$root]]];check(mpConfig($m,'/app/config/settings.json')==='fixture','Config path follows live bind');
symlink($root.'/settings.json',$root.'/link');try{mpConfig($m,'/app/config/link');throw new Exception('Symlink accepted');}catch(Exception $e){check($e->getMessage()!=='Symlink accepted','Symlink configuration rejected');}
unlink($root.'/link');unlink($root.'/settings.json');rmdir($root);
echo "Native bind discovery, port validation, nested INI, producer timestamps and symlink rejection passed\n";

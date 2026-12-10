<?php
require dirname(__DIR__).'/tools/media_dynamic_policy.php';
function check($v){if(!$v)throw new Exception('Dynamic policy fixture failed');}
$c=['Name'=>'/renamed-worker','Id'=>'abc','Config'=>['Image'=>'lscr.io/linuxserver/bazarr:latest','Labels'=>[]],'Mounts'=>[['Type'=>'bind','Source'=>'/mnt/user/media','Destination'=>'/media']]];
check(mdSelect([$c],'bazarr')['Name']==='/renamed-worker');check(mdMap($c,'/media/movies')==='/mnt/user/media/movies');
try{mdSelect([$c,$c],'bazarr');throw new Exception('Ambiguous role selected');}catch(Exception $e){check(str_contains($e->getMessage(),'ambiguous'));}
try{mdSelect([],'bazarr');throw new Exception('Absent role guessed');}catch(Exception $e){check(str_contains($e->getMessage(),'no installed'));}
$c['Config']['Image']='custom/tool:private';$c['Config']['Labels']['unraid.media.role']='bazarr';check(mdSelect([$c],'bazarr')['Id']==='abc');
$r=mdScopeFilter([['host'=>'/mnt/user/media/movies'],['host'=>'/mnt/user/media/movies/subset'],['host'=>'/mnt/user/media/series/hd'],['host'=>'/mnt/user/secure'],['host'=>'/mnt/user/media/bin'],['host'=>'/mnt/user/media/secure'],['host'=>'/mnt/user/media']],'/mnt/user/media',['secure','bin']);check($r['libraries']===['movies','series/hd']);
try{mdScopeFilter([['host'=>'/mnt/user/media/../secure']],'/mnt/user/media',[]);throw new Exception('Traversal accepted');}catch(Exception $e){check(str_contains($e->getMessage(),'Traversal'));}
echo "Role rename/removal/ambiguity, explicit label identity, exact bind mapping and private-root exclusions passed\n";

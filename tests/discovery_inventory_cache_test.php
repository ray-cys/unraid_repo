<?php
// Cache-only fixture writes; native Docker commands below are inspection only.
eval(file_get_contents($argv[1]));$dir=$argv[2];putenv('USER_SCRIPT_DISCOVERY_CACHE_ROOT='.$dir.'/cache');$inspects=0;
$run=function($args)use(&$inspects){if($args[1]==='inspect')$inspects++;$p=proc_open(array_merge(['timeout','10'],$args),[0=>['pipe','r'],1=>['pipe','w'],2=>['file','/dev/null','w']],$pipes);if(!is_resource($p))throw new Exception('Inspection unavailable');fclose($pipes[0]);$s=stream_get_contents($pipes[1]);fclose($pipes[1]);if(proc_close($p))throw new Exception('Inspection failed');return $s;};
$a=udInventory($run);$file=$dir.'/cache/inventory.json';if(!is_file($file))throw new Exception('No bounded native cache published');$before=$inspects;$b=udInventory($run);if($a!==$b||$inspects!==$before)throw new Exception('Fresh native inventory was not reused');
$v=json_decode(file_get_contents($file),true);foreach($v['objects'] as $c)if(isset($c['Config']['Env']))throw new Exception('Credential environment cached');
$v['meta']='invalid';file_put_contents($file,json_encode($v));udInventory($run);if($inspects!==$before+1)throw new Exception('Changed fingerprint was reused');
$poison=json_decode(file_get_contents($file),true);$poison['objects']='invalid';file_put_contents($file,json_encode($poison));$before=$inspects;udInventory($run);if($inspects!==$before+1)throw new Exception('Disposable malformed cache was not rebuilt');
$root=$dir.'/docker';$id=str_repeat('a',64);mkdir($root.'/containers/'.$id,0700,true);foreach(['config.v2.json','hostconfig.json'] as $f)file_put_contents($root.'/containers/'.$id.'/'.$f,'{"a":1}');$m=udMeta([$id],$root);file_put_contents($root.'/containers/'.$id.'/config.v2.json','{"a":2}');if($m===udMeta([$id],$root))throw new Exception('Same-size configuration change not detected');
echo "Bounded credential-free reuse, fresh fingerprint invalidation and same-size configuration changes passed\n";

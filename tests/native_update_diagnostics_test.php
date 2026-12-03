<?php
declare(strict_types=1);
$root=dirname(__DIR__);$dir=sys_get_temp_dir().'/native-capture-'.bin2hex(random_bytes(5));mkdir($dir,0700);
$source=$dir.'/original.php';$target=$dir.'/captured/update_container';$proof=$dir.'/captured/proof.json';
$native= <<<'CODE'
<?php
function publish(...$args){file_put_contents(getenv('PUBLISH_COUNT'),"same publisher\n",FILE_APPEND);}
function write(...$messages){foreach($messages as $message){publish('docker',$message,1,false);}}
write("addLog\0<b>Error: pull request failed; token=private-secret https://registry.test/path?credential=hidden</b>");
write("addLog\0<fieldset><legend>Command execution</legend>docker run -e PASSWORD=super-secret</fieldset>");
write("addLog\0<b>Error: Authorization: Bearer bearer-secret password=\"two secret words\"</b>");
write("addLog\0<b>Status: Downloaded newer image</b>");
CODE;
file_put_contents($source,$native);putenv('PUBLISH_COUNT='.$dir.'/published');
try{
 $cmd=escapeshellarg(PHP_BINARY).' '.escapeshellarg($root.'/tools/native_update_diagnostics.php').' '.escapeshellarg($source).' '.escapeshellarg($target).' '.escapeshellarg($proof);
 exec($cmd,$out,$rc);if($rc!==0)throw new RuntimeException('Capture generation failed');
 exec(escapeshellarg(PHP_BINARY).' '.escapeshellarg($target).' 2>'.escapeshellarg($dir.'/log'),$out,$rc);
 $log=file_get_contents($dir.'/log');
 if($rc!==0||!str_contains($log,'Error: pull request failed')||!str_contains($log,'Status: Downloaded newer image'))throw new RuntimeException('Native messages lost');
 foreach(['private-secret','hidden','super-secret','docker run','PASSWORD','bearer-secret','two secret words','secret words'] as $secret)if(str_contains($log,$secret))throw new RuntimeException('Private command/credential escaped');
 if(count(file($dir.'/published'))!==4)throw new RuntimeException('Normal UI publishing changed');
 $p=json_decode(file_get_contents($proof),true,512,JSON_THROW_ON_ERROR);
 if($p['sourceSha256']!==hash('sha256',$native)||file_get_contents($source)!==$native)throw new RuntimeException('Native helper changed');
 file_put_contents($source,str_replace('function write','function other',$native));exec($cmd.' 2>/dev/null',$out,$rc);
 if($rc===0)throw new RuntimeException('Unknown native interface accepted');
 echo "Native UI evidence captured, credentials/commands excluded, publisher/source preserved and unknown interfaces deferred\n";
}finally{foreach(glob($dir.'/captured/*')?:[] as $p)unlink($p);foreach(glob($dir.'/*')?:[] as $p)if(is_file($p))unlink($p);rmdir($dir.'/captured');rmdir($dir);}

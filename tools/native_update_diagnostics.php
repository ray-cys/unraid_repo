<?php
// Instrument only the UI message writer in a private RAM copy. The installed
// Unraid helper, its publisher and all container/template operations are retained.
declare(strict_types=1);
try {
 [$script,$source,$target,$evidence]=$argv;
 if(!is_file($source)||is_link($source)||filesize($source)>262144||$source===$target)throw new RuntimeException('Unsafe native source');
 $raw=file_get_contents($source);
 if(preg_match('/__FILE__|__DIR__|\bchdir\s*\(/',$raw))throw new RuntimeException('Relative-path native helper unsupported');
 $pattern='/function\s+write\s*\(\.\.\.\$messages\)\s*\{/';
 if(preg_match_all($pattern,$raw)!==1)throw new RuntimeException('Native message writer unsupported');
 $injection= <<<'CAPTURE'

  // Coordinator diagnostics only; normal UI publication below is unchanged.
  static $sucCapturedBytes=0;
  foreach ($messages as $sucMessage) {
    if(!is_string($sucMessage)||!str_starts_with($sucMessage,"addLog\0"))continue;
    if(preg_match('/<legend>[^<]*Command execution/i',$sucMessage))continue;
    $sucError=(bool)preg_match('/class=["\x27]error["\x27]/i',$sucMessage);
    $sucText=html_entity_decode(strip_tags(substr($sucMessage,7)),ENT_QUOTES|ENT_HTML5,'UTF-8');
    $sucText=trim(preg_replace('/[\x00-\x20]+/',' ',$sucText));
    if(!$sucError&&!preg_match('/^(Error:|Configuration not found|Status:|Digest:|Successfully |TOTAL DATA PULLED:|The command (failed|finished)|Pulling image:|Stopping container:|Removing container:)/i',$sucText))continue;
    if(preg_match('/(?:--env\b|-e\s|--password\b)/i',$sucText))continue;
    $sucText=preg_replace('~(https?://)[^\s/@]+:[^\s/@]+@~i','$1[REDACTED]@',$sucText);
    $sucText=preg_replace('~(https?://[^\s?#]+)[?#][^\s]+~i','$1?[REDACTED]',$sucText);
    $sucText=preg_replace('/Bearer\s+[A-Za-z0-9._~+\/-]+/i','Bearer [REDACTED]',$sucText);
    $sucText=preg_replace('/((?:[A-Za-z0-9_]*)(?:key|token|password|secret|authorization)[A-Za-z0-9_]*\s*[=:]\s*)(["\x27]).*?\2/i','$1[REDACTED]',$sucText);
    $sucText=preg_replace('/((?:[A-Za-z0-9_]*)(?:key|token|password|secret|authorization)[A-Za-z0-9_]*\s*[=:]\s*)[^\s,;]+/i','$1[REDACTED]',$sucText);
    if($sucCapturedBytes>=16384)continue;
    $sucLine='Native UI: '.substr($sucText,0,1800)."\n";
    $sucLine=substr($sucLine,0,16384-$sucCapturedBytes);
    fwrite(STDERR,$sucLine);$sucCapturedBytes+=strlen($sucLine);
  }
CAPTURE;
 $result=preg_replace_callback($pattern,fn($m)=>$m[0].$injection,$raw,1);
 $dir=dirname($target);
 if(is_link($dir)||(!is_dir($dir)&&!mkdir($dir,0700,true))||is_link($target)||is_link($evidence))throw new RuntimeException('Unsafe capture destination');
 if(file_put_contents($target,$result)===false||!chmod($target,0700))throw new RuntimeException('Capture copy unavailable');
 $proof=['schema'=>1,'sourceSha256'=>hash('sha256',$raw),'capturedSha256'=>hash('sha256',$result),'scope'=>'UI message writer only; bounded/redacted diagnostics; native update operations unchanged'];
 if(file_put_contents($evidence,json_encode($proof,JSON_THROW_ON_ERROR)."\n")===false)throw new RuntimeException('Capture proof unavailable');
 chmod($evidence,0600);
}catch(Throwable $e){fwrite(STDERR,"Native diagnostic adapter unavailable; no update dispatched.\n");exit(1);}

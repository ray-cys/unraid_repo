<?php
// Derived navigation only. Never parse, rewrite, prune or authorize producer state.
declare(strict_types=1);
const LAYOUT_OWNER = 'user-script-state-layout';
function layout_role(string $path): string {
    $p=strtolower($path); $b=basename($p);
    if(preg_match('~(^|/)(archive|backups|batch-dismissals)(/|$)|before-|\.bak$|previous~',$p))return 'recovery-history';
    if(str_contains($p,'notification')||str_contains($b,'notified'))return 'notification-state';
    if(str_contains($p,'cache'))return 'cached-evidence';
    if(str_contains($p,'discovery')||str_contains($p,'api-capabilities'))return 'discovery-contract';
    if(preg_match('~^(state\.json(\.gz)?|incidents\.json|host-health\.json)$~',$b)||preg_match('~actions|pending|budget|recovery|dispatch~',$b))return 'workflow-state';
    if(preg_match('~policy\.json$~',$b))return 'configuration';
    if(preg_match('~receipt|latest|last-success|presentation|overdue|inventory|latency|coverage~',$b))return 'result-evidence';
    return 'specialized-state';
}
function layout_atomic(string $file,string $data): void {
    if(is_link($file)||!is_dir(dirname($file))||is_link(dirname($file)))throw new RuntimeException('Unsafe navigation destination');
    if(is_file($file)&&file_get_contents($file)===$data)return;
    $tmp=tempnam(dirname($file),'.state-layout-');if($tmp===false)throw new RuntimeException('Navigation staging unavailable');
    try{if(file_put_contents($tmp,$data)!==strlen($data)||!chmod($tmp,0600)||!rename($tmp,$file))throw new RuntimeException('Navigation publication failed');}
    finally{if(is_file($tmp))unlink($tmp);}
}
function layout_files(string $root): array {
    $files=[];$warnings=[];$visited=0;$queue=[[$root,'',0]];
    while($queue){[$dir,$prefix,$depth]=array_pop($queue);$h=@opendir($dir);if($h===false){$warnings[]='Directory unavailable: '.$prefix;continue;}
        try{while(($name=readdir($h))!==false){if($name==='.'||$name==='..')continue;
            if(++$visited>8192){$warnings[]='Inventory entry limit reached; listed files are not a complete inventory';break 2;}
            $path=$dir.'/'.$name;$rel=$prefix.$name;
            if(preg_match('/[\x00-\x1f\x7f]/',$name)){$warnings[]='Unsupported control character in filename';continue;}
            if($name==='state-layout.json')continue;
            if(is_link($path)){$warnings[]='Symlink not followed: '.$rel;continue;}
            if(is_dir($path)){if($depth>=8)$warnings[]='Depth limit reached: '.$rel;else $queue[]=[$path,$rel.'/', $depth+1];continue;}
            if(!is_file($path)||!preg_match('/\.(json(?:\.gz|\.bak)?|jsonl)$/i',$name))continue;
            $st=@stat($path);if($st===false){$warnings[]='File changed/disappeared during inventory: '.$rel;continue;}
            if(count($files)>=1024){$warnings[]='JSON file limit reached; remaining files are not indexed';break 2;}
            $files[]=['path'=>$path,'relativePath'=>$rel,'role'=>layout_role($rel),'bytes'=>$st['size'],'modifiedAt'=>$st['mtime'],'scope'=>'persistent'];
        }}finally{closedir($h);}
    }
    usort($files,fn($a,$b)=>strcmp($a['relativePath'],$b['relativePath']));return [$files,array_values(array_unique($warnings))];
}
function layout_markdown(array $entry): string {
    $s="<!-- generated:user-script-state-layout:v1 -->\n# State and evidence files\n\nScript: `".$entry['name']."`\n\nThis is a navigation index, not a recovery checkpoint or proof of a successful run.\nDurable files use state/, receipts/, reports/, logs/, cache/ and archive/. JSON schemas remain purpose-specific. Do not delete workflow, notification or evidence files based on this list.\n\n";
    $s.="| File | Purpose |\n| --- | --- |\n";
    foreach($entry['files'] as $f){$rel=str_replace(['|','`'],['\\|','\\`'],$f['relativePath']);$s.='| `'.$rel.'` | '.$f['role']." |\n";}
    if(!$entry['files'])$s.="| No local JSON observed | See shared completion and execution receipts below; absence is not a fault or successful completion |\n";
    $s.="\nShared references (may be awaiting their first publication):\n\n";
    foreach($entry['shared'] as $f)$s.='- '.$f['role'].': `'.$f['path'].'` — '.($f['present']?'present':'not currently present')."\n";
    foreach($entry['external'] as $f)$s.='- '.$f['role'].': `'.$f['path'].'` — '.($f['present']?'present':'not currently present')."\n";
    foreach($entry['warnings'] as $w)$s.="\nInventory note: ".str_replace(["\n","\r"],' ',$w)."\n";
    return $s."\nRefreshed by backup_health_audit. A file's presence does not establish freshness, validity or completion.\n";
}
function layout_reference(string $path,string $role,string $scope='shared'):array{return ['path'=>$path,'role'=>$role,'scope'=>$scope,'present'=>is_file($path)&&!is_link($path)];}
function state_layout_build(string $catalog,string $root,string $status): array {
    if(is_link($root)||is_link($status)||!is_dir($root)||!is_dir($status))throw new RuntimeException('State/receipt root unavailable or unsafe');
    $root=(string)realpath($root);$status=(string)realpath($status);
    if(!str_starts_with($status,$root.'/'))throw new RuntimeException('Shared receipts must be within the state root');
    if(is_link($catalog)||!is_file($catalog)||filesize($catalog)>2097152)throw new RuntimeException('Installed script catalogue unavailable');
    $c=json_decode((string)file_get_contents($catalog),true,512,JSON_THROW_ON_ERROR);
    if(($c['schema']??0)!==1||($c['valid']??false)!==true||!is_array($c['jobs']??null))throw new RuntimeException('Installed script catalogue invalid');
    $scripts=[];
    foreach($c['jobs'] as $job){if(($job['present']??false)!==true)continue;$name=$job['name']??'';$role=$job['role']??$name;
        if(!is_string($name)||!preg_match('/^[a-zA-Z0-9_.-]+$/D',$name)||in_array($name,['.','..'],true)||!is_string($role)||!preg_match('/^[a-zA-Z0-9_.-]+$/D',$role)||in_array($role,['.','..'],true))throw new RuntimeException('Unsafe script identity');
        if(isset($scripts[$name]))throw new RuntimeException('Duplicate script identity');
        $dir=$root.'/'.$name;$warnings=[];$files=[];
        if(is_link($dir))$warnings[]='Script root is a symlink; no traversal or navigation file written';
        elseif(is_dir($dir))[$files,$warnings]=layout_files($dir);
        else $warnings[]='No persistent script folder currently present; no folder created';
        $shared=[layout_reference($status.'/'.$role.'.json','completion-receipt'),layout_reference($status.'/execution/'.$role.'.json','execution-receipt')];
        $external=[];
        if($role==='host_health_monitor')$external[]=layout_reference($dir.'/receipts/monitor_receipt.json','daily-health-receipt','persistent');
        if($role==='host_health_watchdog')$external[]=layout_reference('/run/host-health-receipt.json','current-boot-health-receipt','runtime');
        if($role==='ram_logs_watchdog'){ $external[]=layout_reference('/run/ram_logs_watchdog/state.json','current-boot-notification-state','runtime');$external[]=layout_reference('/run/ram_logs_watchdog/checkpoint.json','current-boot-archive-checkpoint','runtime'); }
        if(in_array($role,['backup_cache_appdata','backup_boot_disk','backup_vault_remote'],true))$external[]=layout_reference($status.'/producer-paths.json','discovered-backup-roots');
        if($role==='backup_vault_remote')foreach(['iss-backup-request.json','iss-backup-delivered.json'] as $b)$external[]=layout_reference($status.'/'.$b,'ISS-handoff');
        if($role==='media_torrent_management')$external[]=layout_reference($status.'/'.$role.'.json','rolling-movement-evidence');
        $scripts[$name]=['name'=>$name,'role'=>$role,'root'=>$dir,'files'=>$files,'shared'=>$shared,'external'=>$external,'complete'=>!$warnings,'warnings'=>$warnings];
    }
    [$sharedFiles,$sharedWarnings]=layout_files($status);
    ksort($scripts);return ['schema'=>1,'owner'=>LAYOUT_OWNER,'layoutVersion'=>1,'observedAt'=>time(),'scope'=>'Derived filename/size inventory of canonical storage; it never authorizes replay, mutation or deletion; concurrent writes may change metadata immediately after collection','shared'=>['root'=>$status,'files'=>$sharedFiles,'complete'=>!$sharedWarnings,'warnings'=>$sharedWarnings],'scripts'=>(object)$scripts];
}
try{
    [$catalog,$root,$status]=array_slice($argv,1);
    $index=$status.'/state-layout.json';
    if(is_link($index))throw new RuntimeException('Navigation index is a symlink');
    if(is_file($index)){
        if(filesize($index)>8388608)throw new RuntimeException('Existing navigation index exceeds limit');
        $old=json_decode((string)file_get_contents($index),true,512,JSON_THROW_ON_ERROR);
        if(($old['owner']??'')!==LAYOUT_OWNER)throw new RuntimeException('Existing navigation file not owned by this catalogue');
    }
    $result=state_layout_build($catalog,$root,$status);
    $mdfile=$root.'/STATE_FILES.md';if(is_link($mdfile)||(is_file($mdfile)&&!str_starts_with((string)file_get_contents($mdfile),'<!-- generated:user-script-state-layout:v1 -->')))throw new RuntimeException('Existing root navigation is user-owned; preserved');
    $sharedEntry=['name'=>'Shared script contracts','root'=>$result['shared']['root'],'files'=>$result['shared']['files'],'shared'=>[],'external'=>[],'warnings'=>$result['shared']['warnings']];
    $sharedMd=$result['shared']['root'].'/FILES.md';if(is_link($sharedMd)||(is_file($sharedMd)&&!str_starts_with((string)file_get_contents($sharedMd),'<!-- generated:user-script-state-layout:v1 -->')))throw new RuntimeException('Existing shared navigation is user-owned; preserved');
    $encoded=json_encode($result,JSON_PRETTY_PRINT|JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR)."\n";
    if(strlen($encoded)>8388608)throw new RuntimeException('Derived index exceeds 8 MiB limit; previous navigation retained');
    foreach($result['scripts'] as $entry){$file=$entry['root'].'/FILES.md';if(!is_dir($entry['root'])||is_link($entry['root']))continue;
        if(is_link($file)||(is_file($file)&&!str_starts_with((string)file_get_contents($file),'<!-- generated:user-script-state-layout:v1 -->')))throw new RuntimeException('Existing FILES.md is user-owned; preserved');
    }
    foreach($result['scripts'] as $entry)if(is_dir($entry['root'])&&!is_link($entry['root']))layout_atomic($entry['root'].'/FILES.md',layout_markdown($entry));
    $md="<!-- generated:user-script-state-layout:v1 -->\n# User Script state navigation\n\nActive script folders only. Refreshed by backup_health_audit; Durable files use the common category folders; shared and runtime contracts remain separate.\n\n| Script | Local JSON files | Inventory |\n| --- | ---: | --- |\n";
    foreach($result['scripts'] as $e){$label=is_dir($e['root'])&&!is_link($e['root'])?'['.$e['name'].']('.rawurlencode($e['name']).'/FILES.md)':$e['name'].' (shared/runtime references only)';$md.='| '.$label.' | '.count($e['files']).' | '.($e['complete']?'observed':'see inventory notes')." |\n";}
    layout_atomic($sharedMd,layout_markdown($sharedEntry));
    $md.="\n[Shared receipts, execution tracking and deployment records](user_scripts_status/FILES.md).\n\nMachine-readable index: `user_scripts_status/state-layout.json`. Shared completion/execution receipts remain under `user_scripts_status/`.\n\nRoles: workflow-state, notification-state, discovery-contract, cached-evidence, result-evidence, configuration, recovery-history and specialized-state.\nNo file is safe to delete merely because it is a cache, old or absent from this view. Runtime files under /run and /tmp deliberately do not survive reboot.\n";
    layout_atomic($mdfile,$md);
    layout_atomic($index,$encoded);
    printf("State navigation refreshed: %d installed script(s); producer files unchanged.\n",count((array)$result['scripts']));
}catch(Throwable $e){fwrite(STDERR,'State navigation unavailable: '.$e->getMessage()."\n");exit(1);}

<?php
// One-time maintenance tool. Call only while all script/export locks are held.
declare(strict_types=1);
function layout_destination(string $relative,array $map): string {
    uksort($map,fn($a,$b)=>strlen($b)<=>strlen($a));
    foreach($map as $old=>$new){
        if($relative===$old||str_starts_with($relative,$old.'/')||str_starts_with($relative,$old.'.')||(preg_match('/[-_.]$/',$old)&&str_starts_with($relative,$old)))return $new.substr($relative,strlen($old));
    }
    return $relative;
}
function layout_safe_parent(string $root,string $file):void{
    if(!str_starts_with($file,$root.'/')||str_contains(substr($file,strlen($root)),'/../'))throw new RuntimeException('Path outside owner root');
    $p=dirname($file);while($p!==$root){if(is_link($p)||(file_exists($p)&&!is_dir($p)))throw new RuntimeException('Unsafe migration parent');$p=dirname($p);}
    if(is_link($root))throw new RuntimeException('Symlink owner root');
}
function migration_save(string $file,array $journal):void{
    $tmp=$file.'.next';if(is_link($file)||is_link($tmp))throw new RuntimeException('Unsafe migration journal');
    if(file_put_contents($tmp,json_encode($journal,JSON_PRETTY_PRINT|JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR)."\n")===false||!rename($tmp,$file))throw new RuntimeException('Migration journal unavailable');chmod($file,0600);
}
function migration_rollback(string $journalFile):void{
    if(!is_file($journalFile))return;
    $journal=json_decode((string)file_get_contents($journalFile),true,512,JSON_THROW_ON_ERROR);
    if(($journal['owner']??'')!=='storage-layout-migration')throw new RuntimeException('Unknown migration journal');
    foreach(array_reverse($journal['moves']) as $move){
        if(!is_file($move['destination']))continue;
        $dst=stat($move['destination']);if($dst===false||$dst['ino']!==$move['inode']||$dst['dev']!==$move['device'])continue;
        if(file_exists($move['source']))throw new RuntimeException('Rollback source recreated; manual review required');
        if(!is_dir(dirname($move['source'])))mkdir(dirname($move['source']),0700,true);
        if(!rename($move['destination'],$move['source']))throw new RuntimeException('Storage rollback failed');
    }
    $journal['status']='rolled-back';migration_save($journalFile,$journal);
}
try{
    $mode=$argv[1]??'';$planFile=$argv[2]??'';$root=$argv[3]??'';$journalFile=$argv[4]??'';
    if($mode==='rollback'){migration_rollback($journalFile);echo "Storage migration rolled back.\n";exit;}
    if(!in_array($mode,['plan','apply'],true)||!is_dir($root)||is_link($root)||!is_file($planFile)||is_link($planFile))throw new RuntimeException('Invalid migration invocation');
    $root=(string)realpath($root);$plan=json_decode((string)file_get_contents($planFile),true,512,JSON_THROW_ON_ERROR);
    if(($plan['schema']??0)!==1||!is_array($plan['scripts']??null))throw new RuntimeException('Invalid storage mapping');
    $moves=[];$targets=[];$entries=0;$stateBytes=0;
    foreach($plan['scripts'] as $name=>$map){
        if(!preg_match('/^[a-z0-9_]+$/D',$name))throw new RuntimeException('Unsafe owner');
        $dir=$root.'/'.$name;if(!is_dir($dir))continue;if(is_link($dir))throw new RuntimeException('Symlink script root');
        $iterator=new RecursiveIteratorIterator(new RecursiveDirectoryIterator($dir,FilesystemIterator::SKIP_DOTS));
        foreach($iterator as $file){
            if(++$entries>30000)throw new RuntimeException('Migration inventory exceeds 30000 entries');
            if($file->isLink())throw new RuntimeException('Symlink in script storage; review before migration');
            if(!$file->isFile())continue;$source=$file->getPathname();$relative=substr($source,strlen($dir)+1);
            $new=layout_destination($relative,$map);if($new===$relative)continue;
            $destination=$dir.'/'.$new;layout_safe_parent($dir,$destination);
            if(isset($targets[$destination])||file_exists($destination)||is_link($destination))throw new RuntimeException('Migration destination already exists: '.$name.'/'.$new);
            $targets[$destination]=true;$st=stat($source);if($st===false)throw new RuntimeException('Source stat failed');
            if($st['dev']!==stat($dir)['dev'])throw new RuntimeException('Cross-filesystem move refused');
            $critical=(bool)preg_match('/\.(?:json(?:\.gz|\.bak)?|jsonl|tsv|conf|db|sqlite)(?:\.[0-9]+)?$/i',$source);
            if($critical)$stateBytes+=$st['size'];
            if($stateBytes>268435456)throw new RuntimeException('Recovery snapshot exceeds 256 MiB; review required');
            $moves[]=['owner'=>$name,'source'=>$source,'destination'=>$destination,'size'=>$st['size'],'inode'=>$st['ino'],'device'=>$st['dev'],'modifiedAt'=>$st['mtime'],'critical'=>$critical,'sha256'=>($critical?hash_file('sha256',$source):null)];
        }
    }
    $journal=['schema'=>1,'owner'=>'storage-layout-migration','status'=>'planned','createdAt'=>time(),'root'=>$root,'criticalBytes'=>$stateBytes,'moves'=>$moves];
    if($mode==='plan'){echo json_encode($journal,JSON_PRETTY_PRINT|JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR)."\n";exit;}
    if(file_exists($journalFile)||is_link($journalFile))throw new RuntimeException('Existing migration journal retained; no replay');
    if(!is_dir(dirname($journalFile))&&!mkdir(dirname($journalFile),0700,true))throw new RuntimeException('Recovery directory unavailable');
    migration_save($journalFile,$journal);
    foreach($moves as $m)if($m['critical']){
        $backup=dirname($journalFile).'/original-state/'.$m['owner'].'/'.substr($m['source'],strlen($root.'/'.$m['owner'])+1);
        if(!is_dir(dirname($backup))&&!mkdir(dirname($backup),0700,true))throw new RuntimeException('State snapshot directory failed');
        if(!copy($m['source'],$backup)||hash_file('sha256',$backup)!==hash_file('sha256',$m['source']))throw new RuntimeException('State snapshot verification failed');chmod($backup,0600);
    }
    try{
        foreach($moves as $m){
            clearstatcache(true,$m['source']);
            $st=stat($m['source']);if($st===false||$st['ino']!==$m['inode']||$st['size']!==$m['size']||$st['mtime']!==$m['modifiedAt']||($m['critical']&&hash_file('sha256',$m['source'])!==$m['sha256']))throw new RuntimeException('Source changed after planning; no unguarded continuation');
            if(!is_dir(dirname($m['destination']))&&!mkdir(dirname($m['destination']),stat(dirname($m['source']))['mode']&0777,true))throw new RuntimeException('Destination parent failed');
            if(file_exists($m['destination'])||is_link($m['destination']))throw new RuntimeException('Destination changed after planning');
            if(!rename($m['source'],$m['destination']))throw new RuntimeException('State move failed');
            clearstatcache(true,$m['destination']);$after=stat($m['destination']);if($after===false||$after['ino']!==$m['inode']||$after['dev']!==$m['device']||$after['size']!==$m['size'])throw new RuntimeException('Moved file identity changed');
        }
        $empty=[];foreach($moves as $m){$ownerRoot=$root.'/'.$m['owner'];for($p=dirname($m['source']);$p!==$ownerRoot;$p=dirname($p))$empty[$p]=true;}
        $dirs=array_keys($empty);usort($dirs,fn($a,$b)=>strlen($b)<=>strlen($a));
        foreach($dirs as $dir)if(is_dir($dir)&&!is_link($dir))@rmdir($dir);
        $journal['status']='migrated';$journal['completedAt']=time();migration_save($journalFile,$journal);
    }catch(Throwable $e){migration_rollback($journalFile);throw $e;}
    printf("Storage migration completed: %d file(s); verified recovery snapshot %d bytes; file payloads unchanged.\n",count($moves),$stateBytes);
}catch(Throwable $e){fwrite(STDERR,'Storage migration refused: '.$e->getMessage()."\n");exit(1);}

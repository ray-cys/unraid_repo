<?php
// Preserve only explicitly allowlisted inline private connection settings.
// Never execute input code or emit values. Repeated assignments match by index.
declare(strict_types=1);
if(count($argv)!==5){fwrite(STDERR,"Usage: php prepare_live_script.php ROLE LIVE PUBLIC STAGED\n");exit(2);}
[$role,$live,$public,$out]=array_slice($argv,1);
try{
 $allowed=['media_health_monitor'=>['SONARR_URL','SONARR_API_KEY','RADARR_URL','RADARR_API_KEY','SAB_URL','SAB_API_KEY'],
           'media_cleanup'=>['MC_SONARR_API_KEY','MC_RADARR_API_KEY','MC_SAB_API_KEY','SONARR_URL','SONARR_API_KEY','RADARR_URL','RADARR_API_KEY','SAB_URL','SAB_API_KEY'],
           'media_integrity_audit'=>['SONARR_API_ROOT','SONARR_API_KEY','RADARR_API_ROOT','RADARR_API_KEY'],
           'media_stack_report'=>[],
           'backup_boot_disk'=>[],'backup_cache_appdata'=>[],'backup_health_audit'=>[],'backup_media_remote'=>[],'backup_restore_drill'=>[],'backup_vault_remote'=>[],
           'dns_redundancy_watchdog'=>[],'docker_service_watchdog'=>[],'host_health_monitor'=>[],'host_health_watchdog'=>[],'host_startup_audit'=>[],
           'media_plex_dbrepair'=>[],'media_torrent_management'=>[],'ram_logs_watchdog'=>[],'system_update_coordinator'=>[]];
 if(!isset($allowed[$role]))throw new RuntimeException('Script has no reviewed private-setting preservation policy');
 foreach([$live,$public] as $f)if(!is_file($f)||is_link($f)||filesize($f)>8388608)throw new RuntimeException('Invalid script input');
 if(is_link($out)||file_exists($out))throw new RuntimeException('Staged target already exists');
 $old=file_get_contents($live);$new=file_get_contents($public);$values=[];$seen=[];
 foreach(explode("\n",$old) as $line)if(preg_match('/^([A-Z][A-Z0-9_]*)=/', $line,$m)&&in_array($m[1],$allowed[$role],true))$values[$m[1]][]=$line;
 $lines=explode("\n",$new);
 foreach($lines as &$line)if(preg_match('/^([A-Z][A-Z0-9_]*)=/', $line,$m)&&in_array($m[1],$allowed[$role],true)){
  $name=$m[1];$n=$seen[$name]??0;if(!isset($values[$name][$n]))throw new RuntimeException('Private assignment count changed; explicit review required');
  $line=$values[$name][$n];$seen[$name]=$n+1;
 }unset($line);
 foreach($values as $name=>$list)if(($seen[$name]??0)!==count($list))throw new RuntimeException('Private assignment removed; explicit review required');
 if($role==='media_health_monitor'&&count($seen)!==6)throw new RuntimeException('Incomplete monitor private-settings block');
 if($role==='media_integrity_audit'&&count($seen)!==4)throw new RuntimeException('Incomplete integrity private-settings block');
 $merged=implode("\n",$lines);
 if(file_put_contents($out,$merged)===false)throw new RuntimeException('Cannot stage reviewed script');chmod($out,0600);
 echo json_encode(['role'=>$role,'preservedAssignments'=>array_sum($seen),'preservedNames'=>array_keys($seen),'publicSha256'=>hash('sha256',$new),'liveSha256'=>hash('sha256',$merged)],JSON_THROW_ON_ERROR),"\n";
}catch(Throwable $e){fwrite(STDERR,$e->getMessage()."; no live script modified\n");exit(1);}

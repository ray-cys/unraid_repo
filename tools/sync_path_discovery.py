"""Embed only called shared functions; deployed scripts remain standalone."""
from pathlib import Path
import re
root=Path(__file__).resolve().parents[1]
helper=(root/'tools/path_discovery.sh').read_text()
starts=list(re.finditer(r'^pd_[a-z_]+\(\)\s*\{',helper,re.M))
functions={m[0].split('(')[0]:helper[m.start():(starts[i+1].start() if i+1<len(starts) else len(helper))].strip() for i,m in enumerate(starts)}
record=['pd_query','pd_record','pd_notice','pd_error']
names={
 'backup_cache_appdata':['pd_backup_artifact_valid','pd_publish_backup'],
 'backup_boot_disk':['pd_backup_artifact_valid','pd_publish_backup'],
 'backup_health_audit':['pd_backup_artifact_valid','pd_backup_root'],
 'backup_restore_drill':['pd_backup_artifact_valid','pd_backup_root'],
 'backup_vault_remote':['pd_backup_artifact_valid','pd_backup_root'],
 'system_update_coordinator':['pd_backup_artifact_valid','pd_backup_root'],
 'media_cleanup':record+['pd_arr','pd_translate'],
 'media_health_monitor':record,
 'media_stack_report':['pd_query','pd_record','pd_notice'],
 'media_torrent_management':record,
 'media_integrity_audit':record,
 'ram_logs_watchdog':['pd_query','pd_notice','pd_error'],
}
start='# BEGIN SHARED PATH DISCOVERY\n';end='# END SHARED PATH DISCOVERY\n'
for name,used in names.items():
    path=root/'user_script'/f'{name}.sh';s=path.read_text()
    if start in s:
        a=s.index(start);b=s.index(end,a)+len(end);s=s[:a]+s[b:]
    pos=s.index('\nfi\n')+len('\nfi\n')
    embedded='\n\n'.join(functions[n] for n in used)
    s=s[:pos]+start+embedded+'\n'+end+s[pos:]
    path.write_text(s)

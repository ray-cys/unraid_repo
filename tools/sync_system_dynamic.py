"""Embed reachable dynamic helpers; native schedules remain read only."""
from pathlib import Path
import re
from shell_module import project_module, functions
r=Path(__file__).resolve().parents[1]
names=('backup_boot_disk','backup_cache_appdata','backup_media_remote','backup_vault_remote','backup_restore_drill','backup_health_audit','docker_service_watchdog','dns_redundancy_watchdog','host_health_monitor','host_health_watchdog','host_startup_audit','ram_logs_watchdog','system_update_coordinator')
source=(r/'tools/system_dynamic_runtime.sh').read_text()
# Retain the catalogue's authoritative native cron parsing, not a second scheduler.
for name in names:
 p=r/'user_script'/f'{name}.sh';s=p.read_text();a='# BEGIN SYSTEM DYNAMIC POLICIES\n';b='# END SYSTEM DYNAMIC POLICIES\n'
 if a in s:s=s[:s.index(a)]+s[s.index(b)+len(b):]
 # Keep the shared supervisor unchanged; the owned wrapper samples its final result.
 s=s.replace('    if ((rc==0)) && declare -F sd_record_timing >/dev/null;then sd_record_timing total "$(( $(date +%s)-started ))" "$rc" || true;fi\n','')
 s=s.replace('    usr_ops_supervise "$0";exit $?', '    sd_supervise "$0";exit $?')
 # Presence of supervisor makes total recording reachable; add other direct hooks below.
 helper=project_module(source,s,'# Bounded measured timing and native role discovery; safety ceilings remain explicit.')
 pos=s.index('\nfi\n')+len('\nfi\n');s=s[:pos]+a+helper+b+s[pos:]
 # Project any newly required native timing functions without duplicating existing readers.
 catalogue=project_module((r/'tools/user_scripts_catalog.sh').read_text(),s,'# Read-only native User Scripts timing.')
 missing=[body for fn,body in functions(catalogue).items() if not re.search(r'^'+re.escape(fn)+r'\(\)',s,re.M)]
 if missing:
  pos=s.index(b)+len(b);s=s[:pos]+'\n'.join(missing)+s[pos:]
 p.write_text(s)

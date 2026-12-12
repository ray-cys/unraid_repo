"""Project only reachable safety/evidence helpers; standalone scripts need no new runtime service."""
from pathlib import Path
from shell_module import functions, project_module
r=Path(__file__).resolve().parents[1]
code=(r/'tools/automation_evidence.sh').read_text()
for name in ('media_cleanup','media_health_monitor','media_integrity_audit','system_update_coordinator','backup_health_audit','backup_cache_appdata','backup_boot_disk','media_stack_report'):
 p=r/'user_script'/f'{name}.sh';s=p.read_text();a='# BEGIN AUTOMATION EVIDENCE\n';b='# END AUTOMATION EVIDENCE\n'
 if a in s:
  i=s.index(a);j=s.index(b,i)+len(b);s=s[:i]+s[j:]
 projected=project_module(code,s,'# shellcheck shell=bash')
 block=a+projected+b if functions(projected) else ''
 i=s.index('# BEGIN CURRENT OPERATIONAL PURPOSE');p.write_text(s[:i]+block+s[i:])

for name,marker,module in [('media_cleanup','MEDIA STATE INSPECTION','media_state_inspection.sh')]:
 p=r/'user_script'/f'{name}.sh';s=p.read_text();a='# BEGIN '+marker+'\n';b='# END '+marker+'\n'
 i=s.index(a);j=s.index(b,i)+len(b);p.write_text(s[:i]+a+(r/'tools'/module).read_text()+b+s[j:])

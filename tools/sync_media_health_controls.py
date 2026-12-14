from pathlib import Path
import sys
r=Path(__file__).resolve().parents[1];sys.path.insert(0,str(r/'tools'))
from shell_module import functions
p=r/'user_script/media_health_monitor.sh';s=p.read_text();a='# BEGIN MEDIA HEALTH RECOVERY CONTROLS\n';b='# END MEDIA HEALTH RECOVERY CONTROLS\n'
if a in s:s=s[:s.index(a)]+s[s.index(b)+len(b):]
for n in ('automation_api_ready','automation_prepare'):
 body=functions(s).get(n)
 if body:s=s.replace(body+'\n','',1)
at=s.index('automation_profile_audit() {');s=s[:at]+a+(r/'tools/media_health_recovery_controls.sh').read_text()+b+'\n'+s[at:];p.write_text(s)

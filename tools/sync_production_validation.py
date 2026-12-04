"""Embed production validation in the existing hourly backup audit."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
p=root/'user_script/backup_health_audit.sh';s=p.read_text();a='# BEGIN PRODUCTION VALIDATION\n';b='# END PRODUCTION VALIDATION\n'
block=a+(root/'tools/production_validation.sh').read_text()+b
if a in s:
 start=s.index(a);end=s.index(b,start)+len(b);s=s[:start]+s[end:]
s=s.replace('\n# Derived view only:', '\n'+block+'\n# Derived view only:',1)
p.write_text(s)

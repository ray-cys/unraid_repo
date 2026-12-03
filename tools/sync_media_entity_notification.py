from pathlib import Path
r=Path(__file__).resolve().parents[1]
for name in ('media_health_monitor','media_cleanup','media_integrity_audit'):
 p=r/'user_script'/f'{name}.sh';s=p.read_text();a='# BEGIN MEDIA ENTITY NOTIFICATION\n';b='# END MEDIA ENTITY NOTIFICATION\n'
 code=(r/'tools/media_entity_notification.sh').read_text()
 if name=='media_cleanup':code=code[code.index('# Cleanup retains'):]
 else:code=code.split('# Cleanup retains',1)[0]
 if name=='media_health_monitor':code=(r/'tools/media_health_entity_notification.sh').read_text()
 block=a+code.rstrip()+'\n'+b
 if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
 else:
  pos=s.index('# END EMBEDDED OPERATIONS CONTRACT')+len('# END EMBEDDED OPERATIONS CONTRACT');s=s[:pos]+'\n'+block+s[pos:]
 p.write_text(s)

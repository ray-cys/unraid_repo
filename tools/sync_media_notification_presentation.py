"""Embed shared mail presentation outside the operations module."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
helper=(root/'tools/media_notification_presentation.sh').read_text()
a='# BEGIN MEDIA NOTIFICATION PRESENTATION';b='# END MEDIA NOTIFICATION PRESENTATION'
ea='# BEGIN MEDIA ENTITY NOTIFICATION';eb='# END MEDIA ENTITY NOTIFICATION'
for name in ('media_health_monitor','media_cleanup','media_integrity_audit','media_plex_dbrepair','media_stack_report'):
 p=root/'user_script'/f'{name}.sh';s=p.read_text();entity=''
 if ea in s:
  lo=s.index(ea);hi=s.index(eb,lo)+len(eb)+1;entity=s[lo:hi];s=s[:lo]+s[hi:]
 if a in s:
  lo=s.index(a);hi=s.index(b,lo)+len(b)+1;s=s[:lo]+s[hi:]
 block=a+'\n'+(helper if name=='media_cleanup' else helper.split('# Rendering is read-only.',1)[0])+b+'\n'
 at=s.index('# END EMBEDDED OPERATIONS CONTRACT')+len('# END EMBEDDED OPERATIONS CONTRACT')
 s=s[:at]+'\n\n'+block+entity+'\n'+s[at:].lstrip('\n')
 p.write_text(s)

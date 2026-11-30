"""Embed shared media mail presentation; no deployed helper dependency."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
helper=(root/'tools/media_notification_presentation.sh').read_text()
a='# BEGIN MEDIA NOTIFICATION PRESENTATION';b='# END MEDIA NOTIFICATION PRESENTATION'
for name in ('media_health_monitor','media_cleanup','media_integrity_audit','media_plex_dbrepair','media_stack_report'):
 p=root/'user_script'/f'{name}.sh';s=p.read_text();block=a+'\n'+(helper if name=='media_cleanup' else helper.split('# A central cleanup event',1)[0])+b+'\n'
 if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b)+1:]
 else:
  # Definitions are side-effect free and loaded before any runtime notifications.
  at=s.index('\nusr_ops_notify() {');s=s[:at]+'\n'+block+s[at:]
 p.write_text(s)

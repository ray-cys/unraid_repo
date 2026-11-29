"""Embed shared start-notice delivery without a new installed dependency."""
from pathlib import Path
r=Path(__file__).resolve().parents[1]
code=(r/'tools/backup_start_notification.sh').read_text().rstrip()
a='# BEGIN EMBEDDED BACKUP START NOTIFICATION\n';b='# END EMBEDDED BACKUP START NOTIFICATION\n'
for name in ['backup_media_remote','backup_vault_remote']:
 p=r/'user_script'/f'{name}.sh';s=p.read_text();block=a+code+'\n'+b
 if a in s:
  start=s.index(a);end=s.index(b,start)+len(b);s=s[:start]+block+s[end:]
 else:
  at=s.index('notify_unraid() {');s=s[:at]+block+'\n'+s[at:]
 p.write_text(s)

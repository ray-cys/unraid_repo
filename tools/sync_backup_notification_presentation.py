"""Embed backup email wording without adding a live helper dependency."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
code=(root/'tools/backup_notification_presentation.sh').read_text()
a='# BEGIN BACKUP NOTIFICATION PRESENTATION\n';b='# END BACKUP NOTIFICATION PRESENTATION\n'
for name in ('backup_media_remote','backup_vault_remote'):
 p=root/'user_script'/f'{name}.sh';s=p.read_text();block=a+code+b
 if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
 else:s=s.replace('\nnotify_unraid() {','\n'+block+'\nnotify_unraid() {',1)
 p.write_text(s)

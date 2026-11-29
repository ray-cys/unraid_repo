"""Embed bounded media restore and measurement helpers in standalone User Scripts."""
from pathlib import Path
import re
root=Path(__file__).resolve().parents[1]
for name,marker,module in [('backup_media_remote','MEDIA BACKUP MEASUREMENTS','media_backup_measurements'),('backup_restore_drill','MEDIA MIRROR DRILL','media_mirror_drill')]:
    p=root/'user_script'/f'{name}.sh'
    block=f'# BEGIN {marker}\n'+(root/'tools'/f'{module}.sh').read_text()+f'\n# END {marker}\n'
    s,n=re.subn(f'# BEGIN {marker}\\n.*?# END {marker}\\n',lambda _:block,p.read_text(),flags=re.S)
    if n!=1:raise RuntimeError(f'Expected one {marker} block')
    p.write_text(s)

"""Refresh only the embedded storage initializer; migration is a separate tool."""
from pathlib import Path
import json,re
r=Path(__file__).resolve().parents[1]
module=(r/'tools/storage_layout.sh').read_text()
for name in json.loads((r/'user_script/versions.json').read_text())['scripts']:
    p=r/'user_script'/f'{name}.sh';s=p.read_text()
    if '# BEGIN STORAGE LAYOUT\n' not in s:continue
    s=re.sub(r'# BEGIN STORAGE LAYOUT\n.*?# END STORAGE LAYOUT\n',lambda _: '# BEGIN STORAGE LAYOUT\n'+module+'# END STORAGE LAYOUT\n',s,flags=re.S)
    p.write_text(s)

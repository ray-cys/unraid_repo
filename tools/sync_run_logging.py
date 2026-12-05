"""Embed the reviewed per-run logger into its standalone release set.

Bump changed script versions and regenerate versions.json after updating helpers.
No live paths, descriptions, schedules or application settings are modified.
"""
from pathlib import Path
import json
import re
root = Path(__file__).resolve().parents[1]
module = (root / 'tools/run_logging.sh').read_text()
for name in json.loads((root / 'tools/run_logging_scripts.json').read_text()):
    path = root / 'user_script' / (name + '.sh')
    source = path.read_text()
    source, count = re.subn(r'# BEGIN PER-RUN LOGGING\n.*?# END PER-RUN LOGGING\n',
                           lambda _: '# BEGIN PER-RUN LOGGING\n' + module + '# END PER-RUN LOGGING\n',
                           source, flags=re.S)
    if count != 1:
        raise ValueError('Missing/duplicate per-run logging block: ' + name)
    path.write_text(source)

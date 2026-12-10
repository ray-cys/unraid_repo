"""Embed the reviewed per-run logger into its standalone release set.

Bump changed script versions and regenerate versions.json after updating helpers.
No live paths, descriptions, schedules or application settings are modified.
"""
from pathlib import Path
import json
import re
from shell_module import project_module, functions
root = Path(__file__).resolve().parents[1]
module = (root / 'tools/run_logging.sh').read_text()
for name in json.loads((root / 'tools/run_logging_scripts.json').read_text()):
    path = root / 'user_script' / (name + '.sh')
    source = path.read_text()
    marker=re.search(r'# BEGIN PER-RUN LOGGING\n.*?# END PER-RUN LOGGING\n',source,re.S)
    if not marker: raise ValueError('Missing per-run logging block: '+name)
    callers=source[:marker.start()]+source[marker.end():]
    header=module.split('usr_run_log_bound() {',1)[0]
    reachable=functions(project_module(module,callers,header))
    projected=module
    for helper,body in functions(module).items():
        if helper not in reachable:projected=projected.replace(body+'\n','',1)
    source, count = re.subn(r'# BEGIN PER-RUN LOGGING\n.*?# END PER-RUN LOGGING\n',
                           lambda _: '# BEGIN PER-RUN LOGGING\n' + projected + '# END PER-RUN LOGGING\n',
                           source, flags=re.S)
    if count != 1:
        raise ValueError('Missing/duplicate per-run logging block: ' + name)
    path.write_text(source)

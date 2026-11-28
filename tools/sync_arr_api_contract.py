"""Embed the same tested Arr API/tag contract in each standalone consumer."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
code = (root / 'tools/arr_api_contract.sh').read_text().rstrip()
start, end = '# BEGIN EMBEDDED ARR API CONTRACT\n', '# END EMBEDDED ARR API CONTRACT\n'
for name in ('media_cleanup', 'media_health_monitor', 'media_integrity_audit', 'docker_service_watchdog'):
    path = root / 'user_script' / (name + '.sh')
    text = path.read_text()
    block = start + code + '\n' + end
    if start in text:
        a = text.index(start); b = text.index(end, a) + len(end)
        text = text[:a] + block + text[b:]
    else:
        at = text.index('# BEGIN CURRENT OPERATIONAL PURPOSE')
        text = text[:at] + block + '\n' + text[at:]
    path.write_text(text)

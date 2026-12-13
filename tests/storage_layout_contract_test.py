"""Canonical paths and standalone directory preparation; no live state/API calls."""
from pathlib import Path
import json,re
r=Path(__file__).resolve().parents[1]
plan=json.loads((r/'tools/storage_layout.json').read_text())
versions=json.loads((r/'user_script/versions.json').read_text())['scripts']
external=set(json.loads((r/'tools/script_release_scopes.json').read_text())['externalScripts'])
assert set(plan['scripts'])==set(versions)-external
versions={k:v for k,v in versions.items() if k not in external}
helper=(r/'tools/storage_layout.sh').read_text()
for name in versions:
    text=(r/'user_script'/f'{name}.sh').read_text()
    if '# BEGIN STORAGE LAYOUT\n' in text:
        embedded=text.split('# BEGIN STORAGE LAYOUT\n',1)[1].split('# END STORAGE LAYOUT\n',1)[0]
        assert embedded==helper,name
        assert text.count('usr_ops_storage_prepare ')-helper.count('usr_ops_storage_prepare ')>=1,name
    for owner,mapping in plan['scripts'].items():
        for old,new in mapping.items():
            if old==new:continue
            bad='/mnt/vault/cloud/logs/script/'+owner+'/'+old
            matches=list(re.finditer(re.escape(bad)+r'(?=[/\s\"\x27]|$)',text))
            assert not matches,(name,bad)
assert 'TRANSFER_STATE_DIR="${TRANSFER_STATE_DIR:-/mnt/vault/cloud/logs/script/media_torrent_management/state}"' in (r/'user_script/media_torrent_management.sh').read_text()
assert 'STATE_DIR="${STATE_DIR:-/run/ram_logs_watchdog}"' in (r/'user_script/ram_logs_watchdog.sh').read_text()
cleanup=(r/'user_script/media_cleanup.sh').read_text()
assert 'root="$MC_ROOT/receipts/sab"' in cleanup
assert 'STATUS_DIR="$MC_ROOT/receipts/quarantine"' not in cleanup
assert 'state/quarantine receipts/quarantine' not in helper
vault=(r/'user_script/backup_vault_remote.sh').read_text()
assert 'destination="$temp/$name/$relative"' in vault
assert 'archive/*|cache/*|logs/*|reports/*' in vault
print('All 19 scripts covered; embedded initializers, consumer paths, runtime exceptions and structured export contracts passed')

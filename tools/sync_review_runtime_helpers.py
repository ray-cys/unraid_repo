"""Refresh canonical helpers without touching private configuration or descriptions."""
from pathlib import Path
from shell_module import project_module
r=Path(__file__).resolve().parents[1]
for name in ('backup_restore_drill','backup_vault_remote'):
 p=r/'user_script'/f'{name}.sh';s=p.read_text();a=s.index('# Private disposable native Plex verifier;');b=s.index('\ncheck_sqlite_databases() {' if name=='backup_restore_drill' else '\nvault_remote_restore_drill() {',a);s=s[:a]+project_module((r/'tools/plex_sqlite_runtime.sh').read_text(),s[:a]+s[b:],'# Private disposable native Plex verifier; never reads production database files.')+s[b:];p.write_text(s)
p=r/'user_script/backup_health_audit.sh';s=p.read_text();a=s.index('# Derived view only:');b=s.index('\nmain() {',a);p.write_text(s[:a]+(r/'tools/overdue_work_view.sh').read_text()+s[b:])

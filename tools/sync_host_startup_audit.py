"""Embed canonical read-only startup dependencies in the standalone audit."""
from pathlib import Path
import re
from shell_module import project_module
root=Path(__file__).resolve().parents[1]
p=root/'user_script/host_startup_audit.sh'
s=p.read_text()
contract=(root/'tools/operations_contract.sh').read_text()
contract=re.sub(r'^    usr_ops_delivery_record .*\n','',contract,flags=re.M)
modules=[
 ('EMBEDDED OPERATIONS CONTRACT',contract,'OPS_SCRIPT_ID="host_startup_audit"\n',
  '# shellcheck shell=bash\n# Shared operational logs, notifications and execution receipts.'),
 ('EMBEDDED USER SCRIPTS CATALOG',(root/'tools/user_scripts_catalog.sh').read_text(),'',
  '# Shared read-only installed User Scripts and native schedule catalogue.'),
 ('STARTUP MOUNT HELPERS',(root/'tools/host_health_common.sh').read_text(),'',
  '# Shared read-only native mount helpers.\nHH_TIMEZONE="${HH_TIMEZONE:-Asia/Singapore}"'),
 ('APPDATA BACKUP DEFERRAL',(root/'tools/appdata_backup_gate.sh').read_text(),'',None)]
for label,source,prefix,header in modules:
 pattern=rf'# BEGIN {label}\n.*?# END {label}\n'
 callers=re.sub(pattern,'',s,flags=re.S)
 rendered=source if header is None else project_module(source,callers,header)
 s=re.sub(pattern,lambda _:f'# BEGIN {label}\n'+prefix+rendered.rstrip()+'\n'+f'# END {label}\n',s,flags=re.S)
p.write_text(s)

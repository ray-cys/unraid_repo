"""Reviewed shared sources must not regenerate superseded runtime behavior."""
from pathlib import Path
import json,re,sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"tools"))
from shell_module import project_module,functions
root=Path(__file__).resolve().parents[1]
pairs=[('media_cleanup','SAB EMPTY RELEASE FOLDERS','sab_empty_release_folders.sh'),('backup_boot_disk','FINISHED BACKUP OWNERSHIP','backup_artifact_permissions.sh'),('backup_cache_appdata','FINISHED BACKUP OWNERSHIP','backup_artifact_permissions.sh'),('backup_health_audit','OPERATIONAL WORK ADAPTERS','operational_work.sh'),('backup_media_remote','OPPORTUNISTIC MEDIA DRILL','opportunistic_media_drill.sh'),('media_cleanup','NATIVE SIDECAR HANDOFF','sidecar_native_bin.sh'),('backup_media_remote','EMBEDDED BACKUP START NOTIFICATION','backup_start_notification.sh'),('backup_vault_remote','EMBEDDED BACKUP START NOTIFICATION','backup_start_notification.sh'),('backup_cache_appdata','APPDATA CONTAINER RECOVERY','appdata_container_recovery.sh'),('docker_service_watchdog','WATCHDOG APPDATA RECOVERY','watchdog_appdata_recovery.sh'),('media_stack_report','WEEKLY ACTION PRESENTATION','media_weekly_presentation.py'),('backup_health_audit','PRODUCTION VALIDATION','production_validation.sh'),('media_stack_report','METAFUSION SUMMARY REVIEW','metafusion_summary_review.py'),('media_stack_report','MEDIA PROTECTION WEEKLY REPORT','media_protection_report.py'),('backup_restore_drill','MEDIA MIRROR DRILL','media_mirror_drill.sh')]
pairs += [('media_health_monitor','MEDIA HEALTH RECOVERY CONTROLS','media_health_recovery_controls.sh'),('media_health_monitor','MEDIA HEALTH MISSING SEARCHES','media_health_missing_searches.sh'),('media_health_monitor','MEDIA HEALTH FILESYSTEM PLAN','media_health_filesystem_plan.sh'),('media_health_monitor','MEDIA HEALTH CLEANUP HANDOFF','media_health_cleanup_handoff.sh')]
for script,marker,module in pairs:
 code=(root/'user_script'/f'{script}.sh').read_text()
 match=re.search(r'# BEGIN '+re.escape(marker)+r'\n(.*?)\n?# END '+re.escape(marker),code,re.S)
 assert match and match[1].strip()==(root/'tools'/module).read_text().strip(),(script,module)
code=(root/'user_script/backup_health_audit.sh').read_text();start=code.index('# Derived view only:');end=code.index('\nmain() {',start)
assert code[start:end].strip()==(root/'tools/overdue_work_view.sh').read_text().strip()
purposes=json.loads((root/'tools/user_script_purposes.json').read_text());guide=(root/'docs/user-scripts-guide.md').read_text()
for name,fields in purposes.items():
 section=guide.split('## '+name.replace('_','-')+'\n',1)[1].split('\n## ',1)[0]
 for label,value in zip(['Purpose','Workflow','Coordination','Limits','Reporting'],fields):
  assert f'**{label}.** {value}' in section,(name,label)
print('Current MetaFusion contract, Plex/drill evidence, event-aware overdue view and all 19 purpose sources match')

run_logs=json.loads((root/"tools/run_logging_scripts.json").read_text())
for name in run_logs:
 code=(root/"user_script"/(name+".sh")).read_text()
 embedded=code.split("# BEGIN PER-RUN LOGGING\n",1)[1].split("# END PER-RUN LOGGING\n",1)[0]
 module=(root/"tools/run_logging.sh").read_text()
 callers=code.split("# BEGIN PER-RUN LOGGING\n",1)[0]+code.split("# END PER-RUN LOGGING\n",1)[1]
 reachable=functions(project_module(module,callers,module.split('usr_run_log_bound() {',1)[0]))
 expected=module
 for helper,body in functions(module).items():
  if helper not in reachable:expected=expected.replace(body+'\n','',1)
 assert embedded==expected,name
print("All eleven per-run logging implementations match their standalone shared source")

attachments=json.loads((root/'tools/report_notification_scripts.json').read_text())
for name in attachments:
 code=(root/'user_script'/(name+'.sh')).read_text()
 php=code.split("cat <<'USR_REPORT_PHP'\n",1)[1].split('\nUSR_REPORT_PHP',1)[0]+'\n'
 assert php==(root/'tools/report_attachment.php').read_text(),name
 assert 'USR_REPORT_FILE=' in code,name
 assert code.count('usr_report_retry_all()')==(1 if name=='media_health_monitor' else 0),name
print('Seven standalone attachment transports match their shared source; one existing retry owner')

# Read-only runtime policies remain identical in each standalone live script.
for script in ('media_health_monitor','media_integrity_audit','media_stack_report'):
    code=(root/'user_script'/f'{script}.sh').read_text()
    block=code.split("<<'MEDIA_SCHEDULE_PHP'\n",1)[1].split('\nMEDIA_SCHEDULE_PHP',1)[0]
    expected='media_sab_schedule_policy.php' if script=='media_health_monitor' else 'media_schedule_policy.php'
    assert block.strip()==(root/'tools'/expected).read_text().strip(),script
for script in ('media_integrity_audit','media_plex_dbrepair'):
    code=(root/'user_script'/f'{script}.sh').read_text()
    block=code.split('# BEGIN MEDIA PLEX INVENTORY\n',1)[1].split('# END MEDIA PLEX INVENTORY',1)[0]
    assert block.strip()==(root/'tools/media_plex_inventory.sh').read_text().strip()

code=(root/'user_script/media_stack_report.sh').read_text()
for marker,path in [('MEDIA SCHEDULE CONFLICT PROJECTION','tools/media_schedule_conflicts.py'),('WEEKLY ACTION PRESENTATION','tools/media_weekly_presentation.py')]:
    assert code.split('# BEGIN '+marker+'\n',1)[1].split('# END '+marker,1)[0].strip()==(root/path).read_text().strip()
assert code.split("<<'MEDIA_CONFLICT_PHP'\n",1)[1].split('\nMEDIA_CONFLICT_PHP',1)[0].strip()==(root/'tools/media_schedule_collect.php').read_text().strip()
print('Read-only schedule collector, measured projection and weekly presentation match standalone sources')

for name in ('media_cleanup','media_health_monitor','media_integrity_audit','media_stack_report','media_torrent_management'):
    source=(root/'user_script'/f'{name}.sh').read_text()
    assert source.split("<<'MEDIA_DYNAMIC_PHP'\n",1)[1].split('\nMEDIA_DYNAMIC_PHP',1)[0].strip()==(root/'tools/media_dynamic_policy.php').read_text().strip()
    runtime=(root/'tools/media_dynamic_runtime.sh').read_text()
    runtime=runtime if name!='media_stack_report' else runtime.split('md_budget() {',1)[0]
    assert runtime.strip() in source
    if name=='media_stack_report':assert 'md_budget() {' not in source
print('Dynamic media discovery/work-admission helpers match reachable standalone sources')

from importlib.util import spec_from_file_location,module_from_spec
import sys
sys.path.insert(0,str(root/'tools'))
from shell_module import project_module
for name in ('backup_boot_disk','backup_cache_appdata','backup_health_audit','backup_media_remote','backup_vault_remote','backup_restore_drill','docker_service_watchdog','dns_redundancy_watchdog','host_health_monitor','host_health_watchdog','host_startup_audit','ram_logs_watchdog','system_update_coordinator'):
    source=(root/'user_script'/f'{name}.sh').read_text()
    prefix,rest=source.split('# BEGIN SYSTEM DYNAMIC POLICIES\n',1)
    block,suffix=rest.split('# END SYSTEM DYNAMIC POLICIES\n',1)
    expected=project_module((root/'tools/system_dynamic_runtime.sh').read_text(),prefix+suffix,'# Bounded measured timing and native role discovery; safety ceilings remain explicit.')
    assert block==expected,(name,'dynamic helpers drifted')
print('All thirteen backup/system dynamic policy projections match their reachable shared source')

for name in ('tools/path_discovery.sh','tools/media_dynamic_policy.php'):
 s=(root/name).read_text().split('// BEGIN DISCOVERY INVENTORY CACHE\n',1)[1].split('// END DISCOVERY INVENTORY CACHE',1)[0]
 assert s==(root/'tools/discovery_inventory_cache.php').read_text(),name
s=(root/'tools/operations_contract.sh').read_text();a=s.index('# Correlate only exact,');b=s.index('# Accept the original command',a)
assert s[a:b].strip()==(root/'tools/infrastructure_incidents.sh').read_text().strip()
print('Shared receipt, optional retry, discovery cache and incident adapters match their canonical sources')

for name in ('media_cleanup','media_health_monitor','media_integrity_audit','system_update_coordinator','backup_health_audit','backup_cache_appdata','backup_boot_disk','media_stack_report'):
 s=(root/'user_script'/f'{name}.sh').read_text()
 if '# BEGIN AUTOMATION EVIDENCE\n' not in s:
  assert not functions(project_module((root/'tools/automation_evidence.sh').read_text(),s,'# shellcheck shell=bash')),name
  continue
 embedded=s.split('# BEGIN AUTOMATION EVIDENCE\n',1)[1].split('# END AUTOMATION EVIDENCE\n',1)[0]
 assert 'ae_' in embedded,name
s=(root/'user_script/media_cleanup.sh').read_text()
assert s.split('# BEGIN MEDIA STATE INSPECTION\n',1)[1].split('# END MEDIA STATE INSPECTION\n',1)[0]==(root/'tools/media_state_inspection.sh').read_text()
print('Read-only state inspection and reachable automation evidence helpers are present')

code=(root/'user_script/media_cleanup.sh').read_text()
assert code.split('# BEGIN LOW-IO SIDECAR DISCOVERY\n',1)[1].split('# END LOW-IO SIDECAR DISCOVERY\n',1)[0]==(root/'tools/sidecar_discovery.sh').read_text()
print('API-first sidecar discovery matches its standalone source; physical cleanup proof remains independent')
s=(root/'user_script/media_cleanup.sh').read_text()
assert s.split('# BEGIN CURRENT CLEANUP DESTINATIONS\n',1)[1].split('# END CURRENT CLEANUP DESTINATIONS\n',1)[0]==(root/'tools/cleanup_destination_reconciliation.sh').read_text()

code=(root/'user_script/media_cleanup.sh').read_text()
assert code.split('# BEGIN ABSENT ARR RETIREMENT RECONCILIATION\n',1)[1].split('# END ABSENT ARR RETIREMENT RECONCILIATION\n',1)[0]==(root/'tools/media_cleanup_retirement_reconciliation.sh').read_text()
print('Both native catalogue workflows use the same exact-ID retirement reconciliation source')

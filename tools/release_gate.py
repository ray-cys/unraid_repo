"""Read-only release gate: source contracts, isolated regressions and public hashes."""
from pathlib import Path
import argparse,hashlib,json,os,shutil,subprocess,sys,time
r=Path(__file__).resolve().parents[1]
a=argparse.ArgumentParser();a.add_argument('--static',action='store_true');a.add_argument('--receipt');a.add_argument('--native-receipt');args=a.parse_args()
py=['user_script_audit','shared_source_sync','storage_layout_contract','media_integrity_runtime','media_integrity_memory_retry','media_integrity_sampling','media_schedule_conflicts','system_update_readiness','media_protection_report']
sh=['operations_contract','operations_integration','user_scripts_catalog','backup_audit_execution','backup_audit_event_schedule','backup_appdata_readiness','backup_appdata_retention','backup_artifact_permissions','media_integrity_gpu_notification','system_update_handoff','system_update_coordination','host_health_coordination','host_health_monitor','host_hardware_health','host_early_warnings','host_disk_thermal_policy','ramlog_checkpoint_coordination','torrent_movement_receipt','media_dynamic_runtime','media_integrity_freshness','production_validation','audit_followups','reviewed_deployment_rollback','ramlog_archive','cleanup_current_destination','sab_empty_release_folders','sidecar_native_bin','sidecar_native_permissions','sidecar_native_cleanup_integration','media_cleanup_absent_retirement','media_cleanup_concise_report','media_cleanup_delivery','media_health_release_eligibility','media_health_search_outcome','media_health_recovery_controls','media_health_selection_filesystem','media_health_cleanup_handoff','media_health_missing_survey','media_health_recovery_admission','media_health_deferred_progress']
checks=[[sys.executable,str(r/'tools/script_versions.py'),'--bash',shutil.which('bash')]]+[[sys.executable,str(r/'tests'/f'{n}_test.py')] for n in py]
if not args.static and not args.native_receipt:checks += [['bash',str(r/'tests'/f'{n}_test.sh')] for n in sh]
failures=[]
for cmd in checks:
 try:
  p=subprocess.run(cmd,cwd=r,capture_output=True,text=True,timeout=150)
  if p.returncode:failures.append(cmd[-1]);print(p.stdout[-2000:]+p.stderr[-2000:],file=sys.stderr)
  print(('PASS ' if p.returncode==0 else 'FAIL ')+Path(cmd[1]).name,flush=True)
 except (OSError,subprocess.TimeoutExpired) as e:failures.append(str(cmd));print(str(e),file=sys.stderr)
if failures:sys.exit(1)
if args.native_receipt:
 native=json.loads(Path(args.native_receipt).read_text())
 expected=json.loads((r/'user_script/versions.json').read_text())['scripts']
 if native.get('status')!='PASSED' or native.get('scope')!='native' or native.get('scripts')!=expected or set(native.get('checks',[]))!=set(sh) or not 0<=time.time()-native.get('checkedAt',0)<=86400:raise RuntimeError('Native gate proof missing, stale or different code')
if args.receipt:
 scripts=json.loads((r/'user_script/versions.json').read_text())['scripts']
 for n,v in scripts.items():
  if hashlib.sha256((r/'user_script'/f'{n}.sh').read_bytes()).hexdigest()!=v['sha256']:raise RuntimeError('Post-check code drift')
 out=Path(args.receipt);temp=out.with_suffix('.partial')
 temp.write_text(json.dumps({'schema':1,'status':'PASSED','scope':'static' if args.static else 'full','checkedAt':int(time.time()),'scripts':scripts},indent=2)+'\n');os.replace(temp,out)

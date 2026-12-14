"""Protection reporting never equates installer exit, run time or skip with proof."""
import copy,json,subprocess,sys,tempfile
from pathlib import Path
root=Path(__file__).resolve().parents[1]
s=(root/'user_script/media_stack_report.sh').read_text();program=s.split("<<'PYWEEKLY'\n",1)[1].split('\nPYWEEKLY\n',1)[0]
# Linux limits individual argv entries. Keep the real, growing renderer in a
# private fixture file; JSON still uses stdin as it does in production.
worker_dir=tempfile.TemporaryDirectory(prefix='weekly-report-fixture-')
worker=Path(worker_dir.name)/'renderer.py';worker.write_text(program)
now=1795971000;manifest='a'*64;generation='/mnt/vault/backup/cache_backup/backup_example'
base={'saved':{'schema':1,'scheduleKey':'Asia/Singapore/7/11/55','nextDue':now-1,'lastReportAt':now-8*86400},'catalogue':{'schema':1,'lastScanAt':now,'trackingSince':now-8*86400,'issues':{},'runs':[]},'metafusion':{'status':'available','snapshot':{'schema_version':2,'kind':'summary','open_count':0,'open_by_reason':{},'issue_groups':{},'provider_field_gaps':0,'actionable_count':0,'new_actionable_count':0,'actionable_examples':[],'generated_at':now,'run':{'run_id':'r','status':'completed','finished_at':now,'libraries':{}}}}}
def receipt(name,**kw):return dict(name=name,status='OK',epoch=now-100,summary='Producer completed',duration_seconds=100,**kw)
producers={'plex':receipt('media_plex_dbrepair',summaryx='ignored'),'mediaBackup':receipt('backup_media_remote',copy='OK',verification='rsync_transfer_verified',shutdown='offline_observed'),
'mediaSuccess':dict(schema=2,name='backup_media_remote',status='OK',copy='OK',verification='rsync_transfer_verified',epoch=now-200,runId='r1',policySha256=manifest,jobs=[{'name':'Media','exitCode':0}]),
'vaultBackup':receipt('backup_vault_remote',copy='OK',verification='sha256_verified',restoreDrill='not_due',restoreDrillEpoch=now-86400),
'vaultAck':dict(schema=1,requestId='backup_example:'+manifest,source=generation,verification='sha256',verifiedAt=now-300),
'vaultRequest':dict(schema=1,generation=generation,manifestSha256=manifest,completedAt=now-400),'restore':receipt('backup_restore_drill'),
'updates':dict(schema=1,epoch=now-100,items=[dict(kind='docker',name='renamed-arr',identity='ghcr.io/linuxserver/radarr',available=True,missingScans=0,checkStatus='VERIFIED',candidateSeenAt=now-72*3600,checkedAt=now-100,holds={'at':now-100,'reasons':[{'code':'producer','reason':'Waiting for short app operation token=secret123'}]})],jobs=[dict(id='j1',kind='docker',name='plex-two',status='COMPLETED',verifiedAt=now-100),dict(id='j2',kind='docker',name='sonarr',status='VERIFYING',nativeExit=0)])}
producers['plex']['summary']='processed=2 successful=2 failed=0 repaired=1 healthy=1 warnings=0 errors=0'
def render(p=producers,saved=None,extra=None):
 data=copy.deepcopy(base);data['protectionProducers']={k:{'status':'available','snapshot':v} for k,v in p.items()}
 if saved is not None:data['saved']=saved
 if extra:data.update(extra)
 return json.loads(subprocess.check_output([sys.executable,str(worker),str(now),'Asia/Singapore','7','11','55','20','false'],input=json.dumps(data).encode()))
r=render();assert r['send'] and r['verifiedMediaUpdates']==1
for text in ('repaired=1','successful jobs=1','not a full mirror rehash','not exported by this backup receipt','matches the delivered request','not-due/skipped sample is not a newly passed test','producer-selected restore sample','VERIFICATION PENDING','first candidate observed'):
 assert text in r['fullBody'],text
assert 'secret123' not in r['body']
p=copy.deepcopy(producers);p['vaultAck']['requestId']='old:'+manifest
assert 'latest local backup is waiting for ISS transfer confirmation' in render(p)['body']
p=copy.deepcopy(producers);p['mediaSuccess']['jobs'][0]['exitCode']=1
r=render(p);assert not r['state']['protectionEvidenceOk']['Media backup'] and 'does not prove complete' in r['body']
p=copy.deepcopy(producers);p['mediaSuccess']['epoch']=now-9*86400
assert 'historical' in render(p)['body'] # Latest script execution cannot freshen old protection.
p=copy.deepcopy(producers);p['updates']['jobs'][0]['verifiedAt']=now+600
r=render(p);assert r['verifiedMediaUpdates']==0 and not r['state']['protectionEvidenceOk']['Media container updates']
p=copy.deepcopy(producers);p['updates']['items'][0].update(available=False)
assert 'Waiting candidates' not in render(p)['body']
p=copy.deepcopy(producers);p['updates']['items'][0]['holds']['at']=now-7200
assert 'no continuing lock is inferred' in render(p)['fullBody']
p=copy.deepcopy(producers);p['updates']['items'][0]['holds']['reasons']='invalid'
r=render(p);assert 'Malformed update journal' in r['body'] and '[Restore drill]' in r['fullBody']
# Failed delivery can retry the same report; after acceptance older installs are not new.
saved=copy.deepcopy(base['saved']);saved['lastReportAt']=now-50
assert render(saved=saved)['verifiedMediaUpdates']==0
print('Backup success/attempt separation, exact ISS request matching, scoped restore proof, dynamic media identity, verified-only installs, grouped holds, redaction and malformed-source isolation passed')

# Compact backup outcomes: raw diagnostics stay in full evidence, not email.
p=copy.deepcopy(producers)
p['mediaBackup'].update(status='WARNING',retention='OK',notification='sent',mediaRestore={'status':'UNVERIFIED','summary':'completion evidence unavailable'},summary='backup_media_remote v2.18.6; CPU nice=0; Reconstruct Write skipped; samples=460')
r=render(p)
assert '[Media backup] Restore check pending' in r['body']
assert 'Backup copied to ISS and transfer verification passed. ISS shutdown confirmed.' in r['body']
assert 'Waiting for the next scheduled backup retry' in r['body'] and 'No action needed now' in r['body']
for noise in ('CPU nice=0','Reconstruct Write','backup_media_remote v2.18.6','owning backup/maintenance failure'):
 assert noise not in r['body'],noise
assert 'CPU nice=0' in r['fullBody']
p['mediaBackup']['mediaRestore']['status']='FAILED'
assert '[Media backup] Follow-up needs review' in render(p)['body']
p['mediaBackup']['mediaRestore']['status']='UNVERIFIED';p['mediaBackup']['retention']='FAILED'
assert 'retention cleanup needs review' in render(p)['body']
p['mediaBackup'].update(retention='OK',copy='FAILED',verification='FAILED')
assert 'backup copy did not complete successfully' in render(p)['body']
p['mediaBackup'].update(copy='OK',verification='unknown')
assert 'transfer verification was not confirmed' in render(p)['body']
print('Concise copy/restore separation, genuine failures, retained diagnostics and pending-retry wording passed')

# Native retry slots are display evidence only; expire a missed eligible retry,
# not the latest slot that is still within its finish grace.
p=copy.deepcopy(producers)
p['mediaBackup'].update(status='WARNING',retention='OK',mediaRestore={'status':'UNVERIFIED'},epoch=now-7200)
job={'id':'script/backup_media_remote','kind':'script','name':'backup_media_remote','profile':'backup_media_remote','identity':'/boot/config/plugins/user.scripts/scripts/backup_media_remote/script','events':[{'cron':'0 * * * *','timezone':'Asia/Singapore'}],'samples':[]}
r=render(p,extra={'nativeSchedules':{'observedAt':now,'jobs':{'script/backup_media_remote':job},'coverage':[]}})
assert '[Media backup] Restore retry overdue' in r['body']
p['mediaBackup']['epoch']=now-30
r=render(p,extra={'nativeSchedules':{'observedAt':now,'jobs':{'script/backup_media_remote':job},'coverage':[]}})
assert 'Waiting for the next scheduled backup retry at ' in r['body']
assert '[Media backup] Restore retry overdue' not in r['body']
# Vault polling alone cannot make an incomplete restore sample overdue.
p=copy.deepcopy(producers);p['vaultBackup'].update(status='WARNING',restoreDrill='UNVERIFIED',shutdown='offline_observed')
r=render(p);assert '[Vault backup] Restore check pending' in r['body']
p['restore']['status']='FAILED';assert '[Restore drill] Restore check needs review' in render(p)['body']
p['restore']['status']='DEFERRED';assert '[Restore drill] Restore check pending' in render(p)['body']
print('Verified native next retry, missed-slot escalation, vault poll distinction and independent drill outcomes passed')

p=copy.deepcopy(producers);p['mediaBackup'].update(status='WARNING',mediaRestore={'status':'UNVERIFIED'},lastError='unrelated source error')
r=render(p);assert '[Media backup] Follow-up needs review' in r['body']
assert r['body'].count('[Media backup]')==1
print('Unrelated producer errors remain actionable and each backup owner has one email group')

# A later owned restore sample resolves only its exact immutable mirror receipt.
p=copy.deepcopy(producers)
p['mediaBackup'].update(status='WARNING',retention='OK',notification='sent',mediaRestore={'status':'OK','epoch':now-10,'opportunistic':True,'resolvedPreviousUnverified':True,'sourceRunId':'r1','policySha256':manifest})
assert '[Media backup] Restore retry verified' in render(p)['body']
p['mediaBackup']['mediaRestore']['sourceRunId']='different-copy'
assert '[Media backup] Restore retry verified' not in render(p)['body']
print('Owned restore follow-up requires exact original copy and policy evidence')

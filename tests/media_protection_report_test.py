"""Protection reporting never equates installer exit, run time or skip with proof."""
import copy,json,subprocess,sys
from pathlib import Path
root=Path(__file__).resolve().parents[1]
s=(root/'user_script/media_stack_report.sh').read_text();program=s.split("<<'PYWEEKLY'\n",1)[1].split('\nPYWEEKLY\n',1)[0]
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
def render(p=producers,saved=None):
 data=copy.deepcopy(base);data['protectionProducers']={k:{'status':'available','snapshot':v} for k,v in p.items()}
 if saved is not None:data['saved']=saved
 return json.loads(subprocess.check_output([sys.executable,'-c',program,str(now),'Asia/Singapore','7','11','55','20','false'],input=json.dumps(data).encode()))
r=render();assert r['send'] and r['verifiedMediaUpdates']==1
for text in ('repaired=1','successful jobs=1','not a full mirror rehash','not exported by this backup receipt','matches the delivered request','not-due/skipped sample is not a newly passed test','producer-selected restore sample','VERIFICATION PENDING','PROLONGED CANDIDATE','Candidate age is not continuous-lock duration'):
 assert text in r['fullBody'],text
assert 'secret123' not in r['body']
p=copy.deepcopy(producers);p['vaultAck']['requestId']='old:'+manifest
assert 'Pending ISS protection' in render(p)['body']
p=copy.deepcopy(producers);p['mediaSuccess']['jobs'][0]['exitCode']=1
r=render(p);assert not r['state']['protectionEvidenceOk']['Media backup'] and 'does not prove complete' in r['body']
p=copy.deepcopy(producers);p['mediaSuccess']['epoch']=now-9*86400
assert 'historical' in render(p)['body'] # Latest script execution cannot freshen old protection.
p=copy.deepcopy(producers);p['updates']['jobs'][0]['verifiedAt']=now+600
r=render(p);assert r['verifiedMediaUpdates']==0 and not r['state']['protectionEvidenceOk']['Media container updates']
p=copy.deepcopy(producers);p['updates']['items'][0].update(available=False)
assert 'PROLONGED CANDIDATE' not in render(p)['body']
p=copy.deepcopy(producers);p['updates']['items'][0]['holds']['at']=now-7200
assert 'no continuing lock is inferred' in render(p)['body']
p=copy.deepcopy(producers);p['updates']['items'][0]['holds']['reasons']='invalid'
r=render(p);assert 'Malformed update journal' in r['body'] and '[Restore drill]' in r['fullBody']
# Failed delivery can retry the same report; after acceptance older installs are not new.
saved=copy.deepcopy(base['saved']);saved['lastReportAt']=now-50
assert render(saved=saved)['verifiedMediaUpdates']==0
print('Backup success/attempt separation, exact ISS request matching, scoped restore proof, dynamic media identity, verified-only installs, grouped holds, redaction and malformed-source isolation passed')

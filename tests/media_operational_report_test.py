"""Read-only weekly adapters: truthful counts, independent failures and grouping."""
import copy,json,subprocess,sys,tempfile
from pathlib import Path
root=Path(__file__).resolve().parents[1]
s=(root/'user_script/media_stack_report.sh').read_text()
program=s.split("<<'PYWEEKLY'\n",1)[1].split('\nPYWEEKLY\n',1)[0]
# Linux limits individual argv entries. Keep the real, growing renderer in a
# private fixture file; JSON still uses stdin as it does in production.
worker_dir=tempfile.TemporaryDirectory(prefix='weekly-report-fixture-')
worker=Path(worker_dir.name)/'renderer.py';worker.write_text(program)
now=1795969800
base={'saved':{'schema':1,'scheduleKey':'Asia/Singapore/7/11/55','nextDue':now-1,'lastReportAt':now-8*86400},'catalogue':{'schema':1,'lastScanAt':now,'trackingSince':now-8*86400,'issues':{},'runs':[]},'metafusion':{'status':'available','snapshot':{'schema_version':2,'kind':'summary','open_count':0,'open_by_reason':{},'issue_groups':{},'provider_field_gaps':0,'generated_at':now,'run':{'run_id':'r','status':'completed','finished_at':now,'libraries':{}}}}}
health={'version':17,'epoch':now-5,'status':'ATTENTION','collectionCoverage':{'Sonarr.queue':{'complete':True,'enabled':True,'checkedAt':now-5}},'issues':[{'active':True,'app':'Sonarr','title':f'Show {i}','classification':'IMPORT_BLOCKED','severity':'ERROR','stage':'blocked','message':'Permission denied token=private-secret','ackId':str(i)} for i in range(100)]}
health['issues'] += [{'active':False,'resolvedAt':now-100,'resolutionKind':'archived_unknown','title':'Old attempt','app':'Sonarr'}]
integrity={'schema':1,'evidenceSchema':2,'epoch':now-86400,'status':'DEFERRED','coverage':{'knownFiles':10000,'fullyVerified':100,'pendingVerification':9900},'stats':{},'progress':{'libraries':[{'name':'movies','counts':{'total':100,'verified':1,'awaitingVerification':99}}]},'actionableFindings':0,'replacementCandidates':0,'recoveries':12,'recoveryEnabled':False}
cleanup={'schema':1,'epoch':now-1000,'status':'DEFERRED','mode':'all','dryRun':False,'runId':'r1','modules':[{'module':'arr','status':'DEFERRED','reason':'Write budget reached; retry next run','metrics':{'applications':[{'application':'SONARR','retired':10,'sidecarsQuarantined':4,'foldersRemoved':1,'episodeActions':0}]}},{'module':'sab','status':'COMPLETED','metrics':{'quarantined':2}},{'module':'quarantine','status':'COMPLETED','metrics':{'purgedFiles':5,'purgedBytes':1000}}]}
def render(h=health,i=integrity,c=cleanup,saved=None):
    data=copy.deepcopy(base)
    if saved is not None:data['saved']=saved
    data['mediaProducers']={k:{'status':'available','snapshot':v} for k,v in [('health',h),('integrity',i),('cleanup',c)]}
    return json.loads(subprocess.check_output([sys.executable,str(worker),str(now),'Asia/Singapore','7','11','55','20','false'],input=json.dumps(data).encode()))
r=render()
assert '[Media cleanup]' in r['body'] and '[Media integrity]' not in r['body'] # Healthy integrity cannot inherit unrelated Arr urgency
for value in ['attention=100','Current findings: 1; cleared/administratively closed this period: 0','administrative closures=1 (not recoveries)','pending verification=9900','retired=10','1 distinct observed production run(s)','SAB payloads quarantined=2','NEEDS YOUR ATTENTION']:
    assert value in r['fullBody'] or value in r['body'],value
assert 'private-secret' not in r['fullBody'] and len(r['body'].encode())<=24000
assert r['resolved']==0 # Retained recovered-action counter is not a weekly recovery.
r2=render(saved=r['state']);assert len(r2['state']['cleanupObservedRuns'])==1
assert 'retired=10' in r2['fullBody'] and 'retired=20' not in r2['fullBody']
preview=copy.deepcopy(cleanup);preview.update(dryRun=True,runId='preview')
r=render(c=preview);assert not r['state']['cleanupObservedRuns'] and 'production cleanup receipt is unavailable' in r['body']
stale=copy.deepcopy(health);stale['epoch']=now-3600
assert 'historical' in render(h=stale)['body']
bad=copy.deepcopy(integrity);bad['progress']={'libraries':None}
r=render(i=bad);assert 'Malformed producer fields' in r['body'] and '[Media cleanup]' in r['body']
bad=copy.deepcopy(health);bad['collectionCoverage']['Sonarr.queue']['complete']=False
assert not render(h=bad)['state']['mediaEvidenceOk']['Media health']
future=copy.deepcopy(cleanup);future['epoch']=now+600
assert not render(c=future)['state']['cleanupObservedRuns']
print('Grouped counts, credential redaction, archival separation, truthful coverage, sampled receipt deduplication, preview/future rejection and independent malformed producers passed')

same=copy.deepcopy(health);same['issues']=[dict(health['issues'][0],title='Trinity (2026) - S01E01 - TBA',entity={'id':42}),dict(health['issues'][0],title='Trinity (2026) - S01E02 - TBA',entity={'id':42}),dict(health['issues'][0],title='Trinity (2026) - S01E01 - TBA',entity={'id':42},active=False,resolvedAt=now-100,classification='TBA_METADATA')]
r=render(h=same)
assert r['fullBody'].count('[Media health] Sonarr | Trinity (2026)')==1
assert 'Current findings: 2; cleared/administratively closed this period: 1' in r['fullBody']
print('Weekly native-entity grouping preserves mixed active and closed download outcomes')

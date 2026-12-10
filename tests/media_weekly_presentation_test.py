"""Action groups retain exact identities, proof and historical uncertainty."""
import importlib.util
import json
import subprocess
import sys
from pathlib import Path
root=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('weekly',root/'tools/media_weekly_presentation.py')
module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
now=2000000
safe=lambda v,n=900:str(v)[:n]
stamp=lambda v:str(v)
def show(families=None,issues=None,latest=0,data=None):
 return module.weekly_presentation(families or {},issues or [],latest,data or {},now,now-604800,safe,stamp,lambda m,c:('Native configuration','Review the named configuration.','owner'),8,0,[])
health=['','[Media health] Sonarr | River','Current findings: 26; cleared/administratively closed this period: 2.',
 '- Review: MANUAL; 26 related record(s).','  River - S01E01; matching series via grab history; release identity mismatch; reference: exact',
 'Entity key: sonarr:series:42']
pipe=['','[Media pipeline] River | NEEDS ATTENTION','Entity key: sonarr:series:42','Pipeline stages:','Arr: 20 released episodes missing.']
r=show({'pipeline':[pipe],'health':[health]})
assert r['actionable']==1 and r['progressGroups']==0
assert r['body'].count('[Media pipeline] River')==1
assert '26 import warning(s)' in r['body'] and '20 released episodes' in r['body']
assert 'reference: exact' not in r['body'] and 'reference: exact' in r['fullBody']
# Identical display titles never join different native IDs or unidentified producers.
other=list(pipe);other[2]='Entity key: sonarr:series:43'
r=show({'pipeline':[other],'health':[health]})
assert r['actionable']==1 and r['progressGroups']==1
issue={'id':'one','message':'YAML invalid mapping','context':{'library':'TV Shows'},'lastSeen':now-100,'affectedRuns':[now-200]}
r=show(issues=[issue],latest=now-50)
assert r['actionable']==0 and 'YAML invalid' not in r['body']
assert 'historical; not re-observed, resolution unverified' in r['fullBody']
r=show(issues=[issue],latest=now-200)
assert r['actionable']==1 and 'YAML invalid' in r['body']
fixed={**issue,'resolvedAt':now-10};r=show(issues=[fixed],latest=now-200)
assert r['actionable']==0 and r['completedGroups']==1 and 'Two completed runs' in r['body']
# A healthy integrity receipt cannot inherit urgency from another producer.
healthy=['','[Media integrity] VERIFICATION AND REPLACEMENT','Finding: 0 actionable checks.']
r=show({'health':[health],'media':[healthy]},data={'mediaProducers':{'integrity':{'snapshot':{'actionableFindings':0,'replacementCandidates':0,'recoveryAttention':0}}}})
assert '[Media integrity]' not in r['body'] and r['actionable']==1
# The normal maintenance-window wait does not become an error based on age alone.
candidate=['','[Media container updates] PROLONGED CANDIDATE | 1 app(s) | window','- kometa; first candidate observed=old','  Recorded hold: outside maintenance window']
r=show({'protection':[candidate]})
assert r['actionable']==0 and r['progressGroups']==1
candidate[1]=candidate[1].replace('window','producer')
assert show({'protection':[candidate]})['actionable']==1
# Bound complete email groups without dropping retained evidence from the TXT.
rows=[['',f'[MetaFusion] Title {i}','Finding: distinct native mismatch'] for i in range(20)]
r=show({'metafusion':rows})
assert r['actionable']==20 and r['body'].count('Finding:')==1 and '20 affected items' in r['body'] and 'Title 19' in r['fullBody']
assert len(r['body'].encode())<12000 and len(r['fullBody'].encode())<921600
# Exercise the actual backup adapter: only current-boot, PID/start-verified
# execution proof collected by the shell can supersede the previous terminal state.
code=(root/'user_script/media_stack_report.sh').read_text().split("<<'PYWEEKLY'\n",1)[1].split('\nPYWEEKLY\n',1)[0]
base={'saved':{'schema':1,'nextDue':now-1},'catalogue':{'schema':1,'lastScanAt':now,'issues':{},'runs':[]},'protectionProducers':{'mediaBackup':{'status':'available','snapshot':{'name':'backup_media_remote','status':'FAILED','epoch':now-1000,'summary':'Preflight failed','currentExecution':{'schema':1,'name':'backup_media_remote','executionStatus':'RUNNING','startedAt':now-100,'finishedAt':None,'liveProof':True}}}}}
def render():return json.loads(subprocess.check_output([sys.executable,'-c',code,str(now),'Asia/Singapore','7','11','55','8','true'],input=json.dumps(base).encode()))
r=render();assert '[Media backup] Retry running' in r['body'] and '[Media backup] Copy needs review' not in r['body']
assert 'Last proven' not in r['body'] # no invented successful copy.
execution=base['protectionProducers']['mediaBackup']['snapshot']['currentExecution']
for field,value in [('liveProof',False),('name','different'),('startedAt',now-2000),('startedAt',now+500),('finishedAt',now-1)]:
 old=execution[field];execution[field]=value
 assert '[Media backup] Copy needs review' in render()['body'],(field,value)
 execution[field]=old
print('Exact-ID groups, current/historical separation, verified closures, healthy isolation, bounded email and live-backup proof passed')

# Current native tags override stale approval/protection presentation.
data={'retirementReview':{'available':True,'rows':[{'app':'Sonarr','id':42,'title':'Series','stage':'approval','reason':'permission absent'}]},'pipelineSnapshot':{'series':[{'id':42,'title':'Series','status':'continuing','tagLabels':['retire-series']}]}}
assert show(data=data)['actionable']==0
data['pipelineSnapshot']['series'][0]['tagLabels']=[]
assert show(data=data)['actionable']==1
data['pipelineSnapshot']['series'][0]['tagLabels']=['keep-in-arr','retire-series']
r=show(data=data);assert r['actionable']==0 and r['progressGroups']==1 and 'Protected catalogue' in r['body']
data={'mediaProducers':{'health':{'snapshot':{'issues':[{'active':True,'stage':'awaiting-archival','app':'Sonarr','title':'Old pack','message':'Earliest administrative archival: tomorrow'}]}}}}
r=show(data=data);assert r['actionable']==0 and r['progressGroups']==1 and 'No acknowledgement required' in r['body']
print('Fresh native retirement controls and administrative-archival progress presentation passed')

# Schedule overlap is forecast evidence, with protected waits kept out of attention.
conflict={'source':'MetaFusion','target':'Kometa','protected':False,'nextAt':now+100,'runtimeSeconds':2400,'samples':3,'overlapSeconds':600,'occurrences':7}
r=show(data={'scheduleConflicts':{'risks':[conflict],'coverage':[]}})
assert r['actionable']==1 and 'Potential run overlaps' in r['body'] and 'no observed failure' in r['body']
conflict['protected']=True
r=show(data={'scheduleConflicts':{'risks':[conflict],'coverage':[]}})
assert r['actionable']==0 and r['progressGroups']==1 and 'Maintenance-protected waits' in r['body']
r=show(data={'scheduleConflicts':{'risks':[],'coverage':['Only 1/3 completed runtimes']}})
assert r['actionable']==0 and r['progressGroups']==0 and '1/3' not in r['body'] and '1/3' in r['fullBody']
print('Potential conflicts, protected waits and diagnostic-only timing coverage passed')

# Same instructions may share an email card, never a producer identity/state.
rows=[]
for i in range(5):
 rows.append(['',f'[Media health] Sonarr | Show {i}', 'Current findings: 1; closed: 0.', '- Review: SAB_STRANDED_MEDIA; 1 related record(s).',f'  Show {i}; completed payload retained; reference: ack-{i}',f'Entity key: sonarr:series:{i+100}'])
r=show({'health':rows})
assert r['actionable']==5 and r['body'].count('Check the current library file/path')==1
assert '5 affected items' in r['body'] and 'others in attachment' in r['body']
for i in range(5):assert f'ack-{i}' in r['fullBody']
assert 'Producer retained the finding' not in r['body']
job=['','[ImageMaid] REVIEW REQUIRED | WARNING','Container: imagemaid; finding ID: internal-id','Message: Restore directory already exists','Recommended action: Check clear-before-move.']
r=show({'jobs':[job]});assert 'Restore directory already exists' in r['body'] and 'internal-id' not in r['body']
assert 'internal-id' in r['fullBody']
summary='Cleanup sampled seven-day known-counter totals (3 distinct observed production run(s); missed runs are not reconstructed): retired=2; sidecars moved=12; empty folders removed=0; SAB payloads quarantined=4; SAB quarantine bytes purged=1024.'
r=module.weekly_presentation({},[],0,{},now,now-604800,safe,stamp,lambda m,c:('Native','Review','owner'),8,0,[summary])
assert '12 sidecars sent to the recycle bin' in r['body'] and '1.0 KiB' in r['body']
assert 'empty folders removed=0' not in r['body'] and 'distinct observed production' not in r['body']
assert 'empty folders removed=0' in r['fullBody']
plex=['','[Plex database maintenance] WARNING','Recorded outcome: processed=2 successful=1 failed=1 repaired=0 healthy=1 warnings=0 errors=1']
r=show({'protection':[plex]});assert '1 failed' in r['body'] and 'processed=2' not in r['body']
assert 'processed=2' in r['fullBody']
print('Grouped instructions retain exact references; native job messages, meaningful cleanup totals and Plex failures remain concise')

candidate=['','[Media container updates] CANDIDATE | 1 app(s) | observation,schedule','- qbittorrent; first observed=internal-epoch','  Recorded hold: Candidate observation hold: 6 hour(s); Protected scheduled interval: media_torrent_management; Finish-by buffer before media_internal_long_name']
r=show({'protection':[candidate]});assert 'Candidate stability period; Scheduled work must finish first.' in r['body']
assert 'media_internal_long_name' not in r['body'] and 'media_internal_long_name' in r['fullBody']
print('Candidate holds retain their meaning without clipped internal scheduling diagnostics')

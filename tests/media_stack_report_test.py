"""Native MetaFusion contract fixtures; no Docker, API or application mutations."""
import copy
import datetime as dt
import json
from pathlib import Path
import subprocess
import sys

root=Path(__file__).resolve().parents[1]
reporter=(root/'user_script/media_stack_report.sh').read_text().split("<<'PYWEEKLY'\n",1)[1].split('\nPYWEEKLY\n',1)[0]
now=int(dt.datetime(2026,11,29,4,tzinfo=dt.timezone.utc).timestamp())
def stamp(age=0): return dt.datetime.fromtimestamp(now-age,dt.timezone.utc).isoformat()
def row(key,**changes):
    return dict(finding_id=key*64,status='open',first_seen=stamp(9*86400),last_seen=stamp(100),last_checked_at=stamp(100),reason_code='no_candidate_returned',operation='poster',library='Movies',library_uuid='lib-1',server_id='server-1',plex_rating_key='123',title='Example',mode='kometa',component='core',last_run_id='r1',observations=3,next_action='recheck_on_eligible_scan',evidence={'provider_attempts':[{'provider':'tmdb','status':'empty','candidates':0}]},**changes)
base_row=row('a')
field=copy.deepcopy(base_row);field.update(finding_id='b'*64,operation='field/summary',reason_code='source_missing',evidence={'target_value_present':True,'token':'private-secret','url':'https://example.com/image?token=another-secret'})
fixed=copy.deepcopy(base_row);fixed.update(finding_id='c'*64,status='resolved',resolved_at=stamp(100),resolution='filesystem_verified',recovery_evidence={'provider':'fanart'})
native=dict(schema_version=1,generated_at=stamp(100),run=dict(run_id='r1',status='completed',finished_at=stamp(100),mode='kometa',targeted=False,libraries={'Movies':{'status':'success'}},fields_by_action={'updated':2},artwork_present_by_action={'reused':5},enabled_operations={'metadata':True,'posters':True}),open=[base_row,field],recently_resolved=[fixed],run_history=[])
catalogue=dict(schema=1,lastScanAt=now-10,trackingSince=now-8*86400,issues={},runs=[])
saved=dict(schema=1,scheduleKey='Asia/Singapore/7/11/55',nextDue=now-1,lastCheckedAt=now-10,lastReportAt=now-8*86400)
def report(native_value=native,cat=catalogue,wrapper=None,saved_value=None):
    data=dict(saved=saved if saved_value is None else saved_value,catalogue=cat,gap=False,backlog=False,metafusion=wrapper or {'status':'available','snapshot':native_value})
    return json.loads(subprocess.check_output([sys.executable,'-c',reporter,str(now),'Asia/Singapore','7','11','55','20','false'],input=json.dumps(data).encode()))
r=report()
assert r['send'] and r['metafusionOpen']==2 and r['metafusionResolved']==1
for text in ['PERSISTENT','server=server-1','Plex=123','Provider returned no artwork candidate','target_value_present','existing metadata','filesystem verification','Recommended next step:']:
    assert text in r['body'],text
assert 'private-secret' not in r['fullBody'] and 'another-secret' not in r['fullBody']
assert 'does not establish Plex application' not in r['body'] or 'RESOLVED' in r['body']
skipped=copy.deepcopy(native);skipped['open'][0]['last_run_id']='older'
assert 'Not rechecked in latest run; remains open' in report(skipped)['body']
stale=copy.deepcopy(native);stale['generated_at']=stamp(9*3600);stale['run']['finished_at']=stamp(9*3600)
r=report(stale);assert r['send'] and not r['state']['metafusionEvidenceOk'] and 'historical' in r['body']
broken=copy.deepcopy(native);broken['run']['status']='incomplete'
assert 'incomplete' in report(broken)['body']
r=report(wrapper={'status':'missing; awaiting first producer export'})
assert r['send'] and 'COVERAGE UNVERIFIED' in r['body'] and not r['state']['metafusionEvidenceOk']
future=copy.deepcopy(native);future['schema_version']=3
assert 'unsupported/invalid' in report(future)['body']
r=report(cat=None);assert r['send'] and not r['state']['kometaEvidenceOk'] and r['metafusionOpen']==2
empty=copy.deepcopy(native);empty.update(open=[],recently_resolved=[])
assert not report(empty)['send']
unknown=copy.deepcopy(native);unknown['open'][0]['reason_code']='future_reason'
assert 'future_reason' in report(unknown)['body']
# No loss of native recoveries on a skipped/unchanged run and no repeated old recovery.
old=copy.deepcopy(native);old['recently_resolved'][0]['resolved_at']=stamp(9*86400)
assert report(old)['metafusionResolved']==0
many=copy.deepcopy(native);many['open']=[dict(base_row,finding_id=str(i),title='Item '+str(i),operation='field/'+str(i),evidence={'error_type':'PermissionError','destination':'x'*1500}) for i in range(100)]
cat=copy.deepcopy(catalogue);cat['issues']={'k':dict(id='k',severity='ERROR',message='YAML Error: duplicate key',firstSeen=now-100,lastSeen=now-50,context={},affectedRuns=[],resolvedAt=0)}
r=report(many,cat)
assert '[Kometa]' in r['body'] and '[MetaFusion]' in r['body'] and len(r['body'].encode())<=24000
assert 'Related native findings: 101' in r['body'] and 'Item 99' in r['fullBody']
print('Native identity/evidence/recovery, skipped scopes, stale/missing/unknown schemas, redaction, quiet-empty and shared email budget tests passed')

grouped=copy.deepcopy(native);grouped['open']=[dict(base_row,finding_id=str(i),title='Example '+str(i)) for i in range(100)]
r=report(grouped)
assert 'Related native findings: 101' in r['body'] and 'Example 99' in r['fullBody']
print('Repeated native observations grouped for email without losing individual full-report records')

# Schema 1 adds per-output Plex observations without requiring a version bump.
def observation(output='metadata:item/summary',outcome='confirmed',**changes):
    return dict(server_id='server-1',library_uuid='lib-1',library='Movies',plex_rating_key='123',
                title='Example',output_root='/kometa/.metafusion',output=output,observed=outcome,
                written_at=stamp(7200),checked_at=stamp(100),
                next_eligible_at=None if outcome=='confirmed' else stamp(-7200),**changes)

readback=copy.deepcopy(native)
readback['run']['plex_readback']=[observation(),observation('/kometa/assets/Example/poster.jpg','different'),
                                 observation('metadata:episode:1:2/writer','unverifiable')]
readback['run_history']=[copy.deepcopy(readback['run'])]
r=report(readback)
assert r['metafusionReadback']['recordedChecks']==3
assert r['metafusionReadback']['confirmed']==1 and r['metafusionReadback']['different']==1 and r['metafusionReadback']['unverifiable']==1
assert r['metafusionResolved']==1 # First-time success must not add a recovery.
assert 'metadata:episode:1:2/writer' in r['fullBody'] and 'Next eligible native retry:' in r['fullBody']
assert 'Plex exposed a different value' in r['fullBody'] and 'not a confirmed mismatch' in r['fullBody']

healthy=copy.deepcopy(empty);healthy['run']['plex_readback']=[observation()]
r=report(healthy)
assert not r['send'] and r['metafusionResolved']==0 and r['metafusionReadback']['confirmed']==1
assert 'PLEX READBACK | confirmed' in r['fullBody']
healthy['run']['plex_readback']=[]
r=report(healthy);assert not r['send'] and 'Empty/missing observations do not prove every output reached Plex' in r['body']
r=report(empty);assert not r['metafusionReadback']['exported'] and 'not exported by latest producer' in r['body']

individual=copy.deepcopy(native)
summary=copy.deepcopy(fixed);summary.update(operation='application/readback/metadata:item/summary',resolution='confirmed',recovery_evidence=observation())
poster=copy.deepcopy(base_row);poster.update(operation='application/readback//kometa/assets/Example/poster.jpg',reason_code='unverifiable',next_action='verify_application',evidence=observation('/kometa/assets/Example/poster.jpg','unverifiable'))
individual.update(open=[poster],recently_resolved=[summary])
individual['run']['plex_readback']=[observation(),poster['evidence']]
r=report(individual)
assert r['metafusionOpen']==1 and r['metafusionResolved']==1
for text in ('Exact Plex output: /kometa/assets/Example/poster.jpg','MetaFusion owns retry timing','Other fields/artwork remain independently tracked','not a confirmed mismatch'):
    assert text in r['fullBody'],text

malformed=copy.deepcopy(readback)
malformed['run']['plex_readback']=[dict(observation(),checked_at='bad-time'),observation(outcome='future-outcome')]
malformed['run_history']=[]
r=report(malformed)
assert r['metafusionOpen']==2 and not r['state']['metafusionEvidenceOk']
assert r['metafusionReadback']['invalid']==1 and r['metafusionReadback']['unknown']==1
assert 'Other valid findings and observations were retained' in r['body']
malformed['run']['plex_readback']={}
assert report(malformed)['metafusionOpen']==2

separate=copy.deepcopy(healthy)
separate['run']['plex_readback']=[observation(),dict(observation(),output_root='/other-kometa/.metafusion')]
assert report(separate)['metafusionReadback']['recordedChecks']==2
conflict=copy.deepcopy(healthy)
conflict['run']['plex_readback']=[observation(),dict(observation(),observed='different')]
r=report(conflict)
assert r['metafusionReadback']['confirmed']==0 and r['metafusionReadback']['unknown']==1 and r['send']
older=copy.deepcopy(healthy);older['run']['plex_readback']=[dict(observation(),written_at=stamp(10*86400),checked_at=stamp(9*86400))]
assert report(older)['metafusionReadback']['recordedChecks']==0
secret=copy.deepcopy(healthy);secret['run']['plex_readback']=[dict(observation(),output='https://example.com/poster?token=readback-secret')]
assert 'readback-secret' not in report(secret)['fullBody']
unidentified=copy.deepcopy(healthy);unidentified['run']['plex_readback']=[dict(observation(),plex_rating_key=None)]
assert report(unidentified)['metafusionReadback']['confirmed']==0 and report(unidentified)['metafusionReadback']['invalid']==1
plex_mode=copy.deepcopy(healthy);plex_mode['run'].update(mode='plex',plex_readback=[])
assert 'not applicable to native Plex mode' in report(plex_mode)['body'] and not report(plex_mode)['send']
print('Optional per-output readback, history deduplication, future retry times, independent recovery, legacy exports, malformed/unknown evidence and quiet confirmations passed')

# Native outbox replay may publish checks older than the last weekly report.
delayed=copy.deepcopy(empty)
late=observation(sequence=91)
late.update(written_at=stamp(12*86400),checked_at=stamp(11*86400))
delayed['run']['plex_readback']=[late]
recovered=copy.deepcopy(fixed)
recovered.update(first_seen=stamp(13*86400),operation='application/readback/'+late['output'],resolution='confirmed',
                 resolved_at=late['checked_at'],last_checked_at=late['checked_at'],recovery_evidence=late)
delayed['recently_resolved']=[recovered]
r=report(delayed)
assert r['metafusionReadback']['recordedChecks']==1 and r['metafusionReadback']['historicalChecks']==1
assert r['metafusionResolved']==1 and 'Historical check newly published' in r['fullBody']
assert len(r['state']['metafusionReadbackDelivered'])==1 and len(r['state']['metafusionResolutionsDelivered'])==1
acknowledged=copy.deepcopy(r['state']);acknowledged['nextDue']=now-1
repeat=report(delayed,saved_value=acknowledged)
assert repeat['metafusionReadback']['recordedChecks']==0 and repeat['metafusionResolved']==0
# Preview/ordinary checks propose no ledger advancement before the due report.
not_due=copy.deepcopy(saved);not_due['nextDue']=now+3600
r=report(delayed,saved_value=not_due)
assert not r['due'] and 'metafusionReadbackDelivered' not in r['state']
# A restored/replaced DB may reuse sequence numbers; exact output identity still differs.
replacement=copy.deepcopy(delayed);replacement['run']['plex_readback'][0]['plex_rating_key']='different-id'
assert report(replacement,saved_value=acknowledged)['metafusionReadback']['recordedChecks']==1

coverage=copy.deepcopy(empty)
coverage['run']['extraction_coverage']={'Movies':dict(fields={'verified':10,'previously_verified':20,'source_missing':2,'never_checked':3},
    posters={'verified':1,'previously_verified':5,'local_missing':1,'policy_protected':2,'deferred':1},unknown_child_inventories=2,managed_files_sampled=8)}
r=report(coverage)
assert 'previously verified=20' in r['body'] and 'managed files sampled=8' in r['body']
assert 'not a complete filesystem scan' in r['body'] and not r['send']
assert r['metafusionExtractionCoverage']['Movies']['unknown_child_inventories']==2
coverage['run']['extraction_coverage']['Bad']={'fields':{},'posters':{},'unknown_child_inventories':False,'managed_files_sampled':-1}
r=report(coverage)
assert r['send'] and not r['state']['metafusionEvidenceOk'] and 'Movies' in r['metafusionExtractionCoverage']
managed=copy.deepcopy(empty)
managed['open']=[dict(base_row,operation='managed_file/season 2 poster',reason_code='local_missing',evidence={'destination':'/assets/Show/Season02.jpg'})]
r=report(managed)
assert 'does not distinguish every case or prove a repair was queued' in r['body'] and 'Exact queue status/deadline is not exported' in r['body']
managed['open']=[];managed['recently_resolved']=[dict(fixed,operation='managed_file/season 2 poster',resolution='verified')]
assert 'does not prove a repair was performed' in report(managed)['body']
print('Durable delayed readbacks/recoveries, acknowledgment-only tracking, sequence reuse, extraction coverage and truthful native managed-file repair presentation passed')

r=report(native)
assert r['body'].count('[MetaFusion] Example')==1
assert 'source_missing' in r['body'] and 'no_candidate_returned' in r['body'] and 'RESOLVED' in r['body']
separate=copy.deepcopy(native);separate['open'][1]['plex_rating_key']='456'
r=report(separate);assert r['body'].count('[MetaFusion] Example')==2
print('MetaFusion same-item fields/artwork and mixed outcomes share one header; different exact Plex IDs remain separate')

# Compact v2 publishes truthful totals without requiring removed detail arrays.
compact={k:v for k,v in native.items() if k not in ('open','recently_resolved','run_history')}
compact.update(schema_version=2,kind='summary',open_count=17,open_by_reason={'source_missing':16,'ownership_collision':1},provider_field_gaps=16,issue_groups={'ownership_collision':{'count':1,'examples':['exact-native-id']}})
r=report(compact)
assert r['metafusionOpen']==17 and r['metafusionResolved']==0 and r['state']['metafusionEvidenceOk']
assert '17 open' in r['fullBody'] and 'ownership_collision' in r['body'] and 'exact-native-id' in r['body']
assert 'not included in the compact summary' in r['fullBody']
assert 'metafusionResolutionsDelivered' not in r['state']
zero=copy.deepcopy(compact);zero.update(open_count=0,open_by_reason={},issue_groups={},provider_field_gaps=0)
assert not report(zero)['send']
bad=copy.deepcopy(compact);bad['open_count']=0
assert not report(bad)['state']['metafusionEvidenceOk']
bad=copy.deepcopy(compact);bad['open_count']=True
assert not report(bad)['state']['metafusionEvidenceOk']
# Diagnostic exports wrap arrays under data and may be exported after the run.
detail=copy.deepcopy(native);detail['generated_at']=stamp(0)
r=report({'schema_version':1,'report_type':'findings','data':detail})
assert r['metafusionOpen']==2 and r['metafusionResolved']==1 and r['state']['metafusionEvidenceOk']
kept=copy.deepcopy(saved);kept['metafusionResolutionsDelivered']={'prior-native-recovery':now-1000}
r=report(compact,saved_value=kept)
assert r['state']['metafusionResolutionsDelivered']==kept['metafusionResolutionsDelivered']
print('Compact summary counts, grouped reasons, quiet zero, malformed counts, detailed data envelope and retained recovery tracking passed')

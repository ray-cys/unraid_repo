"""Compact MetaFusion reporting contract; no Docker/API/application mutations."""
import copy
import datetime as dt
import json
from pathlib import Path
import subprocess
import sys

root=Path(__file__).resolve().parents[1]
reporter=(root/'user_script/media_stack_report.sh').read_text().split("<<'PYWEEKLY'\n",1)[1].split('\nPYWEEKLY\n',1)[0]
now=int(dt.datetime(2026,12,2,4,tzinfo=dt.timezone.utc).timestamp())
def stamp(age=0): return dt.datetime.fromtimestamp(now-age,dt.timezone.utc).isoformat()
native=dict(schema_version=2,kind='summary',generated_at=stamp(100),open_count=17,
    open_by_reason={'source_missing':16,'ownership_collision':1},provider_field_gaps=16,
    issue_groups={'source_missing':{'count':16,'examples':['field-id']},'ownership_collision':{'count':1,'examples':['owner-id']}},
    run=dict(run_id='r1',status='completed',finished_at=stamp(100),mode='kometa',
        changes={'new':1,'persistent':16,'resolved':3,'not_rechecked':0},libraries={'Movies':{'status':'success'}},
        fields_by_action={'updated':2},artwork_present_by_action={'reused':5},enabled_operations={'metadata':True,'posters':True}))
catalogue=dict(schema=1,lastScanAt=now-10,trackingSince=now-8*86400,issues={},runs=[])
saved=dict(schema=1,scheduleKey='Asia/Singapore/7/11/55',nextDue=now-1,lastCheckedAt=now-10,lastReportAt=now-8*86400)
def report(value=native,cat=catalogue,wrapper=None,state=saved):
    data=dict(saved=state,catalogue=cat,gap=False,backlog=False,metafusion=wrapper or {'status':'available','snapshot':value})
    return json.loads(subprocess.check_output([sys.executable,'-c',reporter,str(now),'Asia/Singapore','7','11','55','20','false'],input=json.dumps(data).encode()))
r=report()
assert r['send'] and r['metafusionOpen']==17 and r['state']['metafusionEvidenceOk']
assert r['metafusionChanges']['resolved']==3 and r['resolved']==0
for text in ('17 open','source_missing','ownership_collision','owner-id','not weekly totals','provider field gaps=16'):
    assert text in r['fullBody'],text
assert 'metafusionResolved' not in r and 'metafusionReadback' not in r
zero=copy.deepcopy(native);zero.update(open_count=0,open_by_reason={},issue_groups={},provider_field_gaps=0)
assert not report(zero)['send'] # Latest-run resolved count alone does not send all-clear email.
for key,value in [('schema_version',1),('schema_version',3),('kind','detail'),('open_count',True),('open_count',0),('provider_field_gaps',18),('open_by_reason',[]),('issue_groups',[])]:
    bad=copy.deepcopy(native);bad[key]=value
    result=report(bad)
    assert result['send'] and not result['state']['metafusionEvidenceOk'],(key,value)
assert not report({'data':native})['state']['metafusionEvidenceOk']
bad=copy.deepcopy(native);bad['issue_groups']['source_missing']['examples']=[5]
assert not report(bad)['state']['metafusionEvidenceOk']
bad=copy.deepcopy(native);bad['run']['changes']['resolved']=-1
assert not report(bad)['state']['metafusionEvidenceOk']
for field in ('generated_at','finished_at'):
    bad=copy.deepcopy(native)
    if field=='generated_at':bad[field]=stamp(-1000)
    else:bad['run'][field]=stamp(-1000)
    assert not report(bad)['state']['metafusionEvidenceOk']
stale=copy.deepcopy(native);stale['generated_at']=stale['run']['finished_at']=stamp(9*3600)
assert 'historical' in report(stale)['body'] and not report(stale)['state']['metafusionEvidenceOk']
bad=copy.deepcopy(native);bad['run']['status']='incomplete'
assert 'incomplete' in report(bad)['body']
assert not report(wrapper={'status':'missing'})['state']['metafusionEvidenceOk']
unknown=copy.deepcopy(native);unknown.update(open_count=1,open_by_reason={'future_reason':1},provider_field_gaps=0,issue_groups={'future_reason':{'count':1,'examples':['future-id']}})
assert 'future_reason' in report(unknown)['body']
# New state is built from current fields, without retaining obsolete tracking.
state={**saved,'obsoleteTracking':{'unused':'value'}}
assert 'obsoleteTracking' not in report(state=state)['state']
# Native current-run coverage remains supported independently of detailed arrays.
covered=copy.deepcopy(native)
covered['run']['extraction_coverage']={'Movies':{'fields':{'verified':2},'posters':{'source_missing':1},'managed_files_sampled':3,'unknown_child_inventories':0}}
r=report(covered)
assert r['metafusionExtractionCoverage']['Movies']['fields']['verified']==2
# One broken producer cannot hide Kometa's actionable findings.
cat=copy.deepcopy(catalogue);cat['issues']={'k':dict(id='k',severity='ERROR',message='YAML Error: duplicate key',firstSeen=now-100,lastSeen=now-50,context={},affectedRuns=[],resolvedAt=0)}
r=report({'schema_version':1},cat)
assert '[Kometa]' in r['body'] and '[MetaFusion]' in r['body']
print('Compact-only schema/counts, grouped unknown reasons, latest-run changes, quiet healthy, malformed/stale coverage, extraction coverage and producer isolation passed')
# Movement is weekly evidence, not a second torrent notifier or physical allocation claim.
data=dict(saved=saved,catalogue=catalogue,gap=False,backlog=False,metafusion={'status':'available','snapshot':native},torrentMovement={'status':'available','snapshot':{'trackingSince':now-8*86400,'runs':[{'id':'r','epoch':now-60,'files':2,'bytes':1073741824,'replacedDestinationBytes':2147483648,'status':'OK','partialTransferUncounted':False}]}})
def movement_report():
    return json.loads(subprocess.check_output([sys.executable,'-c',reporter,str(now),'Asia/Singapore','7','11','55','20','false'],input=json.dumps(data).encode()))
m=movement_report()
assert 'Completed transfers: 2 file(s), 1.00 GiB' in m['body'] and '-1.00 GiB' in m['body']
assert 'physical allocation may differ' in m['body'] and m['send']
data['torrentMovement']['snapshot']['runs'][0]['partialTransferUncounted']=True
assert 'Coverage is partial' in movement_report()['body']
data['torrentMovement']['snapshot']['runs'][0]['bytes']='invalid'
assert 'receipt invalid' in movement_report()['body']
print('Weekly movement totals, negative logical growth and incomplete/invalid coverage passed')

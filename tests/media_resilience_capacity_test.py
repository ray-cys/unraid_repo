"""Actual embedded worker statistics; no decoding, APIs or filesystem mutations."""
import copy, time, types
from pathlib import Path
s=(Path(__file__).resolve().parents[1]/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('worker');exec(compile(s,'worker','exec'),m.__dict__);m.emit=lambda _:None
now=int(time.time())
a=m.Audit.__new__(m.Audit)
a.cfg={'sampling':True,'mode':'scan','targeted':False,'recheckDays':180,'invocationBudgetSeconds':7200,'budgetSeconds':7100,'invocationId':'regular','runsPerWeek':3,'toolset':{}}
a.state={'files':{'movies/a.mkv':{'duration':100,'offset':0,'sample':{'verifiedAt':now}}},'resolved':[],'runs':[],
 'capacityRuns':[{'invocationId':str(i),'sampling':True,'budgetSeconds':7200,'sampleFilesPassed':10,'segmentsPassed':0,'finishedAt':now-i-100} for i in (1,2)]}
a.stats={'sampleFilesPassed':10,'segmentsPassed':0};a.initial_progress={};a.runEpoch=now-60;a.progress_counts=lambda:None;a.checkpoint=lambda *_:None
m.STOP='';a.finish()
assert a.state['capacityRuns'][-1]['sampling'] is True
assert a.state['capacity']['samples']==3 and a.state['capacity']['measuredSampleFilesPerWeek']==30
before=copy.deepcopy(a.state['capacityRuns']);a.cfg.update(mode='priority',targeted=True,invocationId='short');a.stats={'sampleFilesPassed':0,'segmentsPassed':0};a.finish()
assert a.state['capacityRuns']==before
print('Complete sampling history, native weekly cadence, and short-worker exclusion passed')

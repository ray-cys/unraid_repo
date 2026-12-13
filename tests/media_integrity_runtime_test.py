"""Queue fairness, quiet sampling, import scope and replacement circuit policies."""
from pathlib import Path
import copy,io,time,types
from unittest.mock import patch
root=Path(__file__).resolve().parents[1]
source=(root/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('runtime');exec(compile(source,'worker','exec'),m.__dict__)
now=int(time.time());cfg={'sampling':True,'targeted':False,'libraries':['movies','series'],'recheckDays':180,'newImports':{'movies/new.mkv':{'fileId':1,'importedAt':now-600}}}
e={'identity':['1','2','3','4','5'],'observedAt':now-10,'issue':{'kind':'unverified_decoder_warning'}}
assert m.sample_lane(cfg,'movies/new.mkv',e)
for kind in ('decode_error','read_error','intermittent_error','unverified_prior_decoder_evidence'):
 bad=copy.deepcopy(e);bad['issue']['kind']=kind;assert not m.sample_lane(cfg,'movies/new.mkv',bad)
assert m.sample_lane(dict(cfg,targeted=True),'movies/new.mkv',e)
assert not m.sample_lane(dict(cfg,targeted=True),'movies/other.mkv',e)
assert not m.sample_lane(dict(cfg,deepPriority=['movies/new.mkv']),'movies/new.mkv',e)
# Exactly one queue build; other files do not need rebuilding after a unit.
a=types.SimpleNamespace(cfg=cfg,state={'files':{'movies/new.mkv':copy.deepcopy(e),'series/old.mkv':dict(e,observedAt=now-900000)}},found={'movies/new.mkv','series/old.mkv'},stats={})
a.formula1_followup=lambda p,e:False
q=m.IntegrityQueues(a);p,lane=q.pop();assert p=='movies/new.mkv' and lane=='imports'
q.spent[lane]+=30;q.put(p);other,lane=q.pop();assert other=='series/old.mkv' and lane=='baseline'
assert a.stats['queueBuilds']==1
# GPU whole-run totals cannot be replaced by the last per-file fallback; an
# actual current driver/device failure must remain visible.
stats={'gpuVideoRangesPassed':10,'gpuStatus':'unverified_acceleration','gpuFallbacks':2};m.gpu_summary(stats)
assert stats['gpuStatus']=='available_with_fallbacks' and stats['gpuRunSummary']['hardwareVideoRanges']==10
stats['gpuStatus']='unavailable';m.gpu_summary(stats);assert stats['gpuStatus']=='unavailable'
# Matching faults in one series are not an unrelated-title burst.
def failed():return {'identity':['1'],'issue':{'kind':'decode_error','identity':['1'],'lastSeen':now,'evidence':'Error while decoding stream #0:0: invalid NAL'}}
s={'files':{f'series/Show/ep{i}.mkv':failed() for i in range(3)},'toolchainChangedAt':now-60}
assert not m.replacement_circuit(s,now)['active']
s['files']={f'movies/Title{i}/film.mkv':failed() for i in range(3)}
s['replacementCircuit']=m.replacement_circuit(s,now);assert s['replacementCircuit']['active']
assert m.replacement_circuit(s,now+8*86400)['active'] # no automatic expiry into uncertain grabs
s['files']={};assert not m.replacement_circuit(s,now+8*86400)['active']
# Benchmark approval expires with time, changed toolchains, low RAM or controls.
real_open=open
profile={'approvedWorkers':2,'at':now,'fingerprint':'same','complete':True,'speedup':1.3,'files':4,'phases':[{'workers':n,'files':4} for n in (1,2,2,1)]}
with patch('builtins.open',side_effect=lambda path,*a,**k:io.StringIO('MemAvailable: 16000000 kB\n') if path=='/proc/meminfo' else real_open(path,*a,**k)):
 assert m.selected_workers({'benchmarkFingerprint':'same'},{'workerBenchmark':profile})==2
with patch('builtins.open',side_effect=lambda path,*a,**k:io.StringIO('MemAvailable: 16000000 kB\n') if path=='/proc/meminfo' else real_open(path,*a,**k)):
 assert m.selected_workers({'benchmarkFingerprint':'different'},{'workerBenchmark':profile})==1
with patch('builtins.open',return_value=io.StringIO('MemAvailable: 100000 kB\n')):
 assert m.selected_workers({'benchmarkFingerprint':'same'},{'workerBenchmark':profile})==1
print('Queue fairness, targeted import samples, quiet limitations, GPU reporting, latched replacement circuit and benchmark admission passed')

assert m.quiet_limitation("intermittent_error", "Initial failure not reproduced by normal verification")

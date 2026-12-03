"""Bounded pause control never advances incomplete ranges or creates corruption."""
from pathlib import Path
import contextlib,copy,io,json,tempfile,types,time,threading,sys,uuid
R=Path(__file__).resolve().parents[1];s=(R/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('pause');exec(compile(s,'worker','exec'),m.__dict__)
# An active subprocess is stopped promptly by pause; its output earns no credit.
if sys.platform=='darwin':m.resource.setrlimit=lambda *a:None
m.STOP='';m.CONTROL_MODE='run'
def beat():m.CONTROL_MODE='pause'
r=m.run_process([sys.executable,'-c','import time;time.sleep(10)'],1,4,beat,256)
assert r['stop']=='paused' and r['wall']<3 and m.classify(r)=='paused'
m.CONTROL_MODE='run';m.GPU_ACTIVE=True;m.GPU_ALLOWED=True
def gpu_beat():m.GPU_ALLOWED=False
r=m.run_process([sys.executable,'-c','import time;time.sleep(10)'],1,4,gpu_beat,256)
assert r['stop']=='gpu_yield' and r['wall']<3
m.GPU_ACTIVE=False
with tempfile.TemporaryDirectory() as d:
 p=Path(d).resolve();(p/'movies').mkdir();(p/'movies/a.mkv').write_bytes(b'fixture')
 cfg=dict(root=str(p),hostRoot='/media',libraries=['movies'],mode='scan',budgetSeconds=3,maxStateBytes=1000000,segmentSeconds=30,segmentWallSeconds=2,fileSliceSeconds=2,recheckDays=180,settleSeconds=0,threads=4,memoryMiB=256,toolset='test')
 # Memory-only progress follows the same invocation across a worker restart.
 cfg['invocationId']='one';cfg['invocationEpoch']=int(time.time())
 a=m.Audit(cfg,{'schema':1,'files':{}});a.run_paths['sampled'].add('movies/a.mkv');a.stats['sampleRangesPassed']=3
 with contextlib.redirect_stdout(io.StringIO()):a.checkpoint(True)
 b=m.Audit(cfg,copy.deepcopy(a.state));assert b.run_paths['sampled']=={'movies/a.mkv'} and b.stats['sampleRangesPassed']==3 and b.runEpoch==a.runEpoch
 cfg2=copy.deepcopy(cfg);cfg2['invocationId']='two';c=m.Audit(cfg2,copy.deepcopy(a.state));assert not c.run_paths['sampled']
 # Control reduction takes effect without changing Docker configuration.
 token=str(uuid.uuid4());control=Path('/tmp/media-integrity-audit.'+token+'.control.json')
 try:
  cfg['controlToken']=token;cfg['budgetSeconds']=10;a=m.Audit(cfg,{'schema':1,'files':{}})
  control.write_text(json.dumps({'mode':'pause','threads':1}));m.CONTROL_MODE='run';m.STOP=''
  def resume():time.sleep(.15);control.write_text(json.dumps({'mode':'run','threads':1}))
  t=threading.Thread(target=resume);t.start()
  with contextlib.redirect_stdout(io.StringIO()):assert a.wait_slot()
  t.join();assert a.control_threads==1 and a.stats['pauseWallSeconds']>=.1,(a.control_threads,a.stats['pauseWallSeconds'],m.CONTROL_MODE)
  # Missing/unverifiable control cannot permit new work past the deadline.
  control.unlink();a.control_checked=-float("inf");a.deadline=time.monotonic()+.05
  with contextlib.redirect_stdout(io.StringIO()):assert not a.wait_slot()
 finally:control.unlink(missing_ok=True)
print('Active-process pause, bounded resume, resource reduction and same-invocation proof/deduplication passed')

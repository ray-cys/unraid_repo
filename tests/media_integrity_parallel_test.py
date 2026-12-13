"""Linux isolated readers merge exact-file proof and reap cancelled decoders."""
from pathlib import Path
import contextlib,copy,io,json,os,tempfile,time,types
root=Path(__file__).resolve().parents[1]
s=(root/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('parallel');exec(compile(s,'worker','exec'),m.__dict__)
if not Path('/proc/self').exists():print('Linux reader isolation fixture requires /proc');raise SystemExit()
with tempfile.TemporaryDirectory() as d:
 p=Path(d).resolve();(p/'movies').mkdir();state={'schema':1,'files':{}}
 for name in ('a','b'):
  path=p/'movies'/f'{name}.mkv';path.write_bytes(b'fixture')
  state['files'][f'movies/{name}.mkv']={'identity':m.identity(path.stat()),'verificationPolicy':2,'offset':0,'verifiedAt':0,'probeAt':int(time.time()),'duration':120,'video':[0],'audio':[],'codecs':['h264'],'streamDetails':[{'index':0,'type':'video','codec':'h264','default':True}],'timelinePolicy':1,'notBefore':0}
 cfg=dict(root=str(p),hostRoot='/media',libraries=['movies'],mode='scan',budgetSeconds=30,maxStateBytes=64*1024*1024,segmentSeconds=600,segmentWallSeconds=10,fileSliceSeconds=10,recheckDays=180,settleSeconds=0,threads=2,memoryMiB=1024,toolset='fixture',sampling=True,sampleSeconds=10,sampleFileWallSeconds=10)
 def run(args,fd,seconds,beat,memory):
  length=float(args[args.index('-t')+1]);return dict(code=0,out=f'frame=100\nout_time_us={int(length*1000000)}\n',err='',stop='',wall=.01)
 original=m.run_process;m.run_process=run;m.STOP='';m.CONTROL_MODE='run';a=m.Audit(cfg,copy.deepcopy(state))
 with contextlib.redirect_stdout(io.StringIO()):r,elapsed=m.isolated_samples(a,list(state['files']))
 assert len(r)==2 and len(a.run_paths['sampled'])==2
 assert all(e['sample']['verifiedAt']>0 and e['verifiedAt']==0 for e in a.state['files'].values())
 assert a.stats['sampleRangesPassed']==6
 # Changing the parent/source version prevents stale child credit.
 for path,e in a.state['files'].items():assert e['identity']==m.identity((p/path).stat())
 def slow(args,fd,seconds,beat,memory):
  program='import os,time;open('+repr(str(p/'child-pids'))+',"a").write(str(os.getpid())+"\\n");time.sleep(30)'
  return original(['python3','-c',program],fd,seconds,beat,memory)
 m.run_process=slow;m.STOP='';a=m.Audit(cfg,copy.deepcopy(state));start=time.monotonic()
 def cancel():
  if time.monotonic()-start>.5:m.STOP='fixture cancellation'
 a.beat=cancel
 with contextlib.redirect_stdout(io.StringIO()):r,elapsed=m.isolated_samples(a,list(state['files']))
 assert elapsed<10
 if (p/'child-pids').exists():
  for pid in (p/'child-pids').read_text().splitlines():
   try:os.kill(int(pid),0);raise AssertionError('Orphaned decoder')
   except ProcessLookupError:pass
 assert all(not (e.get('sample') or {}).get('verifiedAt') for e in a.state['files'].values())
print('Parallel exact-file sample merging, separate full proof, cancellation and orphan-free decoder cleanup passed')

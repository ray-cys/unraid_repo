"""Benchmark compares isolated readers without crediting production coverage."""
from pathlib import Path
import contextlib,copy,io,tempfile,time,types
root=Path(__file__).resolve().parents[1]
s=(root/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('benchmark');exec(compile(s,'worker','exec'),m.__dict__)
if not Path('/proc/self').exists():print('Linux benchmark fixture requires /proc');raise SystemExit()
with tempfile.TemporaryDirectory() as d:
 p=Path(d).resolve();(p/'movies').mkdir();state={'schema':1,'files':{}}
 for index in range(4):
  f=p/'movies'/f'{index}.mkv';f.write_bytes(b'fixture'+bytes(index))
  state['files'][f'movies/{index}.mkv']={'identity':m.identity(f.stat()),'verificationPolicy':2,'offset':0,'verifiedAt':0,'probeAt':int(time.time()),'duration':120,'video':[0],'audio':[],'codecs':['h264'],'streamDetails':[{'index':0,'type':'video','codec':'h264','default':True}],'timelinePolicy':1,'notBefore':0}
 cfg=dict(root=str(p),hostRoot='/media',libraries=['movies'],mode='benchmark',budgetSeconds=60,maxStateBytes=64*1024*1024,segmentSeconds=600,segmentWallSeconds=10,fileSliceSeconds=10,recheckDays=180,settleSeconds=0,threads=2,memoryMiB=1024,toolset='fixture',sampling=True,sampleSeconds=30,sampleFileWallSeconds=10,benchmarkFingerprint='fixture')
 def run(args,fd,seconds,beat,memory):
  length=float(args[args.index('-t')+1]);return dict(code=0,out=f'frame=100\nout_time_us={int(length*1000000)}\n',err='',stop='',wall=.01)
 m.run_process=run;m.STOP='';m.CONTROL_MODE='run';a=m.Audit(cfg,copy.deepcopy(state));a.checkpoint=lambda *a,**k:None
 before=copy.deepcopy(a.state['files'])
 with contextlib.redirect_stdout(io.StringIO()):profile=m.benchmark_workers(a,False)
 assert a.stats['targeted'] is True
 assert profile['complete'] and [r['workers'] for r in profile['phases']]==[1,2,2,1]
 assert a.state['files']==before and profile['approvedWorkers'] in (1,2) and all(r['files']==4 for r in profile['phases'])
print('Balanced one/two-reader comparison preserves file coverage and requires complete measured phases')

"""Sampling proof is separate from deep/replacement proof; fixture media only."""
from pathlib import Path
import base64,contextlib,copy,gzip,io,json,tempfile,types,time,os
R=Path(__file__).resolve().parents[1]
s=(R/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('sampling');exec(compile(s,'worker','exec'),m.__dict__)
with tempfile.TemporaryDirectory() as d:
 p=Path(d).resolve();(p/'movies').mkdir();(p/'series').mkdir()
 for name in ('movies/a.mkv','movies/b.mkv','series/c.mkv'):(p/name).write_bytes(b'fixture')
 cfg=dict(root=str(p),hostRoot='/media',libraries=['movies','series'],mode='scan',budgetSeconds=30,maxStateBytes=64*1024*1024,segmentSeconds=600,segmentWallSeconds=30,fileSliceSeconds=10,recheckDays=180,settleSeconds=0,threads=4,memoryMiB=2048,toolset='test',sampling=True,sampleSeconds=30,sampleFileWallSeconds=10)
 seeks=[];maps=[];fail=False;duration=3600
 def run(args,fd,seconds,beat,memory):
  if args[0]=='ffprobe':return dict(code=0,out=json.dumps({'format':{'duration':duration},'streams':[{'index':0,'codec_type':'video','codec_name':'h264','disposition':{'default':1}},{'index':1,'codec_type':'audio','codec_name':'aac','disposition':{'default':1}},{'index':2,'codec_type':'audio','codec_name':'aac'}]}),err='',stop='',wall=.01)
  seeks.append(float(args[args.index('-ss')+1]));maps.append([args[i+1] for i,v in enumerate(args) if v=='-map'])
  if fail:return dict(code=1,out='',err='Unknown future decoder message',stop='',wall=.01)
  length=float(args[args.index('-t')+1]);return dict(code=0,out=f'frame=100\nout_time_us={int(length*1000000)}\n',err='',stop='',wall=.01)
 m.run_process=run
 def execute(state,config=cfg):
  m.STOP='';m.CONTROL_MODE='run';a=m.Audit(config,copy.deepcopy(state))
  with contextlib.redirect_stdout(io.StringIO()):a.execute()
  return a
 a=execute({'schema':1,'files':{}})
 assert a.stats['sampleFilesPassed']==3 and a.stats['sampleRangesPassed']==9
 assert a.stats['cyclesCompleted']==0 and a.stats['segmentsPassed']==0
 assert all(e['verifiedAt']==0 and len(e['sample']['passed'])==3 for e in a.state['files'].values())
 assert all(v==['0:0','0:1'] for v in maps) # primary audio/video only
 assert min(seeks)==0 and max(seeks)>3500
 n=len(seeks);b=execute(a.state);assert len(seeks)==n and b.stats['sampleFilesPassed']==0
 # File changes invalidate samples, retaining other files' durable credit.
 (p/'movies/a.mkv').write_bytes(b'new version')
 c=execute(a.state);assert c.stats['sampleFilesPassed']==1
 # Sample expiry rotates interior positions, not a new claim of full coverage.
 old=copy.deepcopy(c.state)
 for e in old['files'].values():e['sample']['verifiedAt']=int(time.time())-181*86400
 before=old['files']['movies/a.mkv']['sample']['plan'];d2=execute(old)
 assert d2.state['files']['movies/a.mkv']['sample']['plan']!=before
 # Unknown sample failures remain unverified and cannot authorize replacement.
 fail=True;e=execute({'schema':1,'files':{}})
 assert e.stats['sampleFilesPassed']==0 and all(not (f.get('issue') or {}).get('confirmed') for f in e.state['files'].values())
 fail=False
 # Imported replacement priority bypasses sampling and requires all-stream deep proof.
 deep=copy.deepcopy(cfg);deep.update(targeted=True,recoveryPriority=['movies/a.mkv']);duration=10
 f=execute({'schema':1,'files':{}},deep)
 assert f.stats['cyclesCompleted']==1 and f.stats['sampleFilesPassed']==0
 # Importer follow-ups use deep verification without adding an Arr recovery.
 follow=copy.deepcopy(cfg);follow['formula1Followups']={'series/c.mkv':int(time.time())}
 resume=execute({'schema':1,'files':{}},follow)
 assert resume.state['files']['series/c.mkv']['verifiedAt']>0
 assert resume.stats['cyclesCompleted']==1 and resume.stats['sampleFilesPassed']==2
 # A late sample failure must not make a successful tail recheck count as full
 # coverage. Review the failing interval then decode the missing prefix as well.
 duration=3600;seeks.clear();review=copy.deepcopy(a.state)
 entry=review['files']['movies/a.mkv'];entry['notBefore']=0
 entry['issue']={'kind':'unverified_pipeline_error','stage':'decode','failedRange':{'start':3570,'end':3600},'identity':entry['identity'],'offset':3570}
 # Restore exact identity after the earlier changed-file test.
 entry['identity']=m.identity((p/'movies/a.mkv').stat())
 deep['budgetSeconds']=30
 tail=execute(review,deep)
 assert tail.stats['cyclesCompleted']==1 and any(v==0 for v in seeks),seeks
 assert 'reviewResumeOffset' not in tail.state['files']['movies/a.mkv']
 # Tampered sample progress is rejected rather than credited.
 bad=copy.deepcopy(a.state);bad['files']['movies/a.mkv']['sample']['passed']=[99999]
 try:m.validate_state(bad,cfg);raise AssertionError('invalid progress admitted')
 except ValueError:pass
 print('Broad sampling, exact-file invalidation, unchanged skipping, rotating samples, failure protection and deep replacement proof passed')

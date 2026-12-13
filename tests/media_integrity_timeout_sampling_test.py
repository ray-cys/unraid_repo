"""Resource timeouts preserve partial samples and never authorize replacement."""
from pathlib import Path
import contextlib,copy,io,json,tempfile,time,types
R=Path(__file__).resolve().parents[1]
source=(R/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('timeout_sampling');exec(compile(source,'worker','exec'),m.__dict__)
with tempfile.TemporaryDirectory() as directory:
 root=Path(directory).resolve();(root/'movies').mkdir();file=root/'movies/remux.mkv';file.write_bytes(b'fixture')
 cfg=dict(root=str(root),hostRoot='/media',libraries=['movies'],mode='scan',budgetSeconds=30,maxStateBytes=64*1024*1024,segmentSeconds=600,segmentWallSeconds=30,fileSliceSeconds=10,recheckDays=180,settleSeconds=0,threads=4,memoryMiB=2048,toolset='test',sampling=True,sampleSeconds=30,sampleFileWallSeconds=10)
 timeout=True;lengths=[]
 def run(args,fd,seconds,beat,memory):
  if args[0]=='ffprobe':return dict(code=0,out=json.dumps({'format':{'duration':3600},'streams':[{'index':0,'codec_type':'video','codec_name':'h264','disposition':{'default':1}}]}),err='',stop='',wall=.01)
  length=float(args[args.index('-t')+1]);lengths.append(length)
  if timeout:return dict(code=-9,out='',err='',stop='timeout',wall=.01)
  return dict(code=0,out=f'frame=100\nout_time_us={int(length*1000000)}\n',err='',stop='',wall=.01)
 m.run_process=run
 def execute(state):
  m.STOP='';m.CONTROL_MODE='run';a=m.Audit(cfg,copy.deepcopy(state))
  with contextlib.redirect_stdout(io.StringIO()):a.execute()
  return a
 first=execute({'schema':1,'files':{}});entry=first.state['files']['movies/remux.mkv']
 assert not entry.get('issue') and not entry.get('auditIssue') and entry['verifiedAt']==0
 assert entry['sample']['rangeSeconds']==15 and not entry['sample']['passed']
 assert entry['resourceDeferrals'][-1]['stage']=='sample'
 # Legacy timeouts are resource history, not recovered corruption/full coverage.
 entry['issue']={'kind':'unverified_timeout','confirmed':False,'alertable':True,'evidence':'old timeout'}
 entry['notBefore']=0;timeout=False;lengths.clear()
 resumed=execute(first.state);entry=resumed.state['files']['movies/remux.mkv']
 assert len(entry['sample']['passed'])==3 and entry['verifiedAt']==0
 assert len(lengths)==6 and max(lengths)<=17 # 15 seconds plus seek warm-up
 assert not entry.get('issue') and not resumed.state['resolved']
 # Successful partial coverage survives a later timeout, and does not credit
 # the full planned position until the remaining interval actually passes.
 pending=copy.deepcopy(first.state);e=pending['files']['movies/remux.mkv'];e.pop('issue',None);e['notBefore']=0
 plan=e['sample']['plan'];e['sample']['partial']={format(plan[0],'.3f'):15};e['sample']['passed']=[]
 timeout=True;blocked=execute(pending);e=blocked.state['files']['movies/remux.mkv']
 assert e['sample']['partial'][format(plan[0],'.3f')]==15 and not e['sample']['passed']
 for value in (float('nan'),-1,31):
  bad=copy.deepcopy(pending);bad['files']['movies/remux.mkv']['sample']['partial'][format(plan[0],'.3f')]=value
  try:m.validate_state(bad,cfg);raise AssertionError('invalid partial admitted')
  except ValueError:pass
 print('Timeout deferral, adaptive ranges, durable partial proof and legacy reclassification passed')

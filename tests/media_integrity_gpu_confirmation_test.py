"""Controlled GPU confirmation, CPU veto and driver isolation; no real media/API."""
import contextlib,copy,io,json,tempfile,types
from pathlib import Path
source=(Path(__file__).resolve().parents[1]/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('confirmation');exec(compile(source,'worker','exec'),m.__dict__)
with tempfile.TemporaryDirectory() as directory:
 root=Path(directory).resolve();(root/'movies').mkdir();(root/'movies/a.mkv').write_bytes(b'fixture')
 cfg=dict(root=str(root),hostRoot='/media',libraries=['movies'],mode='scan',budgetSeconds=180,maxStateBytes=1048576,segmentSeconds=30,segmentWallSeconds=30,fileSliceSeconds=90,recheckDays=180,settleSeconds=0,threads=2,memoryMiB=2048,toolset='test',gpuEnabled=True,targeted=True,recoveryPriority=['movies/a.mkv'],evidencePaths=['movies/a.mkv'])
 mode='both_fail'
 def result(code=0,err='',length=30,stop=''):
  return dict(code=code,out=f'frame=100\nout_time_us={int(length*1e6)}\n',err=err,stop=stop,wall=.001)
 def run(args,fd,seconds,beat,memory):
  if args[0]=='python3':return dict(code=0,out=json.dumps(['VAProfileH264High','VAProfileHEVCMain','VAProfileHEVCMain10']),err='',stop='',wall=.001)
  if args[0]=='ffprobe':return dict(result(),out=json.dumps({'format':{'duration':60},'streams':[{'index':0,'codec_type':'video','codec_name':'h264','pix_fmt':'yuv420p','disposition':{'default':1}}]}))
  if 'lavfi' in args:return result()
  length=float(args[args.index('-t')+1]);gpu='-hwaccel' in args;normal='-xerror' not in args
  if args[args.index('-i')+1].endswith('control.mkv'):
   return result(1,'[error] libva error: driver failed',length) if mode=='bad_control' else result(0,'[info] Video: wrapped_avframe, vaapi(tv)',length)
  if gpu:
   if mode=='driver':return result(1,'[error] GPU reset failed',length)
   if mode=='gpu_passes':return result(0,'[info] Video: wrapped_avframe, vaapi(tv)',length)
   return result(1,'[info] Video: wrapped_avframe, vaapi(tv)\n[error] Invalid NAL unit, error while decoding',length)
  if normal and mode=='cpu_passes':return result(0,'',length)
  if normal and mode=='cpu_unavailable':return result(1,'Cannot allocate memory',length)
  return result(1,'Invalid NAL unit, error while decoding',length)
 m.run_process=run;m.Audit.gpu_devices=lambda self:['/dev/dri/renderD128']
 def execute(state=None,epoch=100):
  m.GPU_ALLOWED=True;m.STOP='';m.CONTROL_MODE='run'
  a=m.Audit(cfg,copy.deepcopy(state or {'schema':1,'files':{}}));a.runEpoch=epoch
  with contextlib.redirect_stdout(io.StringIO()):a.execute()
  return a,a.state['files']['movies/a.mkv']
 a,e=execute();assert e['issue']['confirmedRuns']==1 and e['issue']['confirmationBackends']==['cpu+intel-vaapi']
 b,e=execute(a.state,200);assert e['issue']['confirmedRuns']==2
 mode='driver';mixed,e=execute(a.state,200);assert e['issue']['confirmedRuns']==1 and e['auditIssue']['kind']=='unverified_stream_confirmation'
 mode='both_fail';resumed,e=execute(mixed.state,300);assert e['issue']['confirmedRuns']==2 and not e.get('auditIssue')
 for mode in ('cpu_passes','gpu_passes'):
  a,e=execute();assert not (e.get('issue') or {}).get('confirmed')
  fd=a.open_file('movies/a.mkv',e)
  try:
   args=a.decode_args(fd,0,30,e['streamDetails']);outcome,_,key=a.normal_confirmation('movies/a.mkv',e,fd,args,0,30)
   assert outcome in ('unverified_stream_confirmation','recoverable_media_defect','unverified_decoder_agreement') and key is None
  finally:m.os.close(fd)
 for mode in ('driver','bad_control'):
  a,e=execute();assert not e['issue']['confirmed']
 mode='cpu_unavailable';a,e=execute();assert not e['issue']['confirmed']
print('Same-codec control, independent GPU proof, two-run count, CPU/GPU disagreement veto, driver/control fallback and unavailable CPU passed')

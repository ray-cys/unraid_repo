"""GPU observations never authorize replacement; CPU fallback and playback yield."""
from pathlib import Path
import contextlib,copy,io,json,tempfile,types
R=Path(__file__).resolve().parents[1];source=(R/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('gpu');exec(compile(source,'worker','exec'),m.__dict__)
with tempfile.TemporaryDirectory() as d:
 root=Path(d).resolve();(root/'movies').mkdir();(root/'movies/a.mkv').write_bytes(b'fixture')
 cfg=dict(root=str(root),hostRoot='/media',libraries=['movies'],mode='scan',budgetSeconds=60,maxStateBytes=1048576,segmentSeconds=600,segmentWallSeconds=10,fileSliceSeconds=15,recheckDays=180,settleSeconds=0,threads=4,memoryMiB=2048,toolset='test',sampling=True,sampleSeconds=30,sampleFileWallSeconds=20,gpuEnabled=True)
 scenario='gpu';calls=[]
 def runner(args,fd,seconds,beat,memory):
  calls.append(args)
  if args[0]=='python3':return dict(code=0,out=json.dumps(['VAProfileH264High','VAProfileHEVCMain','VAProfileHEVCMain10']),err='',stop='',wall=.001)
  if args[0]=='ffprobe':return dict(code=0,out=json.dumps({'format':{'duration':3600},'streams':[{'index':0,'codec_type':'video','codec_name':'h264','pix_fmt':'yuv420p','profile':'High','width':1920,'height':1080},{'index':1,'codec_type':'audio','codec_name':'aac'}]}),err='',stop='',wall=.001)
  if '-f' in args and 'lavfi' in args:
   return dict(code=1 if scenario=='missing' else 0,out='',err='Driver unavailable' if scenario=='missing' else '',stop='',wall=.001)
  length=float(args[args.index('-t')+1]);out=f'frame=100\nout_time_us={int(length*1000000)}\n'
  gpu='-hwaccel' in args
  if gpu and scenario=='yield':m.GPU_ALLOWED=False;return dict(code=-15,out='',err='',stop='gpu_yield',wall=.001)
  if gpu and scenario in ('failure','gpu_only_failure'):return dict(code=1,out='',err='[error] GPU driver failed',stop='',wall=.001)
  if not gpu and (scenario=='failure' or (scenario=='cpu_witness_failure' and length==30)):return dict(code=1,out='',err='Invalid NAL unit; error while decoding',stop='',wall=.001)
  if gpu and scenario=='short_gpu':out='frame=1\nout_time_us=100000\n'
  if not gpu and scenario=='short_audio' and [args[i+1] for i,v in enumerate(args) if v=='-map']==['0:1']:out='out_time_us=100000\n'
  err='[info] Video: wrapped_avframe, vaapi(tv)' if gpu and scenario!='silent_cpu' else ''
  return dict(code=0,out=out,err=err,stop='',wall=.001)
 m.run_process=runner;m.Audit.gpu_devices=lambda self:['/dev/dri/renderD128']
 def execute(mode='gpu',config=cfg):
  global scenario
  scenario=mode;calls.clear();m.GPU_ALLOWED=mode!='busy';m.GPU_ACTIVE=False;m.STOP='';m.CONTROL_MODE='run'
  a=m.Audit(config,{'schema':1,'files':{}})
  with contextlib.redirect_stdout(io.StringIO()):a.execute()
  return a
 a=execute();assert a.stats['gpuSamplesPassed']==3 and a.stats['cpuSamplesPassed']==0 and a.stats['cyclesCompleted']==0
 assert all(c['backend']=='intel-vaapi' for c in a.state['files']['movies/a.mkv']['sample']['checks'].values())
 # GPU failure/absence/unsupported output cannot create a media issue when CPU passes.
 a=execute('silent_cpu');assert a.stats['gpuFallbacks']==3 and a.stats['gpuSamplesPassed']==0 and a.stats['cpuSamplesPassed']==3 and a.stats['gpuStatus']=='unverified_acceleration'
 a=execute('missing');assert a.stats['gpuStatus']=='unavailable' and a.stats['sampleFilesPassed']==1 and sum('lavfi' in v for v in calls)==1
 a=execute('busy');assert a.stats['gpuYields']==3 and not any('-hwaccel' in v for v in calls) and a.stats['sampleFilesPassed']==1
 a=execute('yield');assert a.stats['gpuYields']>=1 and a.stats['cpuSamplesPassed']==3 and not a.state['files']['movies/a.mkv'].get('issue')
 # A genuine CPU failure still requires the existing two-run confirmation contract.
 a=execute('failure');issue=a.state['files']['movies/a.mkv'].get('issue',{})
 assert a.stats['gpuSamplesPassed']==0 and a.stats['sampleFilesPassed']==0 and issue.get('confirmedRuns',0)<=1
 for mode in ('gpu_only_failure','short_gpu'):
  a=execute(mode);assert a.stats['gpuSamplesPassed']==0 and a.stats['cpuSamplesPassed']==3 and a.stats['sampleFilesPassed']==1 and not a.state['files']['movies/a.mkv'].get('issue'),mode
 a=execute('short_audio');assert a.stats['gpuVideoRangesPassed']==1 and a.stats['gpuFallbacks']==0 and a.stats['sampleFilesPassed']==0 and a.state['files']['movies/a.mkv']['issue']['kind']=='unverified_audio_sample'
 # Full all-stream coverage uses GPU plus independent software witnesses.
 deep=copy.deepcopy(cfg);deep.update(targeted=True,recoveryPriority=['movies/a.mkv'])
 a=execute('gpu',deep);assert any('-hwaccel' in v for v in calls) and a.stats['cyclesCompleted']==1 and a.stats['cpuAudioRangesPassed']>0
 assert a.state['files']['movies/a.mkv']['fullVerificationMethod']=='gpu-assisted-all-streams-with-cpu-checks'
 assert any(v[0]=='ffmpeg' and '-hwaccel' not in v and '-t' in v and float(v[v.index('-t')+1])==30 for v in calls)
 a=execute('cpu_witness_failure',deep);assert a.stats['cyclesCompleted']==0 and not a.state['files']['movies/a.mkv'].get('verifiedAt')
 assert not a.state['files']['movies/a.mkv']['issue']['confirmed'] # GPU/CPU disagreement vetoes replacement
print('Hardware-frame proof, silent software fallback detection, one-shot driver probe, Plex yield, software corruption proof and GPU-assisted full decoding with software witnesses passed')

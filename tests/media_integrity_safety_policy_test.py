"""Replacement admission, per-stream vetoes and adaptive GPU work: no live services."""
from pathlib import Path
import types,tempfile,contextlib,io,os,time
source=(Path(__file__).resolve().parents[1]/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('policy');exec(compile(source,'worker','exec'),m.__dict__)
with tempfile.TemporaryDirectory() as folder:
 p=Path(folder).resolve();(p/'movies').mkdir();(p/'movies/a.mkv').write_bytes(b'fixture')
 cfg=dict(root=str(p),hostRoot='/media',libraries=['movies'],mode='scan',budgetSeconds=300,maxStateBytes=1048576,segmentSeconds=600,segmentWallSeconds=600,fileSliceSeconds=120,recheckDays=180,settleSeconds=0,threads=2,memoryMiB=2048,toolset='fixture',gpuEnabled=True)
 a=m.Audit(cfg,{'schema':1,'files':{}})
 with contextlib.redirect_stdout(io.StringIO()):a.inventory()
 e=a.state['files']['movies/a.mkv'];e.update(duration=1000,video=[0],audio=[1,2])
 base=[dict(index=0,type='video',codec='h264',default=True),dict(index=1,type='audio',codec='aac',default=True),dict(index=2,type='audio',codec='aac',default=False)]
 fd=a.open_file('movies/a.mkv',e)
 try:
  for failed,extra,expected in [({1},[], 'auxiliary_track_error'),({1,2},[],'audio_track_error'),({0},[],'decode_error'),({0},[dict(index=3,type='video',codec='h264',default=False)],'auxiliary_track_error')]:
   e['streamDetails']=base+extra
   def independent(path,entry,fd,args,seconds,stream,expected):
    bad=stream['index'] in failed
    return dict(code=1 if bad else 0,err='Invalid NAL unit, error while decoding' if bad else '',out=f'frame=100\nout_time_us={int(expected*1e6)}\n',stop='',wall=.01,dualNormalFailed=bad and stream['type']=='video'),'cpu+intel-vaapi'
   a.independent_decode=independent
   kind,details,key=a.normal_confirmation('movies/a.mkv',e,fd,a.decode_args(fd,0,30,e['streamDetails']),0,30)
   assert kind==expected,(failed,kind)
   assert bool(key)==(expected=='decode_error')
  a.file_deadline=time.monotonic()+120
  assert 12<a.gpu_deadline(600)<=96
  a.gpu_speed=30;assert a.gpu_deadline(600)<50
  a.gpu_profiles=['VAProfileH264High','VAProfileHEVCMain10']
  assert a.gpu_supports(dict(codec='hevc',pix_fmt='yuv420p10le'))
  assert not a.gpu_supports(dict(codec='h264',pix_fmt='yuv420p10le'))
  assert not a.gpu_supports(dict(codec='vp9',pix_fmt='yuv420p'))
  assert a.gpu_supports(dict(codec='future-codec',pix_fmt='future-pixels')) # bounded real attempt
  a.read_control=lambda:None;a.gpu_prepare=lambda fd:True;a.gpu_device='/dev/dri/renderD128';m.GPU_ALLOWED=True
  e['streamDetails']=base[:1];e['chunkSeconds']=600;a.sample_active=False
  a.run_tool=lambda *args:dict(code=-15,err='',out='',stop='timeout',wall=30)
  resized=a.sample_decode('movies/a.mkv',e,fd,a.decode_args(fd,0,600,e['streamDetails']),600)
  assert resized['stop']=='range_resize' and e['chunkSeconds']==300 and a.stats['gpuBudgetDeferrals']==1 and a.stats['gpuFallbacks']==0 and not e.get('issue')
  # A historical resource timeout must not force software video forever.
  e['streamDetails']=base[:2];e.update(chunkSeconds=30,offset=0,verifiedAt=0)
  e['issue']={'id':'timeout','kind':'unverified_timeout','identity':e['identity'],'stage':'decode','failedRange':{'start':0,'end':30}}
  def healthy(args,fd,seconds):
   length=float(args[args.index('-t')+1])
   return dict(code=0,err='[info] Video: wrapped_avframe, vaapi(tv)' if '-hwaccel' in args else '',out=f'frame=100\nout_time_us={int(length*1e6)}\n',stop='',wall=.01)
  a.run_tool=healthy
  assert a.segment('movies/a.mkv',e,fd)=='recheck' and a.stats['gpuVideoRangesPassed']>0 and a.stats['cpuAudioRangesPassed']>0
  # Recovery from a device circuit break is bounded and retried later.
  b=m.Audit(cfg,{'schema':1,'files':{}});b.gpu_checked=True;b.gpu_retry_at=time.monotonic()+300
  assert not b.gpu_prepare(fd) and b.stats['gpuReprobes']==0
 finally:os.close(fd)
print('Audio-only/alternate-video vetoes, matching dual-video eligibility, adaptive GPU budget, dynamic profiles, range resize and cooldown guards passed')

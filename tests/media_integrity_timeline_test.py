"""Selected-stream diagnostics, packet-backed EOF and quiet pending evidence."""
from pathlib import Path
import types,tempfile,time,os,json,contextlib,io,copy
source=(Path(__file__).resolve().parents[1]/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('timeline');exec(compile(source,'worker','exec'),m.__dict__)
def result(err='',code=0,out='frame=48\nout_time_us=2000000\n'):
 return dict(code=code,err=err,out=out,stop='',wall=.01)
assert m.classify(result('[hdmv_pgs_subtitle @ 0x12] [warning] Subtitle decode failed'),codecs=['hevc'])=='passed'
assert m.classify(result('[hevc @ 0x12] [error] Invalid NAL; error while decoding',1),codecs=['hevc'])=='decode_error'
assert m.classify(result('[hevc @ 0x12] PPS changed between slices.\nLast message repeated 6 times'),codecs=['hevc'])=='passed'
assert m.classify(result('[hevc @ 0x12] Unexpected stream diagnostic'),codecs=['hevc'])=='unverified_decoder_warning'
assert m.quiet_limitation('unverified_pipeline_error','[null @ 0x12] Application provided invalid, non monotonically increasing dts to muxer in stream 1: 12 >= 10')
assert not m.quiet_limitation('unverified_pipeline_error','Failed to configure decoder output')
assert not m.quiet_limitation('read_error','Input/output error')
with tempfile.TemporaryDirectory() as folder:
 root=Path(folder).resolve();(root/'movies').mkdir();(root/'movies/a.mkv').write_bytes(b'fixture')
 cfg=dict(root=str(root),hostRoot='/media',libraries=['movies'],mode='scan',budgetSeconds=120,maxStateBytes=1048576,segmentSeconds=600,segmentWallSeconds=10,fileSliceSeconds=30,recheckDays=180,settleSeconds=0,threads=2,memoryMiB=2048,toolset='fixture')
 a=m.Audit(cfg,{'schema':1,'files':{}})
 with contextlib.redirect_stdout(io.StringIO()):a.inventory()
 e=a.state['files']['movies/a.mkv'];e.update(duration=200,formatStart=0,offset=170,streamDetails=[dict(index=0,type='video',codec='h264',tagEnd=100,start=0),dict(index=1,type='audio',codec='aac',tagEnd=102,start=0)])
 a.issue('movies/a.mkv',e,'unverified_empty_decode','Empty container-only tail',170)
 assert not e['issue']['alertable'] and not e['issue']['confirmed']
 e['issue']['failedRange']={'start':170,'end':200}
 fd=a.open_file('movies/a.mkv',e)
 try:
  # Three valid GPU samples with unmapped subtitle diagnostics must not trip
  # the device circuit breaker that previously disabled an otherwise good GPU.
  a.cfg['gpuEnabled']=True;a.gpu_device='/dev/dri/renderD128'
  a.gpu_prepare=lambda fd:True;a.read_control=lambda:None;m.GPU_ALLOWED=True
  a.file_deadline=time.monotonic()+30
  video=dict(e,streamDetails=[dict(index=0,type='video',codec='hevc',pix_fmt='yuv420p10le',default=True)])
  args=a.decode_args(fd,0,2,video['streamDetails'])
  a.run_tool=lambda *args:result('[info] Video: wrapped_avframe, vaapi(tv)\n[aist#0:1/eac3 @ 0x12] [warning] Guessed Channel Layout: 5.1\n[hdmv_pgs_subtitle @ 0x12] [warning] Subtitle diagnostic\n[matroska,webm @ 0x34] [warning] Could not find codec parameters for stream 6 (Subtitle: hdmv_pgs_subtitle (pgssub)): unspecified size')
  for _ in range(3):
   decoded=a.sample_decode('movies/a.mkv',video,fd,args,2)
   assert a.sample_backend=='intel-vaapi' and m.classify(decoded,codecs=['hevc'])=='passed'
  assert a.gpu_failure_streak==0 and a.stats['gpuFallbacks']==0
  def packet(args,fd,seconds):
   return result(out='stream_index=0|pts_time=99.96|duration_time=0.04\nstream_index=1|pts_time=102|duration_time=N/A\n')
  a.run_tool=packet
  assert a.verify_timeline('movies/a.mkv',e,fd) and e['duration']==102
  assert e['reviewResumeOffset']==0
  assert e['issue']['containerRange']=={'start':170,'end':200} and e['issue']['failedRange']=={'start':72,'end':102}
  assert not e.get('verifiedAt') and e['issue']['cleanRechecks']==0 # packet scan grants no decode coverage
  assert m.stream_expected(e,e['streamDetails'][0],90,12)==10
  assert m.stream_expected(e,e['streamDetails'][1],100,2)==2
  assert m.stream_expected(e,e['streamDetails'][0],101,1)==0
  resource=copy.deepcopy(e);resource.pop('packetTimelineAt');resource['duration']=200;resource['issue'].update(kind='unverified_tool_or_resource',failedRange={'start':170,'end':200})
  assert a.verify_timeline('movies/a.mkv',resource,fd)
  assert resource['issue']['failedRange']=={'start':72,'end':102} and not resource.get('verifiedAt')
  # Truncated or timeout packet evidence must not shrink the expected timeline.
  for response in (result(out='stream_index=0|pts_time=50|duration_time=0.04\n'),dict(result(),stop='timeout')):
   trial=copy.deepcopy(e);trial.pop('packetTimelineAt');trial['duration']=200
   a.run_tool=lambda *args,r=response:r
   assert not a.verify_timeline('movies/a.mkv',trial,fd) and trial['duration']==200
  # A warning range stays bounded even when the normal chunk is ten minutes.
  e.update(duration=1000,video=[0],audio=[],offset=0,chunkSeconds=600,packetTimelineAt=1)
  e['streamDetails']=[];e['issue']={'identity':e['identity'],'kind':'unverified_decoder_warning','failedRange':{'start':100,'end':130},'id':'range'}
  calls=[]
  def checked(args,fd,seconds):
   length=float(args[args.index('-t')+1]);calls.append(length)
   return result(out=f'frame=100\nout_time_us={int(length*1000000)}\n')
  a.run_tool=checked
  assert a.segment('movies/a.mkv',e,fd)=='recheck' and calls==[32]
  assert e['reviewResumeOffset']==0 and not e.get('verifiedAt')
  e['issue'].update(kind='unverified_tool_or_resource',cleanRechecks=0);e['offset']=0;calls.clear()
  assert a.segment('movies/a.mkv',e,fd)=='recheck' and calls==[32]
  assert e['issue']['cleanRechecks']==1 and not e.get('verifiedAt')
  for kind in ('unverified_short_decode','unverified_decoder_warning'):
   a.issue('movies/a.mkv',e,kind,'Pending evidence',0)
   assert not e['issue']['alertable'] and not e['issue']['confirmed']
  e['issue']['alertable']=False
  with contextlib.redirect_stdout(io.StringIO()):a.finish()
  assert a.state['lastRun']['activeFindings']==1 and a.state['lastRun']['actionableFindings']==0
 finally:os.close(fd)
print('Selected subtitle exclusion, genuine error retention, zero-exit PPS advisory, per-stream EOF proof, truncation veto and quiet pending checks passed')

"""Allocation retry budgets cannot grant corruption or changed-file proof."""
import os,tempfile,time,types
from pathlib import Path
root=Path(__file__).resolve().parents[1]
source=(root/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('memory_fixture');exec(compile(source,'worker','exec'),m.__dict__)
with tempfile.TemporaryDirectory() as folder:
 p=Path(folder)/'video';p.write_bytes(b'unchanged');fd=os.open(p,os.O_RDONLY)
 a=types.SimpleNamespace(cfg={'memoryMiB':2048},stats={},file_deadline=None,remaining=lambda:90,wait_slot=lambda:True,beat=lambda:None)
 oom={'code':1,'out':'','err':'[hevc] get_buffer() failed: Out of memory','stop':'','wall':.01}
 assert m.classify(dict(oom,err='[hevc] thread_get_buffer() failed'))=='unverified_tool_or_resource'
 calls=[]
 def run(args,fd,seconds,beat,memory):
  calls.append((args,memory,seconds))
  return dict(oom) if memory==4096 else dict(code=0,out='frame=30\nout_time_us=30000000',err='',stop='',wall=.01)
 m.run_process=run;m.decoder_retry_headroom=lambda memory:True
 result=m.retry_decoder_memory(a,['ffmpeg','-threads:v','4','-threads','4'],fd,60,oom)
 assert result['code']==0 and [v[1] for v in calls]==[4096,8192]
 assert all(v[0][2]=='1' and v[0][4]=='1' and v[2]<=60 for v in calls)
 assert a.stats['memoryRetryAttempts']==2 and a.stats['memoryRetriesSucceeded']==1
 calls.clear();m.decoder_retry_headroom=lambda memory:False
 assert m.retry_decoder_memory(a,['ffmpeg'],fd,60,oom)['code']==1 and not calls
 m.decoder_retry_headroom=lambda memory:True
 assert m.retry_decoder_memory(a,['ffmpeg'],fd,4,dict(oom,wall=3))['code']==1 and not calls
 assert m.retry_decoder_memory(a,['ffmpeg'],fd,60,dict(oom,stop='paused'))['stop']=='paused' and not calls
 def changed(*args):p.write_bytes(b'changed identity');return dict(code=0,out='frame=30',err='',stop='',wall=.01)
 m.run_process=changed
 assert m.retry_decoder_memory(a,['ffmpeg'],fd,60,oom)['stop']=='changed'
 os.close(fd)
print('Memory retry ceiling, single-thread requests, memory/deadline admission, pause and changed-file veto passed')

# Only exact audio-header advisories are excluded from video-only GPU evidence.
noise='[aist#0:1/eac3 @ 0x123] [warning] Guessed Channel Layout: 5.1\n[matroska,webm @ 0x123] [warning] Could not find codec parameters for stream 1 (Audio: truehd, 48000 Hz, 8 channels): unspecified sample format'
assert not m.gpu_video_diagnostics(noise,['hevc'])
assert 'Error while decoding' in m.gpu_video_diagnostics(noise+'\n[hevc @ 0x123] [error] Error while decoding',['hevc'])
assert 'unknown warning' in m.gpu_video_diagnostics('[hevc @ 0x123] [warning] unknown warning',['hevc'])
assert 'Out of memory' in m.gpu_video_diagnostics('[hevc @ 0x123] [error] Out of memory',['hevc'])
print('Unmapped audio probing advisories do not invalidate video; unknown/video/resource errors remain visible')

"""Changes in proven scopes retain evidence; uncertain changes and host remapping stay held."""
import copy,types
from pathlib import Path
s=(Path(__file__).resolve().parents[1]/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('scope');exec(compile(s,'worker','exec'),m.__dict__)
state={'schema':1,'files':{'movies/a.mkv':{'identity':['1']*5},'old/b.mkv':{'identity':['2']*5}},'libraries':['movies','old'],'hostRoot':'/mnt/user/media'}
cfg=dict(root='/media',hostRoot='/mnt/user/media',libraries=['movies','new/hd'],scopeVerified=True,mode='scan',budgetSeconds=60,threads=1,memoryMiB=2048,maxStateBytes=64*1024*1024,segmentSeconds=30,toolset='fixture')
a=m.Audit(cfg,copy.deepcopy(state));assert 'old/b.mkv' not in a.state['files'] and 'old/b.mkv' in a.state['inactiveFiles']
cfg2=dict(cfg,libraries=['movies','old']);b=m.Audit(cfg2,copy.deepcopy(a.state));assert 'old/b.mkv' in b.state['files']
for bad in [dict(cfg,scopeVerified=False),dict(cfg,hostRoot='/mnt/user/secure')]:
 try:m.Audit(bad,copy.deepcopy(state))
 except ValueError:pass
 else:raise AssertionError('Unverified scope/host change admitted')
print('Verified additions/removals retain inactive evidence; reactivation preserves identities; host remapping remains held')

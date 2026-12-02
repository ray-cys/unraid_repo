"""Long sports files cannot monopolize the resumable decode scheduler."""
import contextlib,io,tempfile,time,types
from pathlib import Path
source=(Path(__file__).resolve().parents[1]/'user_script/media_integrity_audit.sh').read_text().split("<<'PYWORKER'\n",1)[1].split('\nPYWORKER\n',1)[0]
m=types.ModuleType('fairness_fixture');exec(compile(source,'worker','exec'),m.__dict__)
with tempfile.TemporaryDirectory() as directory:
    root=Path(directory)
    for library in ['movies','series','formula1']:
        (root/library).mkdir();(root/library/'example.mkv').write_bytes(b'fixture')
    cfg=dict(root=str(root),hostRoot='/mnt/user/media',libraries=['movies','series','formula1'],mode='scan',budgetSeconds=120,quickBudgetSeconds=0,maxStateBytes=64*1024*1024,segmentSeconds=600,segmentWallSeconds=30,fileSliceSeconds=90,recheckDays=180,settleSeconds=0,threads=2,memoryMiB=2048,toolset='fixture')
    state={'schema':1,'files':{},'decodeLibraryCursor':'formula1'}
    a=m.Audit(cfg,state);calls=[]
    def work(path,probe_only=False):
        calls.append(path);a.state['files'][path]['offset']=len(calls)
        if len(calls)>=6:m.STOP='fixture complete'
    a.work=work;m.STOP=''
    with contextlib.redirect_stdout(io.StringIO()):a.execute()
    assert [p.split('/')[0] for p in calls]==['movies','series','formula1']*2,calls
    assert a.state['decodeLibraryCursor']=='formula1'
    assert all(f['offset']>0 for f in a.state['files'].values())
    # Explicit replacement verification keeps its priority over ordinary rotation.
    cfg['recoveryPriority']=['series/example.mkv'];m.STOP=''
    a=m.Audit(cfg,{'schema':1,'files':{}});calls=[]
    def priority(path,probe_only=False):calls.append(path);m.STOP='fixture complete'
    a.work=priority
    with contextlib.redirect_stdout(io.StringIO()):a.execute()
    assert calls==['series/example.mkv'],calls
print('Persistent library rotation, bounded slices, resumable offsets and recovery priority passed')

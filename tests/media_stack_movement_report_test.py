"""Optional absent/null retention metadata must not invalidate measured transfers."""
from pathlib import Path
import copy,time
s=(Path(__file__).resolve().parents[1]/'user_script/media_stack_report.sh').read_text()
code=s[s.index('def torrent_movement_summary('):s.index('movement_lines,movement_notify=')]
now=int(time.time());ns={'now':now,'cutoff':now-604800};exec(code,ns);report=ns['torrent_movement_summary']
snapshot={'trackingSince':now-700000,'runs':[{'id':'run','epoch':now-10,'files':2,'bytes':2147483648,'replacedDestinationBytes':1073741824,'status':'OK'}]}
for dropped in ('absent',None,0):
 case=copy.deepcopy(snapshot)
 if dropped!='absent':case['droppedBeforeEpoch']=dropped
 lines,notify=report({'status':'available','snapshot':case})
 assert 'Completed transfers: 2 file(s), 2.00 GiB.' in lines and '+1.00 GiB' in '\n'.join(lines)
 assert 'invalid' not in '\n'.join(lines) and notify
for dropped in (-1,False,'unknown',[]):
 case=dict(snapshot,droppedBeforeEpoch=dropped)
 assert 'Movement receipt invalid' in '\n'.join(report({'status':'available','snapshot':case})[0])
case=dict(snapshot,droppedBeforeEpoch=now-5)
assert 'Coverage is partial' in '\n'.join(report({'status':'available','snapshot':case})[0])
print('Absent/null retention metadata, exact movement totals, replacement growth and invalid-evidence rejection passed')

"""Embed version capture and formatting in the standalone coordinator."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
p=root/'user_script/system_update_coordinator.sh';s=p.read_text()
start='# BEGIN UPDATE VERSION REPORTING\n';end='# END UPDATE VERSION REPORTING\n'
if start in s:
 a=s.index(start);b=s.index(end,a)+len(end);s=s[:a]+s[b:]
pos=s.index('verification_failed()')
s=s[:pos]+start+(root/'tools/system_update_versions.sh').read_text()+end+s[pos:];p.write_text(s)

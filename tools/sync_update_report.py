"""Embed the read-only outcome reducer in the standalone coordinator."""
from pathlib import Path
root=Path(__file__).resolve().parents[1];p=root/'user_script/system_update_coordinator.sh';s=p.read_text()
start=s.index("<<'UPDATE_REPORT_PHP'\n")+len("<<'UPDATE_REPORT_PHP'\n");end=s.index('\nUPDATE_REPORT_PHP\n',start)
s=s[:start]+(root/'tools/system_update_report.php').read_text().rstrip('\n')+s[end:];p.write_text(s)

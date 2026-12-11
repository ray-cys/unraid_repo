from pathlib import Path
r=Path(__file__).resolve().parents[1];p=r/'user_script/media_health_monitor.sh';s=p.read_text()
a='# BEGIN MISSED IMPORT RECOVERY\n';b='# END MISSED IMPORT RECOVERY\n'
block=a+(r/'tools/media_missed_import_recovery.sh').read_text().rstrip()+'\n'+b
start=s.index(a);end=s.index(b,start)+len(b);p.write_text(s[:start]+block+s[end:])

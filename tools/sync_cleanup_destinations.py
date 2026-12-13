"""Refresh only the exact-target cleanup reconciliation helper."""
from pathlib import Path
r=Path(__file__).resolve().parents[1];p=r/'user_script/media_cleanup.sh';s=p.read_text()
a='# BEGIN CURRENT CLEANUP DESTINATIONS\n';b='# END CURRENT CLEANUP DESTINATIONS\n'
p.write_text(s[:s.index(a)]+a+(r/'tools/cleanup_destination_reconciliation.sh').read_text()+b+s[s.index(b)+len(b):])

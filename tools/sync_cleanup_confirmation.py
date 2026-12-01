"""Embed same-invocation confirmation logic in the standalone cleanup."""
from pathlib import Path
r=Path(__file__).resolve().parents[1];p=r/'user_script/media_cleanup.sh';s=p.read_text()
a='# BEGIN SAME-RUN CONFIRMATION\n';b='# END SAME-RUN CONFIRMATION\n'
i=s.index(a);j=s.index(b,i)+len(b)
p.write_text(s[:i]+a+(r/'tools/media_cleanup_confirmation.sh').read_text()+b+s[j:])

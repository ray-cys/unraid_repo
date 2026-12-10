"""Embed bounded discovery hints; action-time filesystem checks stay independent."""
from pathlib import Path
r=Path(__file__).resolve().parents[1];p=r/'user_script/media_cleanup.sh';s=p.read_text()
a='# BEGIN LOW-IO SIDECAR DISCOVERY\n';b='# END LOW-IO SIDECAR DISCOVERY\n'
i=s.index(a);j=s.index(b,i)+len(b);p.write_text(s[:i]+a+(r/'tools/sidecar_discovery.sh').read_text()+b+s[j:])

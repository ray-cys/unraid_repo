"""Embed the current runtime helpers; standalone deployment needs no tool files."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
p=root/'user_script/media_health_monitor.sh';s=p.read_text()
a='# BEGIN MEDIA HEALTH EFFICIENCY\n';b='# END MEDIA HEALTH EFFICIENCY\n'
i=s.index(a);j=s.index(b,i)+len(b)
p.write_text(s[:i]+a+(root/'tools/media_health_efficiency.sh').read_text()+b+s[j:])

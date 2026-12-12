"""Embed the single weekly action/effectiveness renderer."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
p=root/'user_script/media_stack_report.sh';s=p.read_text()
a='# BEGIN WEEKLY ACTION PRESENTATION\n';b='# END WEEKLY ACTION PRESENTATION'
i=s.index(a);j=s.index(b,i)
p.write_text(s[:i]+a+(root/'tools/media_weekly_presentation.py').read_text().rstrip()+'\n'+s[j:])

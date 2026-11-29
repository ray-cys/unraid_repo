from pathlib import Path
root=Path(__file__).resolve().parents[1]
p=root/'user_script/media_stack_report.sh';s=p.read_text();a='# BEGIN MEDIA OPERATIONAL WEEKLY REPORT';b='# END MEDIA OPERATIONAL WEEKLY REPORT'
block=a+'\n'+(root/'tools/media_operational_report.py').read_text()+b+'\n'
if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b)+1:]
else:s=s.replace('\nmf_blocks,mf_email_blocks,mf_summary','\n'+block+'\nmf_blocks,mf_email_blocks,mf_summary',1)
p.write_text(s)

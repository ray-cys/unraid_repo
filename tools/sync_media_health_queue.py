from pathlib import Path
r=Path(__file__).resolve().parents[1];p=r/'user_script/media_health_monitor.sh';s=p.read_text()
a='# BEGIN MEDIA HEALTH QUEUE INDEX\n';b='# END MEDIA HEALTH QUEUE INDEX\n'
block=a+(r/'tools/media_health_queue_index.sh').read_text().rstrip()+'\n'+b
if a in s:
 start=s.index(a);end=s.index(b,start)+len(b);s=s[:start]+block+s[end:]
else:
 at=s.index('process_queue() {');s=s[:at]+block+'\n'+s[at:]
p.write_text(s)

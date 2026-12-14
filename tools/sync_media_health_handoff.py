from pathlib import Path
r=Path(__file__).resolve().parents[1];p=r/'user_script/media_health_monitor.sh';s=p.read_text();a='# BEGIN MEDIA HEALTH CLEANUP HANDOFF\n';b='# END MEDIA HEALTH CLEANUP HANDOFF\n';block=a+(r/'tools/media_health_cleanup_handoff.sh').read_text()+b
if a in s:i=s.index(a);j=s.index(b,i)+len(b);s=s[:i]+block+s[j:]
else:i=s.index('# BEGIN MEDIA HEALTH IMPORTED PAYLOADS');s=s[:i]+block+'\n'+s[i:]
p.write_text(s)

from pathlib import Path
r=Path(__file__).resolve().parents[1];p=r/'user_script/media_health_monitor.sh';s=p.read_text();a='# BEGIN MEDIA HEALTH FILESYSTEM PLAN\n';b='# END MEDIA HEALTH FILESYSTEM PLAN\n';i=s.index(a);j=s.index(b,i)+len(b);p.write_text(s[:i]+a+(r/'tools/media_health_filesystem_plan.sh').read_text()+b+s[j:])

from pathlib import Path
r=Path(__file__).resolve().parents[1];p=r/'user_script/ram_logs_watchdog.sh';s=p.read_text()
a='# BEGIN QUIET SSH SYSLOG FILTER\n';b='# END QUIET SSH SYSLOG FILTER\n'
defaults="ramlog_quiet_ssh_defaults() {\n    cat <<'QUIETSSH'\n"+(r/'tools/quiet_ssh_sessions.conf').read_text()+"QUIETSSH\n}\n"
block=a+defaults+(r/'tools/ramlog_syslog_filter.sh').read_text()+b
if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
else:s=s.replace('\n# This is a RAM-resident event adapter,', '\n'+block+'\n# This is a RAM-resident event adapter,',1)
p.write_text(s)

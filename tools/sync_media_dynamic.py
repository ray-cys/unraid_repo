"""Embed standalone read-only discovery and work admission in media scripts."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
prefix='''# BEGIN DYNAMIC MEDIA POLICIES
md_query() {
    local cache_enabled="${USER_SCRIPT_DISCOVERY_CACHE_ENABLE:-0}"
    case "$0" in /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) cache_enabled=1;;esac
    USER_SCRIPT_DISCOVERY_CACHE_ENABLE="$cache_enabled" MEDIA_DYNAMIC_POLICY=1 timeout --kill-after=2 60 php -d auto_prepend_file= -d auto_append_file= /dev/stdin "$@" <<'MEDIA_DYNAMIC_PHP'
'''+(root/'tools/media_dynamic_policy.php').read_text()+'''MEDIA_DYNAMIC_PHP
}
'''
runtime=(root/'tools/media_dynamic_runtime.sh').read_text()

for name in ['media_cleanup','media_health_monitor','media_integrity_audit','media_stack_report','media_torrent_management']:
 used=runtime if name!='media_stack_report' else runtime.split('md_budget() {',1)[0]
 block=prefix+used+'# END DYNAMIC MEDIA POLICIES\n'
 p=root/'user_script'/f'{name}.sh';s=p.read_text();a='# BEGIN DYNAMIC MEDIA POLICIES\n';b='# END DYNAMIC MEDIA POLICIES\n'
 if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
 else:
  pos=s.index('\nfi\n')+len('\nfi\n');s=s[:pos]+block+s[pos:]
 p.write_text(s)

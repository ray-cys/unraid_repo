"""Embed derived state navigation in the existing audit; no new scheduled script."""
from pathlib import Path
r=Path(__file__).resolve().parents[1]
p=r/'user_script/backup_health_audit.sh';s=p.read_text()
a='# BEGIN STATE FILE NAVIGATION\n';b='# END STATE FILE NAVIGATION\n'
module='''audit_state_file_navigation() {
    local catalog="$1" root="${STATE_LAYOUT_ROOT:-${STATUS_DIR%/*}}" fd
    [[ -f "$catalog" && ! -L "$catalog" ]] || return 1
    [[ -d "$root" && -d "$STATUS_DIR" && ! -L "$root" && ! -L "$STATUS_DIR" ]] || return 1
    [[ ! -L "$STATUS_DIR/state-layout.lock" ]] || return 1
    exec {fd}>"$STATUS_DIR/state-layout.lock" || return 1
    flock -n "$fd" || { exec {fd}>&-;return 0; }
    timeout --kill-after=2 30 php /dev/stdin "$catalog" "$root" "$STATUS_DIR" <<'STATE_LAYOUT_PHP'
'''+(r/'tools/state_layout_catalog.php').read_text()+'''STATE_LAYOUT_PHP
    local rc=$?
    exec {fd}>&-
    return "$rc"
}
'''
block=a+module+b
if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
else:s=s.replace('\nmain() {','\n'+block+'\nmain() {',1)
p.write_text(s)

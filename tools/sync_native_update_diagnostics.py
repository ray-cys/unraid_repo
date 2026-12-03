from pathlib import Path
r=Path(__file__).resolve().parents[1];p=r/'user_script/system_update_coordinator.sh';s=p.read_text()
a='# BEGIN NATIVE UPDATE DIAGNOSTICS\n';b='# END NATIVE UPDATE DIAGNOSTICS\n'
code='''prepare_native_update_diagnostics() {
    bounded 10 php -d auto_prepend_file= -d auto_append_file= /dev/stdin "$NATIVE_DOCKER_UPDATE" "$TMP_DIR/native-capture/update_container" "$TMP_DIR/native-capture/proof.json" <<'NATIVE_CAPTURE_PHP'
'''+(r/'tools/native_update_diagnostics.php').read_text().rstrip()+'''\nNATIVE_CAPTURE_PHP
    local capture_rc=$?
    ((capture_rc==0)) || return "$capture_rc"
    bounded 8 php -l "$TMP_DIR/native-capture/update_container" >/dev/null 2>&1
}
'''
block=a+code+b
if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
else:s=s.replace('\ninstall_one() {','\n'+block+'\ninstall_one() {',1)
p.write_text(s)

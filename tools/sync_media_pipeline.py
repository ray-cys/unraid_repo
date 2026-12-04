"""Embed read-only native pipeline collection and compact report reduction."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
p=root/'user_script/media_stack_report.sh';s=p.read_text()
collector='''# BEGIN MEDIA PIPELINE COLLECTOR
# Read-only native GETs; keys remain inside PHP and are never returned to Bash.
stack_pipeline_collect() {
    local output="$1" previous="$2" rc=0
    MEDIA_PIPELINE_EMBEDDED=1 timeout --kill-after=3 110 php -d memory_limit=192M -d display_errors=stderr /dev/stdin "$previous" >"$output" 2>"$output.err" <<'PIPELINE_PHP'
'''+(root/'tools/media_pipeline_collect.php').read_text()+'''PIPELINE_PHP
    rc=$?
    if ((rc!=0)) || ! jq -e '.schema==1 and (.observedAt|type)=="number" and (.coverage|type)=="object"' "$output" >/dev/null 2>&1;then
        jq -n --argjson now "$(date +%s)" '{schema:1,observedAt:$now,apps:{},coverage:{collector:{complete:false,detail:"Read-only collector failed or exceeded its bounded runtime; existing workflow evidence retained"}}}' >"$output" || return 1
    fi
    rm -f "$output.err"
}
# END MEDIA PIPELINE COLLECTOR
'''
a='# BEGIN MEDIA PIPELINE COLLECTOR\n';b='# END MEDIA PIPELINE COLLECTOR\n'
if a in s:s=s[:s.index(a)]+collector+s[s.index(b)+len(b):]
else:s=s.replace('weekly_media_report() {',collector+'\nweekly_media_report() {',1)
a='# BEGIN COMPACT MEDIA PIPELINE\n';b='# END COMPACT MEDIA PIPELINE\n';block=a+(root/'tools/media_pipeline_report.py').read_text()+b
if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
else:s=s.replace('# BEGIN MEDIA PROTECTION WEEKLY REPORT',block+'\n# BEGIN MEDIA PROTECTION WEEKLY REPORT',1)
p.write_text(s)

"""Embed read-only schedule collection and measured conflict projection."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
p=root/'user_script/media_stack_report.sh';s=p.read_text()
collector='''# BEGIN MEDIA SCHEDULE CONFLICT COLLECTOR
# Read native schedules and completed timings only. Never install or edit schedules.
stack_schedule_collect() {
    local output="$1" epoch="$2"
    MEDIA_CONFLICT_COLLECTOR=1 timeout --kill-after=2 50 php -d memory_limit=128M /dev/stdin "$epoch" \\
      "${USER_SCRIPTS_ROOT:-/boot/config/plugins/user.scripts/scripts}" \\
      "${USER_SCRIPTS_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}" \\
      "$WATCHDOG_STATE_FILE" "$STATUS_DIR" >"$output" 2>/dev/null <<'MEDIA_CONFLICT_PHP'
'''+(root/'tools/media_schedule_collect.php').read_text()+'''MEDIA_CONFLICT_PHP
    if ! jq -e '.schema==1 and (.jobs|type)=="object" and (.coverage|type)=="array"' "$output" >/dev/null 2>&1;then
        printf '{"schema":1,"jobs":{},"coverage":["Read-only schedule collector unavailable or timed out"]}' >"$output"
    fi
}
# END MEDIA SCHEDULE CONFLICT COLLECTOR
'''
a='# BEGIN MEDIA SCHEDULE CONFLICT COLLECTOR\n';b='# END MEDIA SCHEDULE CONFLICT COLLECTOR\n'
if a in s:s=s[:s.index(a)]+collector+s[s.index(b)+len(b):]
else:s=s.replace('# SECTION: Weekly report assembly',collector+'\n# SECTION: Weekly report assembly',1)
a='# BEGIN MEDIA SCHEDULE CONFLICT PROJECTION\n';b='# END MEDIA SCHEDULE CONFLICT PROJECTION\n';block=a+(root/'tools/media_schedule_conflicts.py').read_text()+b
if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
else:s=s.replace('# BEGIN WEEKLY ACTION PRESENTATION',block+'\n# BEGIN WEEKLY ACTION PRESENTATION',1)
# Keep the canonical presentation aligned with its standalone embedded copy.
a='# BEGIN WEEKLY ACTION PRESENTATION\n';b='# END WEEKLY ACTION PRESENTATION\n';block=a+(root/'tools/media_weekly_presentation.py').read_text()+b
s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
p.write_text(s)

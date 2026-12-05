"""Embed the shared report-mail implementation; no runtime imports or system edits."""
from pathlib import Path
import json,re
root=Path(__file__).resolve().parents[1]
source=(root/'tools/report_attachment.php').read_text()
wrapper=(root/'tools/report_notification.sh').read_text()
for name in json.loads((root/'tools/report_notification_scripts.json').read_text()):
    # Only the existing five-minute monitor owns cross-script delivery retries.
    rendered=wrapper
    if name!='media_health_monitor':
        rendered=re.sub(r'^usr_report_retry_all\(\) \(\n.*?^\)\n','',rendered,flags=re.M|re.S)
    block='# BEGIN REPORT ATTACHMENTS\n'+rendered+"\nusr_report_program() {\n    cat <<'USR_REPORT_PHP'\n"+source+'USR_REPORT_PHP\n}\n# END REPORT ATTACHMENTS\n'
    path=root/'user_script'/(name+'.sh');code=path.read_text()
    code,count=re.subn(r'# BEGIN REPORT ATTACHMENTS\n.*?# END REPORT ATTACHMENTS\n',lambda _:block,code,flags=re.S)
    if count!=1:raise ValueError(name+' attachment block missing/duplicated')
    path.write_text(code)

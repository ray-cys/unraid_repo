"""Keep standalone scripts on one log/notification contract; no runtime imports."""
from pathlib import Path
import re
import argparse
import json
from shell_module import project_module
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--only', nargs='+', help='Regenerate only these script names')
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
contract = (root / 'tools/operations_contract.sh').read_text()
budget = (root / 'tools/media_action_budget.sh').read_text()
installed = set(json.loads((root / 'user_script/versions.json').read_text())['scripts'])
for path in (root / 'user_script').glob('*.sh'):
    if path.stem not in installed:
        continue
    if args.only and path.stem not in args.only:
        continue
    text = path.read_text()
    match = re.search(r'# BEGIN EMBEDDED OPERATIONS CONTRACT\n(OPS_SCRIPT_ID=[^\n]*\n).*?# END EMBEDDED OPERATIONS CONTRACT\n', text, re.S)
    if not match:
        continue
    actor_contract = contract
    attachments = set(json.loads((root / "tools/report_notification_scripts.json").read_text()))
    if path.stem not in attachments:
        actor_contract = actor_contract.replace('    if [[ -n "${USR_REPORT_FILE:-}" ]] && declare -F usr_report_notify >/dev/null;then\n        usr_report_notify "${args[@]}" || delivery_rc=$?\n    else\n        "${args[@]}" || delivery_rc=$?\n    fi', '    "${args[@]}" || delivery_rc=$?')
    # Only these producers own the shared failed-notification outbox. Other
    # actors use their own durable delivery state; this callback is a no-op.
    if path.stem not in ('backup_boot_disk', 'backup_cache_appdata', 'backup_media_remote', 'backup_vault_remote', 'backup_restore_drill', 'media_plex_dbrepair', 'backup_health_audit'):
        actor_contract = re.sub(r'^    usr_ops_delivery_record .*\n', '', actor_contract, flags=re.M)
    callers = text[:match.start()] + text[match.end():]
    rendered = project_module(actor_contract, callers, '# shellcheck shell=bash\n# Shared operational logs, notifications and execution receipts.')
    replacement = '# BEGIN EMBEDDED OPERATIONS CONTRACT\n' + match[1] + rendered + '# END EMBEDDED OPERATIONS CONTRACT\n'
    text = text[:match.start()] + replacement + text[match.end():]
    if path.stem in ('media_health_monitor', 'media_integrity_audit'):
        start = text.index('# Shared new-action budget.')
        end = text.index('\n)', text.index('usr_ops_arr_release_undispatched() (', start)) + 2
        text = text[:start] + budget.rstrip('\n') + '\n' + text[end:].lstrip('\n')
    path.write_text(text)

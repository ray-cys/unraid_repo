#!/usr/bin/env bash
# Pure presentation fixtures; no notification command, API or library operation.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/tools/media_notification_presentation.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
usr_ops_notify(){ printf '%s\0' "$@" >"$f/args"; }
OPS_SCRIPT_ID=media_integrity_audit
media_ops_notify notify -i alert -d 'Verifier unavailable' -m 'No audit was started. Existing state preserved.'
tr '\0' '\n' <"$f/args" >"$f/mail"
grep -q '^alert$' "$f/mail";grep -q 'Finding: Verifier unavailable' "$f/mail";grep -q 'Action taken:' "$f/mail";grep -q 'Recommended next step:' "$f/mail"
original=$'Finding: An exact issue\nAction taken: Existing media retained\nRecommended next step: Await verification\nReference: exact'
media_ops_notify notify -i warning -m "$original"
python3 - "$f/args" "$original" <<'PY'
import pathlib,sys
assert pathlib.Path(sys.argv[1]).read_bytes().split(b'\0')[-2].decode()==sys.argv[2]
PY
jq -nc '{events:[{id:"exact",module:"arr",subject:"Movie retirement completed",description:"action",message:"The fully deleted movie completed its hold; files were not deleted and an exclusion was added.",importance:"normal",epoch:1}],topics:{}}' | mc_email_events >"$f/rendered"
jq -e '.[0]|.id=="exact" and .consumed==(.originalMessage|length) and (.message|contains("Movie retirement completed")) and (.message|contains("exclusion was added"))' "$f/rendered" >/dev/null
printf 'Shared media emergency presentation, severity/argument preservation, structured pass-through and exact cleanup evidence passed\n'

original=$'- [Sonarr] Series\n  Findings:\n  - Pending import\n  Action taken: Payload retained\n  Next step: Await verification\n'$(printf 'Complete evidence %.0s' {1..150})
media_ops_notify notify -i warning -m "$original"
python3 - "$f/args" "$original" <<'PYTEST'
import pathlib,sys
assert pathlib.Path(sys.argv[1]).read_bytes().split(b'\0')[-2].decode()==sys.argv[2]
PYTEST
printf 'Entity-grouped bodies bypass legacy shortening and retain their complete accepted content\n'

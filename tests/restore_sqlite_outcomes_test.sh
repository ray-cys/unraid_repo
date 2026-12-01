#!/bin/bash
# Database execution errors must not be reported as corruption or verified.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
root=$(mktemp -d);trap 'rm -rf "$root"' EXIT
source "$repo/user_script/backup_restore_drill.sh"
WORK_DIR="$root/work";FINAL_DIR="$root/final";LOG_DIR="$root/logs";LOG_FILE="$LOG_DIR/test.log";STATUS_DIR="$root/status"
EXTRACTED_BASE="$WORK_DIR/appdata/pihole"
mkdir -p "$EXTRACTED_BASE" "$LOG_DIR"
printf 'SQLite format 3\000fixture' >"$EXTRACTED_BASE/pihole-FTL.db"
sqlite3() { :; }
timeout() {
  [[ "$1" == --signal=TERM && "$2" == --kill-after=5 && "$3" -ge 120 ]]
  case "$OUTCOME" in
    ok) printf 'ok\n';;
    timeout) return 124;;
    io) printf 'Error: disk I/O error\n' >&2;return 10;;
    corrupt) printf 'Error: database disk image is malformed\n' >&2;return 11;;
    result) printf '*** in database main ***\nPage 4: invalid page number\n';;
    extension) printf 'Error: no such collation sequence: icu_root\n' >&2;return 1;;
    tokenizer) printf 'Error: unknown tokenizer: collating\n' >&2;return 1;;
    empty) :;;
  esac
}
for OUTCOME in ok timeout io corrupt result extension tokenizer empty;do
 DATABASES_CHECKED=0;DATABASES_FAILED=0;DATABASES_PASSED=0;DATABASES_UNVERIFIED=0
 SQLITE_COVERAGE_COMPLETE=true;SQLITE_RETRY_REQUIRED=false;SQLITE_ELAPSED_SECONDS=0;DRILL_WARNINGS=0
 : >"$WORK_DIR/sqlite-checks.jsonl"
 rc=0;check_sqlite_databases || rc=$?
 case "$OUTCOME" in
   ok) [[ $rc == 0 && $DATABASES_PASSED == 1 && $SQLITE_COVERAGE_COMPLETE == true ]];;
   corrupt|result) [[ $rc != 0 && $DATABASES_FAILED == 1 ]];;
   *) [[ $rc == 0 && $DATABASES_UNVERIFIED == 1 && $SQLITE_COVERAGE_COMPLETE == false ]];;
 esac
 write_receipt WARNING fixture
 jq -e '.databases.checks|length==1' "$STATUS_DIR/backup_restore_drill.json" >/dev/null
 case "$OUTCOME" in
   ok|extension|tokenizer) jq -e '.cadenceSatisfied==true' "$STATUS_DIR/backup_restore_drill.json" >/dev/null;;
   *) jq -e '.cadenceSatisfied==false' "$STATUS_DIR/backup_restore_drill.json" >/dev/null;;
 esac
done
# Receipt details also survive promotion of the workspace.
mv "$WORK_DIR" "$FINAL_DIR"
write_receipt WARNING fixture
jq -e '.verificationComplete==false and .databases.unverified==1 and (.databases.checks[0].reason|contains("incomplete"))' "$STATUS_DIR/backup_restore_drill.json" >/dev/null
printf 'SQLite outcome and receipt fixtures passed\n'

# The safety scan also selects only Plex database/preferences members.
plex="$root/plex/Library/Application Support/Plex Media Server"
mkdir -p "$plex/Plug-in Support/Databases" "$plex/Metadata"
printf '<Preferences/>\n' >"$plex/Preferences.xml"
printf 'SQLite format 3' >"$plex/Plug-in Support/Databases/library.db"
printf 'not selected\n' >"$plex/Metadata/poster.jpg"
tar -czf "$root/plex.tar.gz" -C "$root/plex" .
validate_archive_paths "$root/plex.tar.gz" "$root/members"
[[ $(wc -l <"$root/members") == 2 ]]
grep -q 'Preferences.xml$' "$root/members"
grep -q 'library.db$' "$root/members"
! grep -q 'poster.jpg' "$root/members"
printf 'Plex selection and path validation share one archive read\n'

# Failed preflight must never delete a workspace this invocation did not create.
WORK_DIR="$root/foreign.partial";mkdir "$WORK_DIR";printf keep >"$WORK_DIR/sentinel"
WORK_CREATED=0;WORK_PROMOTED=0;NOTIFY_BIN=/nonexistent
(trap cleanup EXIT;exit 1) || :
[[ -f "$WORK_DIR/sentinel" ]]
# Lock conflict also preserves the active receipt and log.
DRILL_LOCK_CONFLICT=1
before=$(sha256sum "$STATUS_DIR/backup_restore_drill.json")
(trap cleanup EXIT;exit 1) || :
[[ "$before" == "$(sha256sum "$STATUS_DIR/backup_restore_drill.json")" ]]
printf 'Cleanup ownership and conflicting-run evidence protection passed\n'

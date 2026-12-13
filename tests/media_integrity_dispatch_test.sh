#!/bin/bash
set -euo pipefail
if [[ "${1:-}" == --priority-work ]];then
 flock -n "$FIXTURE_ROOT/monitor.lock" true || exit 5
 printf 'independent worker; monitor lock free\n' >"$FIXTURE_ROOT/done"
 exit 0
fi
if [[ "${1:-}" != --dispatch-fixture ]];then
 if [[ $(uname -s) != Linux ]];then printf 'Descriptor inheritance fixture requires Linux; live Hubble test is documented separately\n';exit 0;fi
 export AUDIT_SOURCE="$(cd "$(dirname "$0")/.." && pwd)/user_script/media_integrity_audit.sh"
 export FIXTURE_ROOT=$(mktemp -d /tmp/integrity-dispatch-test.XXXXXX)
 trap 'rm -rf "$FIXTURE_ROOT"' EXIT
 bash "$0" --dispatch-fixture
 for i in 1 2 3 4 5;do [[ ! -f "$FIXTURE_ROOT/done" ]] || break;sleep 1;done
 cat "$FIXTURE_ROOT/done"
 exit 0
fi
source "$AUDIT_SOURCE"
# Rebind the copied function to this harmless fixture entry point.
eval "$(declare -f priority_dispatch)"
AUTO_RECOVERY_ENABLED=true
STATE_DIR=$FIXTURE_ROOT;mkdir -p "$STATE_DIR/state" "$STATE_DIR/logs";STATE_FILE=$STATE_DIR/state.json.gz;RECOVERY_FILE=$STATE_DIR/recovery.json
LOCK_FILE=$STATE_DIR/audit.lock;PRIORITY_DISPATCH_LOCK=$STATE_DIR/dispatch.lock;RECOVERY_ALLOW_GRAB=false
CONFIRMATION_DELAY_SECONDS=1800
recovery_valid(){ return 0; }
unpack_state(){ gzip -dc "$1" >"$TMP_DIR/state.json"; }
printf '{"schema":1,"files":{}}' | gzip >"$STATE_FILE"
printf '{"actions":{"fixture":{"status":"verifying"}}}' >"$RECOVERY_FILE"
exec 66>"$STATE_DIR/monitor.lock";flock -n 66
exec 9>"$LOCK_FILE";flock -n 9
priority_dispatch owned

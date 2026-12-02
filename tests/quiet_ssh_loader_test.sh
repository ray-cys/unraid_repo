#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/ram_logs_watchdog.sh"
f=$(mktemp -d /tmp/quiet-ssh-loader.XXXXXX);f=$(realpath "$f");trap 'rm -rf "$f"' EXIT
# A PID file is valid with or without a trailing newline.
(
 cat(){ case "$1" in /var/run/rsyslogd.pid) printf '%s' "$$";; /proc/*/comm) printf 'rsyslogd\n';; *) command cat "$@";;esac; }
 ramlog_syslog_running
)
mkdir "$f/runtime"
RAMLOG_SYSLOG_SOURCE=$f/persistent/20-quiet-ssh-sessions.conf
RAMLOG_SYSLOG_TARGET=$f/runtime/20-quiet-ssh-sessions.conf
RAMLOG_SYSLOG_CONFIG=$f/stock.conf;printf stock >"$RAMLOG_SYSLOG_CONFIG"
RAMLOG_SYSLOG_LOCK=$f/install.lock
ramlog_syslog_validate(){ ! grep -q BROKEN "$RAMLOG_SYSLOG_TARGET"; }
ramlog_syslog_running(){ return 0; }
ramlog_syslog_restart(){
 printf 'restart\n' >>"$f/restarts"
 [[ "${FAIL_RESTART:-false}" != true || $(wc -l <"$f/restarts") -gt 1 ]]
}
install_quiet_ssh_filter
cmp "$RAMLOG_SYSLOG_SOURCE" "$repo/tools/quiet_ssh_sessions.conf"
[[ $(wc -l <"$f/restarts") -eq 1 ]]
install_quiet_ssh_filter
[[ $(wc -l <"$f/restarts") -eq 1 ]]
# Reboot simulation: only the runtime include disappears; persisted source is reused.
rm "$RAMLOG_SYSLOG_TARGET"
install_quiet_ssh_filter
[[ $(wc -l <"$f/restarts") -eq 2 ]]
cp "$RAMLOG_SYSLOG_TARGET" "$f/previous"
printf '\nBROKEN\n' >>"$RAMLOG_SYSLOG_SOURCE"
if install_quiet_ssh_filter;then exit 1;fi
cmp "$RAMLOG_SYSLOG_TARGET" "$f/previous"
[[ $(wc -l <"$f/restarts") -eq 2 ]]
cp "$f/previous" "$RAMLOG_SYSLOG_SOURCE";printf '\n# User customisation retained\n' >>"$RAMLOG_SYSLOG_SOURCE"
rm "$f/restarts";FAIL_RESTART=true
if install_quiet_ssh_filter;then exit 1;fi
cmp "$RAMLOG_SYSLOG_TARGET" "$f/previous"
grep -q 'User customisation retained' "$RAMLOG_SYSLOG_SOURCE"
[[ $(wc -l <"$f/restarts") -eq 2 ]]
printf foreign >"$RAMLOG_SYSLOG_TARGET"
if install_quiet_ssh_filter;then exit 1;fi
[[ $(cat "$RAMLOG_SYSLOG_TARGET") == foreign && $(cat "$RAMLOG_SYSLOG_CONFIG") == stock ]]
printf 'Persistent source, boot replay, no-op idempotence, invalid-config/restart rollback and foreign-file preservation passed\n'

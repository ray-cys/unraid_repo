#!/bin/bash
# Runs a second rsyslog on a private Unix socket; never touches live syslog.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
f=$(mktemp -d /tmp/quiet-ssh-engine.XXXXXX);pid=''
cleanup(){ local rc=$?;if ((rc!=0));then cat "$f/validation" "$f/daemon" 2>/dev/null || true;[[ ! -f "$f/actual" ]] || diff -u "$f/sorted" "$f/actual";fi;[[ -z "$pid" ]] || { kill "$pid" 2>/dev/null || true;wait "$pid" 2>/dev/null || true; };rm -rf "$f"; }
trap cleanup EXIT
cat >"$f/config" <<CONFIG
module(load="imuxsock" SysSock.Use="off")
input(type="imuxsock" Socket="$f/socket" CreatePath="on")
include(file="$repo/tools/quiet_ssh_sessions.conf")
template(name="test" type="string" string="%programname%|%syslogseverity%|%msg%\n")
if \$programname != "rsyslogd" then action(type="omfile" file="$f/retained" template="test")
CONFIG
rsyslogd -N1 -f "$f/config" >"$f/validation" 2>&1
rsyslogd -n -f "$f/config" -i "$f/pid" >"$f/daemon" 2>&1 & pid=$!
for ((i=0;i<50;i++));do [[ ! -S "$f/socket" ]] || break;sleep .1;done
[[ -S "$f/socket" ]]
: >"$f/expected"
emit(){ local priority=$1 program=$2 retain=$3 message=$4 number
 logger -u "$f/socket" -p "auth.$priority" -t "$program" -- "$message"
 if [[ "$retain" == yes ]];then case "$priority" in info)number=6;;debug)number=7;;notice)number=5;;warning)number=4;;err)number=3;;esac;printf '%s|%s|%s\n' "$program" "$number" "$message" >>"$f/expected";fi
}
emit info sshd-session no 'User child is on pid 1035156'
emit info sshd-session no "Starting session: forced-command (key-option) '/bin/bash watchdog --external-status' for root from 192.168.50.100 port 57254 id 0"
emit info sshd-session no 'Close session: user root from 192.168.50.100 port 57254 id 0'
emit info sshd-session no 'Received disconnect from 192.168.50.100 port 57254:11: disconnected by user'
emit info sshd-session no 'Disconnected from user root 192.168.50.100 port 57254'
emit info sshd-session no 'pam_unix(sshd:session): session closed for user root'
emit info sshd-session no 'pam_unix(sshd:session): session opened for user root(uid=0) by (uid=0)'
emit info elogind-daemon no 'New session 13460 of user root.'
emit info elogind-daemon no 'Session 13460 logged out. Waiting for processes to exit.'
emit info elogind-daemon no 'Removed session 13460.'
emit info sshd no 'Accepted key ED25519 SHA256:fixture found at /root/.ssh/authorized_keys:4'
emit debug sshd-auth no 'Accepted publickey for root from 192.168.50.150 port 49187 ssh2: ED25519 SHA256:fixture'
emit info sshd-session no 'Postponed publickey for root from 192.168.50.100 port 49187 ssh2 [preauth]'
emit info sshd-session no 'Connection from 192.168.50.150 port 49187 on 192.168.50.4 port 22 rdomain ""'
emit warning sshd-session yes 'Close session: user root from 192.168.50.100 port 57254 id 0'
emit err elogind-daemon yes 'Removed session 13460.'
emit notice sshd-session yes 'User child is on pid 1035156'
emit info sshd-session yes 'Failed publickey for root from 192.168.50.100 port 49187 ssh2: ED25519 SHA256:fixture'
emit info sshd yes 'Failed password for root from 192.168.50.150 port 49187 ssh2'
emit info sshd-session yes 'pam_unix(sshd:auth): authentication failure; user=root'
emit info sshd-session yes 'Invalid user guest from 192.168.50.100 port 49187'
emit info sshd-session yes 'Received disconnect from 192.168.50.100 port 57254:2: protocol error'
emit info sshd-session yes 'Connection closed by 192.168.50.100 port 49187 [preauth]'
emit info sshd-session yes 'Accepted publickey for root from 192.168.50.200 port 49187 ssh2: ED25519 SHA256:fixture'
emit info sshd-session yes 'Unknown future SSH event for root from 192.168.50.150'
emit info another-service yes 'User child is on pid 1035156'
sleep 1
kill "$pid";wait "$pid";pid=''
sed 's/| /|/' "$f/retained" |LC_ALL=C sort >"$f/actual"
LC_ALL=C sort "$f/expected" >"$f/sorted"
cmp "$f/actual" "$f/sorted"
printf 'Native rsyslog: 14 routine session messages suppressed; all 12 failure/warning/notice/unknown/other-source messages retained\n'

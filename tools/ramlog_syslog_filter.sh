# Persistent source, disposable runtime include. Stock SSH/PAM/rsyslog files stay intact.
RAMLOG_SYSLOG_SOURCE="${RAMLOG_SYSLOG_SOURCE:-/boot/config/custom/rsyslog.d/20-quiet-ssh-sessions.conf}"
RAMLOG_SYSLOG_TARGET="${RAMLOG_SYSLOG_TARGET:-/etc/rsyslog.d/20-quiet-ssh-sessions.conf}"
RAMLOG_SYSLOG_CONFIG="${RAMLOG_SYSLOG_CONFIG:-/etc/rsyslog.conf}"
ramlog_syslog_validate() { timeout --kill-after=2 10 rsyslogd -N1 -f "$RAMLOG_SYSLOG_CONFIG"; }
ramlog_syslog_running() {
    local pid
    [[ -r /var/run/rsyslogd.pid ]] && read -r pid </var/run/rsyslogd.pid &&
      [[ "$pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null &&
      [[ $(cat "/proc/$pid/comm" 2>/dev/null) == rsyslogd ]]
}
ramlog_syslog_restart() { timeout --kill-after=2 15 /etc/rc.d/rc.rsyslogd restart; }
install_quiet_ssh_filter() (
    local source="$RAMLOG_SYSLOG_SOURCE" target="$RAMLOG_SYSLOG_TARGET" marker='# Managed by ram_logs_watchdog: quiet SSH sessions v1'
    local stage='' previous='' had_previous=false changed=false fd attempt rc=0
    [[ "$source" == /* && "$target" == /* && ! -L "$source" && ! -L "$target" && -d "${target%/*}" &&
       $(realpath -m "${source%/*}") == "${source%/*}" && $(realpath -e "${target%/*}") == "${target%/*}" ]] || { printf 'Quiet SSH filter paths unavailable/unsafe; existing logging retained.\n' >&2;return 1; }
    if [[ "$source" == /boot/* ]];then mountpoint -q /boot || { printf 'Boot storage unavailable; no shadow filter directory created.\n' >&2;return 1; };fi
    exec {fd}>"${RAMLOG_SYSLOG_LOCK:-/run/ram-logs-syslog-filter.lock}" || return 1
    flock -w 5 "$fd" || return 1
    mkdir -p -- "${source%/*}" || return 1
    if [[ ! -e "$source" ]];then
        stage=$(mktemp "${source%/*}/.quiet-ssh.XXXXXX") || return 1
        ramlog_quiet_ssh_defaults >"$stage" && chmod 644 "$stage" && mv "$stage" "$source" || { rm -f "$stage";return 1; }
        stage=''
    fi
    [[ -f "$source" ]] && grep -Fqx "$marker" "$source" || { printf 'Persistent quiet SSH filter is unrecognized; preserved without installation.\n' >&2;return 1; }
    if [[ -e "$target" ]];then
        [[ -f "$target" ]] && grep -Fqx "$marker" "$target" || { printf 'Runtime quiet SSH filter is not owned by this script; preserved.\n' >&2;return 1; }
        if cmp -s "$source" "$target";then
            ramlog_syslog_validate >/dev/null 2>&1 && ramlog_syslog_running || { printf 'Existing syslog configuration/service needs review; no restart attempted.\n' >&2;return 1; }
            usr_ops_log_line INFO preparation 'Quiet SSH filter already active; persistent source unchanged; no logger restart needed';return 0
        fi
        previous=$(mktemp "${target%/*}/.quiet-ssh-previous.XXXXXX") || return 1
        cp -p "$target" "$previous" || return 1;had_previous=true
    fi
    restore_quiet_filter() {
        if [[ "$had_previous" == true ]];then mv -f "$previous" "$target";previous='';else rm -f "$target";fi
        changed=false
    }
    cleanup_quiet_filter() {
        local exit_rc=$?
        if ((exit_rc!=0)) && [[ "$changed" == true ]];then restore_quiet_filter;fi
        [[ -z "$stage" ]] || rm -f "$stage"
        [[ -z "$previous" ]] || rm -f "$previous"
    }
    trap cleanup_quiet_filter EXIT
    stage=$(mktemp "${target%/*}/.quiet-ssh-install.XXXXXX") || return 1
    cp "$source" "$stage" && chmod 644 "$stage" && mv "$stage" "$target" || return 1
    stage='';changed=true
    if ! ramlog_syslog_validate >/dev/null 2>&1;then
        printf 'Quiet SSH filter rejected by full rsyslog validation; previous runtime configuration restored.\n' >&2;return 1
    fi
    if ! ramlog_syslog_running;then printf 'Syslog daemon is not running; runtime filter restored without starting an unverified service.\n' >&2;return 1;fi
    ramlog_syslog_restart || rc=$?
    for ((attempt=0;attempt<10;attempt++));do ramlog_syslog_running && break;sleep .2;done
    if ((rc!=0)) || ! ramlog_syslog_running;then
        restore_quiet_filter
        ramlog_syslog_validate >/dev/null 2>&1 && ramlog_syslog_restart || true
        printf 'Logger restart failed; previous runtime filter restored; inspect syslog service readiness.\n' >&2;return 1
    fi
    changed=false
    usr_ops_log_line INFO preparation "Quiet SSH filter active; persistent source=$source; known routine sessions suppressed; authentication failures, warnings/errors and unknown messages retained"
)

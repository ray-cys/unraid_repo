# shellcheck shell=bash
# Scheduled baseline reservation; transient /run evidence, never another scheduler.
BASELINE_ADMISSION_WAIT_SECONDS=${BASELINE_ADMISSION_WAIT_SECONDS:-1920}
BASELINE_ADMISSION_REQUEST=${BASELINE_ADMISSION_REQUEST:-/run/media-integrity-baseline-request.json}
BASELINE_ADMISSION_LOCK=${BASELINE_ADMISSION_LOCK:-/run/media-integrity-baseline-admission.lock}
BASELINE_ADMISSION_OWNED=false
BASELINE_ADMISSION_FD=''

integrity_process_start() {
    local row
    IFS= read -r row <"/proc/$1/stat" || return 1
    row=${row##*) };set -- $row
    printf '%s\n' "${20}"
}
integrity_baseline_pending() {
    local pid token boot expiry now gate
    [[ -f "$BASELINE_ADMISSION_REQUEST" && ! -L "$BASELINE_ADMISSION_REQUEST" && ! -L "$BASELINE_ADMISSION_LOCK" ]] || return 1
    [[ $(stat -c %u "$BASELINE_ADMISSION_REQUEST") == "$EUID" ]] || return 1
    (( $(stat -c %s "$BASELINE_ADMISSION_REQUEST")<=4096 )) || return 1
    read -r pid token boot expiry < <(jq -er 'select(.schema==1 and .role=="media_integrity_audit" and .mode=="baseline")|[.pid,.start,.boot,.expires]|@tsv' "$BASELINE_ADMISSION_REQUEST") || return 1
    [[ "$pid" =~ ^[1-9][0-9]*$ && "$expiry" =~ ^[0-9]+$ ]] || return 1
    now=$(date +%s)
    (( expiry>now && expiry<=now+2040 )) || return 1
    [[ "$boot" == "$(cat /proc/sys/kernel/random/boot_id)" && "$token" == "$(integrity_process_start "$pid" 2>/dev/null)" ]] || return 1
    kill -0 "$pid" 2>/dev/null || return 1
    exec {gate}>"$BASELINE_ADMISSION_LOCK" || return 1
    if flock -n "$gate";then exec {gate}>&-;return 1;fi
    exec {gate}>&-
}
integrity_baseline_release() {
    if [[ "$BASELINE_ADMISSION_OWNED" == true ]];then
        if [[ -f "$BASELINE_ADMISSION_REQUEST" && ! -L "$BASELINE_ADMISSION_REQUEST" ]] && jq -e --argjson pid "$BASHPID" '.pid==$pid' "$BASELINE_ADMISSION_REQUEST" >/dev/null 2>&1;then
            rm -f -- "$BASELINE_ADMISSION_REQUEST"
        fi
        BASELINE_ADMISSION_OWNED=false
    fi
    if [[ -n "$BASELINE_ADMISSION_FD" ]];then exec {BASELINE_ADMISSION_FD}>&-;BASELINE_ADMISSION_FD='';fi
}
integrity_baseline_acquire() {
    local start now token temp owner_pid=$BASHPID
    [[ "$BASELINE_ADMISSION_WAIT_SECONDS" =~ ^[1-9][0-9]*$ ]] && ((BASELINE_ADMISSION_WAIT_SECONDS<=1920)) || return 2
    [[ ! -L "$BASELINE_ADMISSION_REQUEST" && ! -L "$BASELINE_ADMISSION_LOCK" ]] || return 2
    exec {BASELINE_ADMISSION_FD}>"$BASELINE_ADMISSION_LOCK" || return 2
    if ! flock -n "$BASELINE_ADMISSION_FD";then integrity_baseline_release;return 76;fi
    start=$(date +%s);token=$(integrity_process_start "$owner_pid") || { integrity_baseline_release;return 2; }
    temp=$(mktemp "${BASELINE_ADMISSION_REQUEST}.XXXXXX") || { integrity_baseline_release;return 2; }
    if ! jq -n --argjson pid "$owner_pid" --arg start "$token" --arg boot "$(cat /proc/sys/kernel/random/boot_id)" --argjson expires "$((start+BASELINE_ADMISSION_WAIT_SECONDS+5))" \
        '{schema:1,role:"media_integrity_audit",mode:"baseline",pid:$pid,start:$start,boot:$boot,expires:$expires}' >"$temp" || ! mv -f -- "$temp" "$BASELINE_ADMISSION_REQUEST";then
        rm -f -- "$temp";integrity_baseline_release;return 2
    fi
    BASELINE_ADMISSION_OWNED=true
    while ! flock -n 9;do
        now=$(date +%s)
        if ((now-start>=BASELINE_ADMISSION_WAIT_SECONDS));then integrity_baseline_release;return 75;fi
        if (((now-start)%30<2));then printf 'Baseline admission waiting for active integrity worker; elapsed=%ss, limit=%ss (within run deadline).\n' "$((now-start))" "$BASELINE_ADMISSION_WAIT_SECONDS";fi
        sleep 2
    done
    printf 'Baseline admission acquired after %ss; existing worker completed without interruption.\n' "$(( $(date +%s)-start ))"
    integrity_baseline_release
}

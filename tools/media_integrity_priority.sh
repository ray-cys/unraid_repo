# A cheap dispatcher invoked by the existing five-minute monitor. No cron entry.
priority_dispatch() (
    [[ "$AUTO_RECOVERY_ENABLED" == true ]] || return 0
    [[ -d "$STATE_DIR" && ! -L "$STATE_DIR" && -f "$STATE_FILE" && ! -L "$STATE_FILE" ]] || return 0
    [[ "$STATE_DIR" != /mnt/vault/* ]] || mountpoint -q "$VAULT_MOUNT" || return 0
    recovery_valid || return 1
    local script="${BASH_SOURCE[0]}" now work allow="${PRIORITY_DISPATCH_ALLOW_GRAB:-$RECOVERY_ALLOW_GRAB}" fd last=0
    [[ -f "$script" && ! -L "$script" ]] || return 1
    now=$(date +%s)
    exec {fd}>"${PRIORITY_DISPATCH_LOCK:-/run/media-integrity-priority-dispatch.lock}" || return 1
    flock -n "$fd" || return 0
    if [[ "${1:-}" != owned ]] && ! flock -n "$LOCK_FILE" true;then return 0;fi
    [[ ! -L "$STATE_DIR/state/priority-dispatch.json" && ! -L "$STATE_DIR/logs/priority-worker.log" ]] || return 1
    if [[ -f "$STATE_DIR/state/priority-dispatch.json" ]];then
      last=$(jq -er '.launchedAt|select(type=="number")' "$STATE_DIR/state/priority-dispatch.json") || return 1
      ((now-last>=300)) || return 0
    fi
    work=$(mktemp -d /tmp/integrity-priority-plan.XXXXXX) || return 1
    trap 'rm -rf -- "$work"' EXIT
    ( TMP_DIR="$work";unpack_state "$STATE_FILE" ) || return 1
    jq -e -n --slurpfile state "$work/state.json" --slurpfile jobs "$RECOVERY_FILE" --argjson now "$now" --argjson delay "$CONFIRMATION_DELAY_SECONDS" --argjson grab "$( [[ "$allow" == true ]] && recovery_new_window_open && printf true || printf false )" '
      any($jobs[0].actions[];.status=="verifying") or
      any($state[0].files[];.issue.kind=="decode_error" and .issue.identity==.identity and
        (.issue.lastSeen // 0)<=$now-$delay and ((.issue.confirmedRuns // 0)<2 or (.issue.lastSeen // 0)<$now-86400)) or
      ($grab and (any($jobs[0].actions[];.status=="required" or .status=="selected" or .status=="blocked" or .status=="retry_wait") or
        any($state[0].files[];.issue.kind=="decode_error" and .issue.confirmed==true and (.issue.confirmedRuns // 0)>=2 and (.issue.lastSeen // 0)>=$now-48*3600)))' >/dev/null || return 0
    if [[ -f "$STATE_DIR/logs/priority-worker.log" ]] && (( $(stat -c %s "$STATE_DIR/logs/priority-worker.log")>=1048576 ));then
      mv -f "$STATE_DIR/logs/priority-worker.log" "$STATE_DIR/logs/priority-worker.log.1" || return 1
    fi
    jq -n --argjson now "$now" '{schema:1,launchedAt:$now,reason:"Confirmation or retention-priority recovery work; no extra cron"}' >"$work/dispatch"
    mv -f "$work/dispatch" "$STATE_DIR/state/priority-dispatch.json" || return 1
    # Do not inherit the API monitor's locks/export descriptors into a long job.
    # Wait for this short tick to release its own integrity lock before entry.
    (
      local item number
      for item in /proc/"$BASHPID"/fd/*;do
        number=${item##*/};[[ "$number" =~ ^[0-9]+$ ]] || continue
        ((number<=2)) || eval "exec ${number}>&-"
      done
      export RECOVERY_ALLOW_GRAB="$allow"
      exec nohup setsid /bin/bash -c '
        exec {gate}>"$2";flock -w 15 "$gate" || exit 0
        exec {gate}>&-
        exec /bin/bash "$1" --priority-work
      ' integrity-priority "$script" "$LOCK_FILE"
    ) </dev/null >>"$STATE_DIR/logs/priority-worker.log" 2>&1 &
)

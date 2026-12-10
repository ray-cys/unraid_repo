# Retry only a pending media sample under another backup's already-owned ISS lease.
# No wake, copy replay, shutdown, library mutation or separate notification.
media_retry_under_lease() (
    local token="${ISS_PARENT_LEASE_TOKEN:-}" parent="${ISS_PARENT_REMOTE:-}" success="$STATUS_DIR/backup_media_remote.last-success.json" status="$STATUS_DIR/backup_media_remote.json" digest policy run state tmp result rc=0 lockfd exportfd
    [[ "$token" =~ ^[A-Za-z0-9_-]{1,100}$ && "$parent" == "$REMOTE" && "$DRY_RUN" == false && "$MEDIA_RESTORE_DRILL_ENABLED" == true ]] || return 75
    [[ $(sd_pressure_workers 2) == 2 ]] || return 75
    mountpoint -q /mnt/vault && [[ -f "$success" && ! -L "$success" && -f "$status" && ! -L "$status" ]] || return 75
    exec {lockfd}>"$LOCK_FILE";flock -n "$lockfd" || return 75
    exec {exportfd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}";flock -s -n "$exportfd" || return 75
    jq -e --argjson now "$(date +%s)" '.schema==2 and .name=="backup_media_remote" and .status=="OK" and .copy=="OK" and .verification=="rsync_transfer_verified" and .epoch<=$now and .epoch>=$now-691200 and (.jobs|length)>0 and all(.jobs[];.exitCode==0)' "$success" >/dev/null || return 75
    jq -e '.copy=="OK" and .verification=="rsync_transfer_verified" and (.mediaRestore.status|IN("UNVERIFIED","FAILED","not_started"))' "$status" >/dev/null || return 75
    jq -e --argjson copyAt "$(jq -r .epoch "$success")" --argjson now "$(date +%s)" '.epoch>=$copyAt and .epoch<=$now' "$status" >/dev/null || return 75
    policy=$(printf '%s\0' "$REMOTE" "${BACKUP_JOBS[@]}" "${MIRROR_PROTECTED_PATHS[@]}" "${DEFAULT_EXCLUDES[@]}" "${RSYNC_BASE_ARGS[@]}"|sha256sum|cut -d ' ' -f1)
    [[ $(jq -r .policySha256 "$success") == "$policy" && $(jq -r .remote "$success") == "$REMOTE" ]] || return 75
    run=$(jq -er '.runId|select(test("^[A-Za-z0-9_-]{1,80}$"))' "$success") || return 75
    state="$LOG_DIR/state/opportunistic-drill.json";[[ ! -L "$state" ]] || return 75
    if [[ -f "$state" ]] && jq -e --arg run "$run" --argjson now "$(date +%s)" '.sourceRunId==$run and (.attempts>=3 or .lastAttemptAt>$now-21600)' "$state" >/dev/null;then return 75;fi
    backup_transport_init || return 75
    trap '[[ -z "$BACKUP_TMP" ]] || rm -rf -- "$BACKUP_TMP"' EXIT
    backup_lease_alive() { BACKUP_SSH_COMMAND_TIMEOUT=8 backup_ssh "test \"\$(cat /run/hubble-iss-backup.lock.owner)\" = '$token'" >/dev/null; }
    backup_lease_alive || return 75
    local horizon="${MEDIA_DYNAMIC_RECEIPT:-/mnt/vault/cloud/logs/script/media_stack_report/receipts/dynamic-policy.json}" next=0 now
    now=$(date +%s)
    if [[ -f "$horizon" && ! -L "$horizon" ]];then
        next=$(jq -r --argjson now "$now" 'if .schema==1 and .valid==true and .validUntil>=$now then [.protectedSlots[]?|select(.at>$now)|.at]|min//0 else 0 end' "$horizon") || next=0
        [[ "$next" =~ ^[0-9]+$ ]] || return 75
        ((next==0 || next-now>=210)) || return 75
    fi
    digest=$(sha256sum "$success"|cut -d ' ' -f1);LEASE_TOKEN=$token
    MEDIA_RESTORE_DRILL_SECONDS=$((MEDIA_RESTORE_DRILL_SECONDS<180?MEDIA_RESTORE_DRILL_SECONDS:180));MEDIA_RESTORE_DRILL_FILES=1
    LOG_FILE=/dev/null;RUN_STAMP="retry_$(date +%Y%m%d_%H%M%S)_$$"
    mkdir -p "$LOG_DIR/state" "$LOG_DIR/receipts" || return 75
    tmp=$(mktemp "$LOG_DIR/state/.drill-retry.XXXXXX") || return 75
    if [[ -f "$state" ]];then cp "$state" "$tmp";else printf '{}' >"$tmp";fi
    jq --arg run "$run" --argjson now "$(date +%s)" '{sourceRunId:$run,lastAttemptAt:$now,attempts:(if .sourceRunId==$run then (.attempts//0)+1 else 1 end)}' "$tmp" >"$tmp.next" && mv "$tmp.next" "$state" || return 75;rm -f "$tmp"
    log() { :; }
    media_mirror_drill || rc=$?
    backup_lease_alive && [[ $(sha256sum "$success"|cut -d ' ' -f1) == "$digest" ]] || return 75
    result="$LOG_DIR/receipts/media-restore-latest.json"
    jq -e --arg run "$RUN_STAMP" '.schema==1 and .run==$run' "$result" >/dev/null || return 1
    tmp=$(mktemp "$STATUS_DIR/.media-drill-followup.XXXXXX") || return 1
    jq --argjson sample "$(cat "$result")" --arg source "$run" --arg policy "$policy" --arg summary "$MD_SUMMARY" '.mediaRestore={status:$sample.status,summary:$summary,epoch:$sample.epoch,sourceRunId:$source,policySha256:$policy,opportunistic:true,resolvedPreviousUnverified:(.status=="WARNING" and .mediaRestore.status=="UNVERIFIED" and .retention=="OK" and .notification=="sent" and .shutdown=="offline_observed" and ((.lastError//"")=="") and $sample.status=="OK")} | .restoreFollowupAt=$sample.epoch' "$status" >"$tmp" && mv "$tmp" "$status" || return 1
    jq -nc --arg status "$MD_STATUS" --arg summary "$MD_SUMMARY" '{attempted:true,status:$status,summary:$summary}'
    return "$rc"
)

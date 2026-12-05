# Latest-report attachments use the existing mail transport, never system-file edits.
usr_report_notify() (
    local arg native=false rc=0 temp reason message_index=-1 i
    local -a command=("$@")
    for arg in "${command[@]}";do case "$arg" in /usr/local/emhttp/webGui/scripts/notify|/usr/local/emhttp/plugins/dynamix/scripts/notify) native=true;;esac;done
    if [[ "$native" != true ]];then "${command[@]}";return $?;fi
    if ! mountpoint -q /mnt/vault;then "${command[@]}";return $?;fi
    temp=$(mktemp -d /tmp/user-report-email.XXXXXX) || return 1
    trap 'rm -rf -- "$temp"' EXIT
    chmod 700 "$temp"
    printf '%s\0' "${command[@]}" >"$temp/native.args";chmod 600 "$temp/native.args"
    usr_report_program >"$temp/delivery.php" || return 1
    timeout --signal=TERM --kill-after=5 35 php "$temp/delivery.php" send "$OPS_SCRIPT_ID" "/mnt/vault/cloud/logs/script/$OPS_SCRIPT_ID" "$USR_REPORT_FILE" "$temp/native.args" "${OPS_RUN_ID:-${RUN_ID:-${RUN_STAMP:-$$}}}" "$temp/queued-id" 2>"$temp/error" || rc=$?
    if ((rc==0));then return 0;fi
    if [[ -f "$temp/queued-id" ]];then
        local queued_id root="/mnt/vault/cloud/logs/script/$OPS_SCRIPT_ID/state/notification-delivery"
        queued_id=$(cat "$temp/queued-id")
        if [[ "$queued_id" =~ ^[a-f0-9]{64}$ ]] && { [[ -f "$root/pending/$queued_id/record.json" ]] || jq -e --arg id "$queued_id" '.id==$id and .status=="email_accepted"' "$root/latest.json" >/dev/null 2>&1; };then
            printf 'Report email is owned by the durable delivery queue; no native email replay performed.\n' >&2
            return 0
        fi
    fi
    # Once a message owns a durable snapshot, the PHP helper retains retry
    # ownership. Code 72 means no attachment email was submitted: native fallback.
    if ((rc==72));then
        reason="Attachment unavailable; summary sent through Unraid. Latest local report: $USR_REPORT_FILE"
        for ((i=0;i<${#command[@]};i++));do [[ "${command[$i]}" != -m ]] || message_index=$((i+1));done
        if ((message_index>=0));then command[$message_index]+=$'\n\n'"$reason";else command+=(-m "$reason");fi
        "${command[@]}";return $?
    fi
    cat "$temp/error" >&2
    return "$rc"
)

usr_report_retry_all() (
    local temp rc=0
    case "$0" in /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) ;;*) return 0;;esac
    mountpoint -q /mnt/vault || return 0
    temp=$(mktemp -d /tmp/user-report-retry.XXXXXX) || return 1
    trap 'rm -rf -- "$temp"' EXIT
    usr_report_program >"$temp/delivery.php" || return 1
    timeout --signal=TERM --kill-after=5 40 php "$temp/delivery.php" retry || rc=$?
    return "$rc"
)

# Format a completed producer report without calling the notifier or any API.
# The caller holds its normal report lock; failed formatting preserves its input.
usr_report_format_file() (
    local report="$1" temp
    [[ -f "$report" && ! -L "$report" ]] || return 1
    temp=$(mktemp -d /tmp/user-report-format.XXXXXX) || return 1
    trap 'rm -rf -- "$temp"' EXIT
    usr_report_program >"$temp/format.php" || return 1
    timeout --kill-after=5 20 php "$temp/format.php" format "$report" >"$temp/report.txt" || return $?
    [[ -s "$temp/report.txt" ]] || return 1
    # Publish beside the destination so replacement is atomic on the same mount.
    local next;next=$(mktemp "${report%/*}/.readable-report.XXXXXX") || return 1
    trap 'rm -rf -- "$temp";rm -f -- "${next:-}"' EXIT
    cat "$temp/report.txt" >"$next" && chmod --reference="$report" "$next" && touch --reference="$report" "$next" && mv -f -- "$next" "$report"
)

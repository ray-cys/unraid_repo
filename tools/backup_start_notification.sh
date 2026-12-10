# shellcheck shell=bash
# Embedded in both remote producers. This is progress delivery, never the final
# outcome latch. A single run marker serializes adaptive workers and retries.
BACKUP_START_NOTIFY_ENABLED="${BACKUP_START_NOTIFY_ENABLED:-true}"
BACKUP_START_NOTIFY_REMINDER_SECONDS="${BACKUP_START_NOTIFY_REMINDER_SECONDS:-86400}"
BACKUP_START_CONTEXT_READY=false
BACKUP_WAKE_STATE='Readiness not checked'
BACKUP_WAKE_STARTED_AT=0
BACKUP_READY_AT=0

backup_start_prepare() {
    local identity="$1" work="$2" descriptor label source destination rest
    BACKUP_START_CONTEXT_READY=false
    [[ "$BACKUP_START_NOTIFY_ENABLED" == true && "${DRY_RUN:-false}" != true ]] || return 0
    [[ -d "$work" && -d "$LOG_DIR" && "$BACKUP_START_NOTIFY_REMINDER_SECONDS" =~ ^[1-9][0-9]*$ ]] || return 0
    BACKUP_START_ID="$identity"
    BACKUP_START_MARKER="$work/start-notification.attempted"
    BACKUP_START_STATE="$LOG_DIR/state/start-notification.json"
    BACKUP_START_JOBS=''
    for descriptor in "${BACKUP_JOBS[@]}";do
        IFS='|' read -r label source destination rest <<<"$descriptor"
        BACKUP_START_JOBS+="- $label: $source"$'\n'
    done
    BACKUP_START_CONTEXT_READY=true
}

backup_start_notify() (
    [[ "${BACKUP_START_CONTEXT_READY:-false}" == true && "${DRY_RUN:-false}" != true ]] || return 0
    local label="$1" source="$2" destination="$3" fd now previous='' accepted=0 status=failed next body waited=0
    [[ ! -L "$BACKUP_START_MARKER" && ! -L "$BACKUP_START_STATE" ]] || return 0
    exec {fd}>"$BACKUP_START_MARKER.lock" || return 0
    flock -x -w 40 "$fd" || return 0
    [[ ! -e "$BACKUP_START_MARKER" ]] || return 0
    # Mark ATTEMPT before delivery. A timeout may follow accepted mail; another
    # worker must never replay it. Persistent native delivery retries retain the
    # original timestamp/context, rather than manufacturing a new start event.
    : >"$BACKUP_START_MARKER" || return 0
    now=$(date +%s)
    if [[ -f "$BACKUP_START_STATE" ]];then
        if ! jq -e '.schema==1 and (.identity|type)=="string" and (.lastAcceptedAt|type)=="number"' "$BACKUP_START_STATE" >/dev/null;then
            backup_start_log 'Startup notification evidence is invalid; preserved for review; transfer continues';return 0
        fi
        IFS=$'\t' read -r previous accepted < <(jq -r '[.identity,.lastAcceptedAt]|@tsv' "$BACKUP_START_STATE")
        if [[ "$previous" == "$BACKUP_START_ID" ]] && ((accepted>0 && now>=accepted && now-accepted<BACKUP_START_NOTIFY_REMINDER_SECONDS));then return 0;fi
    fi
    if ((BACKUP_READY_AT>0 && BACKUP_WAKE_STARTED_AT>0 && BACKUP_READY_AT>=BACKUP_WAKE_STARTED_AT));then waited=$((BACKUP_READY_AT-BACKUP_WAKE_STARTED_AT));fi
    body="BACKUP TRANSFER STARTING"$'\n\n'
    body+="READINESS"$'\n'
    body+="Destination: $DEST_NAS"$'\n'
    body+="$BACKUP_WAKE_STATE"$'\n'
    body+="SSH, array, destination space and transfer checks passed. Readiness wait: ${waited}s."$'\n\n'
    body+="TRANSFER"$'\n'
    body+="Started: $(date '+%Y-%m-%d %H:%M:%S %Z')"$'\n'
    body+="First job: $label"$'\n'
    body+="Source: $source"$'\n'
    body+="Destination path: ${destination#*:}"$'\n\n'
    body+="BACKUP SCOPE"$'\n'"${BACKUP_START_JOBS:0:6000}"
    [[ "${OPS_SCRIPT_ID:-}" != backup_vault_remote ]] || body+="SABnzbd: configuration ZIPs only; NZBs excluded."$'\n'
    body+=$'\n'"NEXT UPDATE"$'\n'"Copy, verification and shutdown results will follow when this run finishes. No action is needed for this start notice."
    if [[ -x "$NOTIFY_BIN" ]] && USR_OPS_DELIVERY_CONTEXT="startup:$OPS_SCRIPT_ID:$BACKUP_START_ID" \
       usr_ops_notify timeout --kill-after=5 30 "$NOTIFY_BIN" -i normal -s "$NOTIFY_SUBJECT" -d 'ISS ready; backup transfer starting' -m "$body";then
        status=sent;accepted="$now"
    else
        [[ "$previous" == "$BACKUP_START_ID" ]] || accepted=0
        backup_start_log 'Startup notification delivery unavailable/failed; transfer continues and final failure notification remains enabled'
    fi
    next=$(mktemp "$LOG_DIR/.start-notification.XXXXXX") || return 0
    if jq -n --arg identity "$BACKUP_START_ID" --arg delivery "$status" --arg wake "$BACKUP_WAKE_STATE" --arg job "$label" \
      --argjson at "$now" --argjson accepted "$accepted" --argjson ready "$BACKUP_READY_AT" --argjson wait "$waited" \
      '{schema:1,identity:$identity,deliveryStatus:$delivery,attemptedAt:$at,lastAcceptedAt:$accepted,readyAt:$ready,readinessWaitSeconds:$wait,wake:$wake,firstJob:$job}' >"$next";then
        chmod 600 "$next" && sync -- "$next" && mv "$next" "$BACKUP_START_STATE" && sync -- "$LOG_DIR" || rm -f "$next"
    else rm -f "$next";fi
    return 0
)

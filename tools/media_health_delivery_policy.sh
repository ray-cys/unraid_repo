# shellcheck shell=bash
# Normal workflow changes accumulate for one accepted email per 24 hours.
# Confirmed service/control-plane errors bypass the cadence once per incident, with a six-hour same-service recurrence limit.
monitor_delivery_urgent_jq() {
    cat <<'URGENT_JQ'
def urgent_key: if .classification=="ARR_HEALTH_ERROR" then (.source // "Monitor")+":native-health:"+(.title // "unknown") else .issueKey end;
def urgent:
  .severity=="ERROR" and (.event // "new")!="reminder" and
  ((.classification // "")|test("^(SERVICE_API_UNAVAILABLE|ARR_HEALTH_ERROR|MONITOR_STATE_INVALID|MONITOR_EXECUTION_FAILED|MONITOR_SCAN_FAILURE|ARR_AUTOMATION_STATE|ARR_POLICY_AUTOMATION|IMPORT_RECEIPT_STATE)$"));
URGENT_JQ
}
monitor_delivery_selection() {
    local input="$1" output="$2" now="$3" tmp="$TMP_DIR/state.delivery-policy.json"
    MONITOR_DELIVERY_KIND=routine
    [[ "${MONITOR_OUTBOX_ACTIVE:-false}" == true ]] || { cp "$input" "$output";return; }
    jq '.monitor.notification.delivery //= {schema:1,lastRoutineAcceptedAt:(.monitor.notification.lastSuccessAt // 0),lastRoutineAttemptAt:0,lastUrgentAcceptedAt:0,lastUrgentAttemptAt:0,urgentSignatures:{}}' "$STATE_FILE" >"$tmp" && save_state "$tmp" || return 1
    jq -e '.monitor.notification.delivery|.schema==1 and all(.lastRoutineAcceptedAt,.lastRoutineAttemptAt,.lastUrgentAcceptedAt,.lastUrgentAttemptAt;type=="number" and .>=0) and (.urgentSignatures|type)=="object"' "$STATE_FILE" >/dev/null || return 1
    if jq -e --argjson now "$now" --argjson hours "$ROUTINE_NOTIFICATION_INTERVAL_HOURS" '.monitor.notification.delivery|$now>=.lastRoutineAcceptedAt+$hours*3600 and $now>=.lastRoutineAttemptAt+3600' "$STATE_FILE" >/dev/null;then
      cp "$input" "$output";return
    fi
    MONITOR_DELIVERY_KIND=urgent
    jq -c --slurpfile state "$STATE_FILE" --argjson now "$now" --argjson repeatHours "$URGENT_NOTIFICATION_REPEAT_HOURS" "$(monitor_delivery_urgent_jq)"'select(urgent)|. as $r|($state[0].monitor.notification.delivery.urgentSignatures[urgent_key]) as $old|
      select($old==null or (($state[0].issues[$r.issueKey].firstSeen // .queuedAt // 0)>($old.firstSeen // 0) and $now>=$old.at+$repeatHours*3600))' "$input" >"$output" || return 1
    if ! jq -e --argjson now "$now" '.monitor.notification.delivery|$now>=.lastUrgentAttemptAt+3600 or .lastUrgentAttemptAt<=.lastUrgentAcceptedAt' "$STATE_FILE" >/dev/null;then : >"$output";fi
}
monitor_delivery_attempt() {
    [[ "${MONITOR_OUTBOX_ACTIVE:-false}" == true ]] || return 0
    local tmp="$TMP_DIR/state.delivery-attempt.json"
    jq --arg kind "$MONITOR_DELIVERY_KIND" --argjson now "$(date +%s)" '.monitor.notification.delivery[if $kind=="routine" then "lastRoutineAttemptAt" else "lastUrgentAttemptAt" end]=$now' "$STATE_FILE" >"$tmp" && save_state "$tmp" && commit_state_transaction notification-delivery-attempt
}
monitor_delivery_accepted() {
    [[ "${MONITOR_OUTBOX_ACTIVE:-false}" == true ]] || return 0
    local page="$1" tmp="$TMP_DIR/state.delivery-accepted.json"
    jq --slurpfile page "$page" --arg kind "$MONITOR_DELIVERY_KIND" --argjson now "$(date +%s)" "$(monitor_delivery_urgent_jq)"'
      .monitor.notification.delivery[if $kind=="routine" then "lastRoutineAcceptedAt" else "lastUrgentAcceptedAt" end]=$now |
      reduce ($page[]|select(urgent)) as $r (.;.monitor.notification.delivery.urgentSignatures[($r|urgent_key)]={signature:$r.signature,at:$now,firstSeen:(.issues[$r.issueKey].firstSeen // $r.queuedAt // $now)}) |
      .monitor.notification.delivery.urgentSignatures|=with_entries(select(.value.at>=$now-7*86400))' "$STATE_FILE" >"$tmp" && save_state "$tmp" && commit_state_transaction notification-delivery-accepted
}

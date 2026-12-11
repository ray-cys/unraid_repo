# shellcheck shell=bash
# Apply the existing resolution transition once for an already-guarded key batch.
# No notification is published before this checkpoint validates and saves.
# Pending delivery keys share the transition checkpoint, so interruption cannot
# lose unresolved notification work between resolution and outbox insertion.
mark_issues_resolved() {
    local keys="$1" now="$2" tmp="$TMP_DIR/state.resolved.json"
    jq --slurpfile rows "$keys" --argjson now "$now" \
      --argjson flapEnabled "$FLAP_DETECTION_ENABLED" \
      --argjson transitionCutoff "$((now-FLAP_WINDOW_MINUTES*60))" \
      --argjson flapThreshold "$FLAP_TRANSITION_THRESHOLD" \
      --argjson flapSuppressionSeconds "$((FLAP_SUPPRESSION_MINUTES*60))" '
      reduce ($rows[]|select(._resume!=true)|.key) as $key (.;
        if .issues[$key] then
            (.issues[$key] // {}) as $old
            |
            ($old.active // false) as $wasActive
            |
            (
                ($old.transitionTimestamps // [])
                | map(
                    select(
                        type == "number"
                        and . >= $transitionCutoff
                    )
                  )
            ) as $recentTransitions
            |
            (
                if $wasActive
                then $recentTransitions + [$now]
                else $recentTransitions
                end
            ) as $transitions
            |
            (($old.flappingUntil // 0) > $now) as $wasFlapping
            |
            (
                $flapEnabled
                and $wasActive
                and (($transitions | length) >= $flapThreshold)
                and ($wasFlapping | not)
            ) as $startFlapping
            |
            .monitor.pendingResolutions[$key]={resolvedAt:$now}
            | .issues[$key].active = false
            |
            .issues[$key].resolvedAt = $now
            |
            .issues[$key].transitionTimestamps = $transitions
            |
            .issues[$key].flappingUntil = (
                if $startFlapping
                then $now + $flapSuppressionSeconds
                else ($old.flappingUntil // 0)
                end
            )
            |
            .issues[$key].flappingStartedAt = (
                if $startFlapping
                then $now
                else ($old.flappingStartedAt // 0)
                end
            )
            |
            .issues[$key].acknowledgedSignature = ""
            |
            .issues[$key].acknowledgedAt = 0
            |
            .issues[$key].acknowledgementNote = ""

        else
            .
        end
      )' "$STATE_FILE" >"$tmp" && save_state "$tmp"
}

finish_resolution_batch() {
    local rows="$1" tmp="$TMP_DIR/state.resolution-finished.json"
    jq --slurpfile rows "$rows" 'reduce $rows[] as $r (.;del(.monitor.pendingResolutions[$r.key]))' "$STATE_FILE" >"$tmp" && save_state "$tmp"
}

lifecycle_validation_jq() {
    cat <<'LIFECYCLE_VALIDATION_JQ'
def lifecycle_extensions_valid:
  .monitor.pendingResolutions==null or
  ((.monitor.pendingResolutions|type)=="object" and
   all(.monitor.pendingResolutions|to_entries[];(.key|length)>0 and
     (.value.resolvedAt|type)=="number" and .value.resolvedAt>0 and (.value.resolvedAt|floor)==.value.resolvedAt));
LIFECYCLE_VALIDATION_JQ
}

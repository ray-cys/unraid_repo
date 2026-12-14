# Choose at most the configured four targets per app/window. Unknown legacy
# rows still require the fresh builder; native dates only prioritize discovery.
automation_select_missing() {
    local app="$1" catalogue="$2" output="$3"
    jq --arg app "$app" --argjson now "$START_TIME" --argjson limit "$AUTOMATION_MISSING_CANDIDATES_PER_APP" --slurpfile wanted "$catalogue" '
      def epoch:if type=="string" then (try(sub("\\.[0-9]+Z$";"Z")|fromdateiso8601) catch 0) else 0 end;
      .missing[$app] as $m | .actions as $actions |
      [$wanted[0].records[]|. as $e|select(($m.baselineIds|index($e.id))==null) |
        select(all($actions[];.app!=$app or .kind!="missing-search" or .targetId!=$e.id or .startedAt<$now-7*86400)) |
        ([ $actions[]|select(.app==$app and .kind=="missing-search" and .targetId==$e.id)]|sort_by(.startedAt)|last) as $a |
        (if $app=="Sonarr" then [(.airDateUtc|epoch)] else [(.digitalRelease|epoch),(.physicalRelease|epoch)] end | map(select(.>0))) as $dates |
        select(($dates|length)==0 or any($dates[];.<=($now-(if $app=="Sonarr" then 86400 else 0 end)))) |
        select($a.releaseEligibility!="awaiting_release" or any([($a.releaseEvidence.digitalRelease|epoch),($a.releaseEvidence.physicalRelease|epoch)][];.>0 and .<=$now)) |
        .+{_priority:(if $a.releaseEligibility=="released" then 0 else 1 end),_checked:($m.assessed[(.id|tostring)].checkedAt // 0)}] |
      sort_by(._checked,._priority,.id)|.[:$limit]|map(del(._priority,._checked))' "$AUTOMATION_STATE_FILE" >"$output"
}

automation_missing_searches() {
    automation_window_open || return 0
    local app root key wanted="$TMP_DIR/automation-wanted.json" baseline window count selected="$TMP_DIR/automation-selected.json"
    local item target parent kind candidate="$TMP_DIR/automation-missing-candidate.json" hash previous
    window=$(jq -r --argjson now "$START_TIME" --argjson width "$AUTOMATION_BATCH_WINDOW_MINUTES" '.monitor.sabSchedule | if .mode=="continuous" then ($now/($width*60)|floor|tostring) else (.lastResumeAt|tostring) end' "$STATE_FILE")
    for app in Sonarr Radarr; do
        previous=$(jq -r --arg app "$app" '.missing[$app].window // ""' "$AUTOMATION_STATE_FILE")
        automation_app_controls_ready "$app" search || continue
        jq -e --arg app "$app" '(.missing[$app].surveyError // "")==""' "$AUTOMATION_STATE_FILE" >/dev/null || continue
        IFS=$'\t' read -r root key < <(arr_reconciliation_connection "$app")
        if ! automation_missing_cache "$app" "$wanted"; then
            debug_log "$app missing-media selection waits for complete, fresh incremental catalogue coverage"
            continue
        fi
        baseline=$(jq -r --arg app "$app" '.missing[$app].baselineAt // 0' "$AUTOMATION_STATE_FILE")
        if ((baseline==0)); then
            # Existing missing backlogs have unknown deletion history at deploy.
            # Preserve them rather than redownloading something deleted in Plex.
            automation_state_update '.missing[$app] += {baselineAt:$now,baselineIds:[$wanted[0].records[].id],surveyedAt:$now,window:$window,cursor:0,selected:[]}' \
              --arg app "$app" --argjson now "$START_TIME" --arg window "$window" --slurpfile wanted "$wanted" || return 1
            count=$(jq '.records|length' "$wanted")
            automation_event "missing-baseline:$app" "$app" 'Missing-media search baseline recorded' \
              "Preserved $count pre-existing missing monitored item(s), whose prior Plex deletion intent cannot be proven. Seven-day bounded searches apply to newly missing, never-imported media; existing files, deletion history, holds, queues and tags remain protected." || return 1
            continue
        fi
        if [ "$previous" != "$window" ]; then
            automation_select_missing "$app" "$wanted" "$selected" || return 1
            automation_state_update '.missing[$app].selected=$selected[0] | .missing[$app].window=$window | .missing[$app].surveyedAt=$now | .missing[$app].cursor=((.missing[$app].cursor // 0)+$limit)' \
              --arg app "$app" --arg window "$window" --argjson now "$START_TIME" --argjson limit "$AUTOMATION_MISSING_CANDIDATES_PER_APP" --slurpfile selected "$selected" || return 1
        fi
        while IFS= read -r item; do
            runtime_budget_allows_optional_phase automation-missing-search || return 0
            automation_action_budget || return 0
            target=$(jq -r '.id' <<<"$item")
            automation_state_update '.missing[$app].assessed[$id]={checkedAt:$now,status:"assessed"} |
              .missing[$app].assessed|=with_entries(select(.value.checkedAt>=$cutoff))' \
              --arg app "$app" --arg id "$target" --argjson now "$START_TIME" --argjson cutoff "$((START_TIME-30*86400))" || return 1
            if [ "$app" = Sonarr ]; then parent=$(jq -r '.seriesId' <<<"$item"); kind=episode; else parent="$target"; kind=movie; fi
            if media_recovery_app_held "$app" "$parent"; then debug_log "Missing search deferred for recovery-held $app parent $parent";continue;fi
            jq -e --arg app "$app" --argjson target "$target" --argjson cutoff "$((START_TIME-7*86400))" 'all(.actions[]; .app!=$app or .kind!="missing-search" or .targetId!=$target or .startedAt<$cutoff)' "$AUTOMATION_STATE_FILE" >/dev/null || continue
            automation_build_missing_candidate "$app" "$target" "$parent" "$kind" "$root" "$key" "$candidate" || continue
            hash=$(jq -Sc 'del(.identity.lastSearchTime,.owner.statistics,.owner.nextAiring,.owner.previousAiring)' "$candidate" | sha256sum | awk '{print $1}')
            automation_observe_candidate "$app:missing:$target" "$hash" || continue
            # Repeat the exact current monitoring, history, queue and native-file
            # checks immediately before the one bounded search submission.
            fetch_arr_queue "$app" "$root" "$key" "$TMP_DIR/automation-current-queue.json" || continue
            if [ "$app" = Sonarr ]; then cp "$TMP_DIR/automation-current-queue.json" "$SONARR_QUEUE"; else cp "$TMP_DIR/automation-current-queue.json" "$RADARR_QUEUE"; fi
            automation_build_missing_candidate "$app" "$target" "$parent" "$kind" "$root" "$key" "$candidate" || continue
            if ! automation_submit_command "$candidate" "$root" "$key"; then
                if jq -e 'any(.actions[]; .status=="intent")' "$AUTOMATION_STATE_FILE" >/dev/null; then return 0; fi
            fi
        done < <(jq -c --arg app "$app" '.missing[$app].selected[]?' "$AUTOMATION_STATE_FILE")
    done
}


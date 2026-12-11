# shellcheck shell=bash
# Read-only catalogue preparation. One native page/application/invocation;
# partial pages never authorize a search or replace a protected legacy baseline.
automation_missing_cache() {
    local app="$1" output="$2"
    jq --arg app "$app" --argjson now "$START_TIME" --argjson age "$((AUTOMATION_MISSING_SURVEY_HOURS*3600))" \
      --argjson max "$AUTOMATION_MISSING_MAX_RECORDS" \
      --argjson lead "$(( ((AUTOMATION_MISSING_MAX_RECORDS+499)/500+2)*MONITOR_EXPECTED_INTERVAL_MINUTES*60 ))" '
      .missing[$app] as $missing | (($missing.surveyedAt // 0)+$age) as $due | $missing.catalogue|select(.schema==1 and (.completedAt|type)=="number" and .completedAt<=$now and .completedAt>=$now-$age and
        (($missing.surveyedAt // 0)==0 or $now<$due-$lead or .completedAt>=$due-$lead) and
        (.records|type)=="array" and (.records|length)==.totalRecords and .totalRecords<=$max and .totalRecords>=0 and
        all(.records[];(.id|type)=="number" and .id>0 and (.id|floor)==.id and
          (if $app=="Sonarr" then (.seriesId|type)=="number" and .seriesId>0 and (.seriesId|floor)==.seriesId else true end)) and
        ([.records[].id]|unique|length)==.totalRecords)|{records,totalRecords,completedAt}' "$AUTOMATION_STATE_FILE" >"$output" || return 1
    [[ -s "$output" ]]
}

automation_missing_survey_error() {
    local app="$1" message="$2" restart="${3:-false}"
    automation_state_update '.missing[$app].surveyError=$message |
      if $restart then .missing[$app].survey={schema:1,status:"collecting",startedAt:$now,page:1,totalRecords:null,records:[],lastAttemptAt:$now,restarts:((.missing[$app].survey.restarts // 0)+1)}
      else .missing[$app].survey.lastAttemptAt=$now end' \
      --arg app "$app" --arg message "$message" --argjson restart "$restart" --argjson now "$START_TIME"
}

automation_prepare_missing_surveys() {
    [[ "$ARR_AUTOMATION_ENABLED" == true ]] && automation_api_ready || return 0
    local app root key page response="$TMP_DIR/missing-survey-page.json" current="$TMP_DIR/missing-survey-current.json"
    local next="$TMP_DIR/missing-survey-next.json" catalogue="$TMP_DIR/missing-survey-cache.json"
    local deadline=$(( $(date +%s)+20 ))
    local max_age=$(( ((AUTOMATION_MISSING_MAX_RECORDS+499)/500+2)*MONITOR_EXPECTED_INTERVAL_MINUTES*60 ))
    for app in Sonarr Radarr;do
      runtime_budget_allows_optional_phase missing-catalogue-survey || break
      (( $(date +%s)<deadline )) || break
      automation_missing_cache "$app" "$catalogue" && continue
      jq --arg app "$app" '(.missing[$app].survey // null)|if .status=="complete" then null else . end' "$AUTOMATION_STATE_FILE" >"$current" || return 1
      if jq -e '.!=null' "$current" >/dev/null;then
        if ! jq -e --argjson max "$AUTOMATION_MISSING_MAX_RECORDS" '
          .schema==1 and (.page|type)=="number" and .page>0 and (.page|floor)==.page and
          .page<=($max/500|ceil)+1 and (.startedAt|type)=="number" and
          (.records|type)=="array" and (.records|length)<=$max and
          all(.records[];(.id|type)=="number" and .id>0 and (.id|floor)==.id) and
          ([.records[].id]|unique|length)==(.records|length) and
          (.totalRecords==null or ((.totalRecords|type)=="number" and .totalRecords>=0 and .totalRecords<=$max))' "$current" >/dev/null;then
          automation_missing_survey_error "$app" 'Saved missing-media page progress is invalid; searches remain held until the progress record is reviewed' || return 1
          continue
        fi
      fi
      if jq -e --argjson now "$START_TIME" --argjson maxAge "$max_age" '.==null or .status=="complete" or .startedAt>$now or $now-.startedAt>$maxAge' "$current" >/dev/null;then
        jq -n --argjson now "$START_TIME" '{schema:1,status:"collecting",startedAt:$now,page:1,totalRecords:null,records:[],lastAttemptAt:0,restarts:0}' >"$current" || return 1
      fi
      page=$(jq -r .page "$current")
      IFS=$'\t' read -r root key < <(arr_reconciliation_connection "$app")
      if ! api_get "$root/wanted/missing?page=$page&pageSize=500&monitored=true" "$key" "$response";then
        # Keep the last successful page cursor; an API retry must not skip rows.
        automation_state_update '.missing[$app].survey=$current[0]' --arg app "$app" --slurpfile current "$current" || return 1
        automation_missing_survey_error "$app" 'Missing-media catalogue page unavailable; successful page progress retained for the next scan; no search authorized by partial coverage' || return 1
        continue
      fi
      if ! jq -e --arg app "$app" --argjson max "$AUTOMATION_MISSING_MAX_RECORDS" '
        (.records|type)=="array" and (.records|length)<=500 and (.totalRecords|type)=="number" and
        .totalRecords>=0 and .totalRecords<=$max and (.totalRecords|floor)==.totalRecords and
        all(.records[];(.id|type)=="number" and .id>0 and (.id|floor)==.id and
          (if $app=="Sonarr" then (.seriesId|type)=="number" and .seriesId>0 and (.seriesId|floor)==.seriesId else true end))' "$response" >/dev/null;then
        automation_missing_survey_error "$app" 'Native missing-media page exceeds the record limit or has an unsupported identity/shape; previous catalogue and baseline retained' true || return 1
        continue
      fi
      # Changed totals or repeated IDs mean pagination shifted. Restart discovery
      # rather than claiming complete coverage from a mixed catalogue generation.
      if ! jq -e --slurpfile c "$current" '($c[0].totalRecords==null or .totalRecords==$c[0].totalRecords) and
        ([.records[].id]+[$c[0].records[].id]|length)==([.records[].id]+[$c[0].records[].id]|unique|length) and
        ((.records|length)>0 or .totalRecords==0) and
        (($c[0].records|length)+(.records|length))<=.totalRecords' "$response" >/dev/null;then
        automation_missing_survey_error "$app" 'Native missing-media catalogue changed during pagination; bounded discovery restarted; existing selected targets and baseline preserved' true || return 1
        continue
      fi
      jq --slurpfile c "$current" --argjson now "$START_TIME" --arg app "$app" '
        $c[0]+{lastAttemptAt:$now,totalRecords:.totalRecords,page:($c[0].page+1),
          records:($c[0].records+[.records[]|if $app=="Sonarr" then {id,seriesId} else {id} end])} |
        .status=(if (.records|length)==.totalRecords then "complete" else "collecting" end)' "$response" >"$next" || return 1
      automation_state_update '.missing[$app].survey=$next[0] | .missing[$app].surveyError="" |
        if $next[0].status=="complete" then
          .missing[$app].catalogue={schema:1,completedAt:$now,totalRecords:$next[0].totalRecords,records:$next[0].records} |
          .missing[$app].survey|=del(.records)
        else . end' --arg app "$app" --slurpfile next "$next" --argjson now "$START_TIME" || return 1
    done
}

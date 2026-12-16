# Close only exact-ID holds absent from a validated, complete native catalogue.
# This is observation reconciliation, not proof of who deleted an entry, an
# import-list exclusion, media absence or a successful script DELETE.
mc_reconcile_absent_retirements() {
    local kind="$1" source="$2" holds actions app idfield next records row id title count
    [[ "${MC_CATALOGUE_COMPLETE:-false}" == true && -f "$source" && ! -L "$source" && -f "$WORK_STATE" && ! -L "$WORK_STATE" ]] || return 1
    case "$kind:${APP_CONTEXT:-}" in
      series:SONARR) holds=seriesRetirements;actions=seriesActions;app=Sonarr;idfield=seriesId;;
      movie:RADARR) holds=movieRetirements;actions=movies;app=Radarr;idfield=movieId;;
      *) return 1;;
    esac
    # An unfinished native write needs its existing exact read-back/exclusion
    # recovery; catalogue absence must never silently finish that journal.
    [[ -f "$PENDING_ACTIONS_FILE" && ! -L "$PENDING_ACTIONS_FILE" ]] || return 1
    jq -e --arg app "$APP_CONTEXT" '.version==1 and (.actions|type)=="object" and all(.actions[];type=="object" and (.app|IN("SONARR","RADARR")) and .app!=$app)' "$PENDING_ACTIONS_FILE" >/dev/null || return 1
    next=$(mktemp "${VERIFY_RUNTIME_DIR:-$STATE_DIR}/.retirement-absence.XXXXXX") || return 1
    records="$next.records"
    if ! jq -ce --slurpfile catalog "$source" --arg holds "$holds" --arg actions "$actions" --arg idfield "$idfield" --arg now "$RUN_AT" --argjson epoch "$(date +%s)" '
      $catalog[0] as $items |
      if ($items|type)!="array" or (all($items[];(.id|type)=="number" and .id>0 and .id==(.id|floor))|not) or ([$items[].id]|unique|length)!=($items|length)
         or ((.[$holds] // {})|type)!="object" or ((.[$actions] // {})|type)!="object"
      then error("Invalid complete catalogue or retirement state") else . end |
      ($items|INDEX(.id|tostring)) as $present |
      [(.[$holds] // {})|to_entries[]|select(.value.startedAt!=null and .value.startedAt!="" and .value.removedFromArrAt==null and .value.suppressed!=true and $present[.key]==null)] as $closed |
      if any($closed[];((.key|test("^[1-9][0-9]*$"))|not) or (.value.startedAt|type)!="string" or .value[$idfield]!=(.key|tonumber)) then error("Invalid retirement ID") else . end |
      reduce $closed[] as $old (.;
        .[$actions][$old.key].retirementHistory=(((.[$actions][$old.key].retirementHistory // [])+
          [{startedAt:$old.value.startedAt,endedAt:$now,outcome:"entry_absent",reason:"Exact ID absent from complete Arr catalogue; removal actor and import exclusion unverified"}])|.[-12:]) |
        .[$holds][$old.key]+={startedAt:null,closedAt:$now,closureReason:"absent_from_complete_catalogue",absentFromArrAt:$now,absentFromArrEpoch:$epoch} |
        del(.[$actions][$old.key].retirementWait) |
        if .performance.pending[$old.key]=="retirement" then del(.performance.pending[$old.key]) else . end) |
      {state:.,closed:[$closed[]|{id:.key,title:(.value.title // ("ID "+.key))}]}' "$WORK_STATE" >"$next";then rm -f "$next";return 1;fi
    count=$(jq '.closed|length' "$next") || { rm -f "$next";return 1; }
    if [[ "$count" == 0 || "$DRY_RUN" == true ]];then
      [[ "$count" == 0 ]] || log INFO "DRY RUN: would close $count $app retirement hold(s) for absent exact IDs; no API or file changes."
      rm -f "$next";return 0
    fi
    jq -c '.closed[]' "$next" >"$records" && jq -c .state "$next" >"$next.state" && mv -f "$next.state" "$WORK_STATE" || { rm -f "$next" "$records" "$next.state";return 1; }
    while IFS= read -r row;do
      id=$(jq -r .id <<<"$row");title=$(jq -r .title <<<"$row")
      queue_retirement_outcome "$app" "$id" "$title" reconciled \
        "Exact $app ID $id is already absent from the complete catalogue. Closed the stale hold; no API deletion, media/bin change or import-list exclusion was performed or inferred." || { rm -f "$next" "$records";return 1; }
      log INFO "$app retirement reconciled: $title (ID=$id) already absent; hold closed, no API or media action."
    done <"$records"
    rm -f "$next" "$records"
}

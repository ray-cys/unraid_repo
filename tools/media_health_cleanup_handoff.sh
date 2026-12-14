# Advisory handoff only. Native import history and guarded cleanup checks retain
# ownership of disposal. An importable preview is never called redundant.
monitor_refresh_cleanup_handoffs() {
    local row id app root key base ledger="$TMP_DIR/handoff-ledger.json" job="$TMP_DIR/handoff-job.json"
    local preview="$TMP_DIR/handoff-preview.json" target="$TMP_DIR/handoff-target.json" owner="$TMP_DIR/handoff-owner.json" file="$TMP_DIR/handoff-file.json"
    local targets="$TMP_DIR/handoff-targets.jsonl" result="$TMP_DIR/handoff-result.json" native parent kind target_id file_id status reason folder
    local deadline=$(( $(date +%s)+15 ))
    while IFS= read -r row;do
      runtime_budget_allows_optional_phase cleanup-handoff || break
      (( $(date +%s)<deadline )) || break
      id=$(jq -r .id <<<"$row");app=$(jq -r .app <<<"$row")
      automation_api_ready "$app" read || continue
      jq --arg id "$id" '.downloadLedger[$id]' "$STATE_FILE" >"$ledger" || return 1
      jq -e --arg id "$id" --slurpfile d "$ledger" '[.history.slots[]?|select((.nzo_id|ascii_downcase)==$id and .status=="Completed" and .name==$d[0].release and (.completed|tonumber)==$d[0].sabCompletedAt)]|select(length==1)|.[0]|{nzo_id,name,storage,completed,category:(.category // .cat)}' "$SAB_HISTORY" >"$job" || continue
      if [[ "$app" == Sonarr ]];then base=$AUTOMATION_SONARR_COMPLETE_ROOT;kind=episode;else base=$AUTOMATION_RADARR_COMPLETE_ROOT;kind=movie;fi
      folder=$(jq -r .storage "$job")
      [[ "$base" == /* && "$base" != / && "$folder" == "$base/"* && "$folder" != *'/../'* && "$folder" != *$'\n'* ]] || continue
      IFS=$'\t' read -r root key < <(arr_reconciliation_connection "$app")
      : >"$targets"
      local valid=true
      while IFS= read -r native;do
        if ! runtime_budget_allows_optional_phase cleanup-handoff-target || (( $(date +%s)>=deadline ));then valid=false;break;fi
        parent=$(jq -r '.seriesId // .movieId' <<<"$native");target_id=$(jq -r '.episodeId // .movieId' <<<"$native")
        api_get "$root/$kind/$target_id" "$key" "$target" || { valid=false;break; }
        file_id=$(jq -r '.episodeFileId // .movieFileId // 0' "$target")
        jq -e --argjson e "$native" --arg kind "$kind" '.hasFile==true and (if $kind=="episode" then .id==$e.episodeId and .seriesId==$e.seriesId and .seasonNumber==$e.seasonNumber and .episodeNumber==$e.episodeNumber and .episodeFileId>0 else .id==$e.movieId and .movieFileId>0 end)' "$target" >/dev/null || { valid=false;break; }
        api_get "$root/${kind}file/$file_id" "$key" "$file" || { valid=false;break; }
        jq -e --argjson id "$file_id" --argjson parent "$parent" --arg kind "$kind" '.id==$id and .size>0 and (.path|type)=="string" and (if $kind=="episode" then .seriesId else .movieId end)==$parent' "$file" >/dev/null || { valid=false;break; }
        local parent_kind=movie;[[ "$app" != Sonarr ]] || parent_kind=series
        api_get "$root/$parent_kind/$parent" "$key" "$owner" || { valid=false;break; }
        jq -e --argjson id "$parent" --arg kind "$kind" '.id==$id and (if $kind=="episode" then .tvdbId else .tmdbId end)>0' "$owner" >/dev/null || { valid=false;break; }
        jq -nc --arg kind "$kind" --slurpfile t "$target" --slurpfile f "$file" --slurpfile p "$owner" \
          '{kind:$kind,targetId:$t[0].id,parentId:$p[0].id,parentExternalId:($p[0].tvdbId // $p[0].tmdbId),seasonNumber:$t[0].seasonNumber,episodeNumber:$t[0].episodeNumber,fileId:$f[0].id,nativePath:$f[0].path,dateAdded:$f[0].dateAdded}' >>"$targets" || return 1
      done < <(jq -c '.targets[]' "$ledger")
      [[ "$valid" == true ]] || continue
      (( $(date +%s)<deadline )) || break
      api_get "$root/manualimport?$(jq -nr --arg folder "$folder" --arg id "$id" '"folder="+($folder|@uri)+"&downloadId="+($id|@uri)+"&filterExistingFiles=false"')" "$key" "$preview" || continue
      jq -e --slurpfile targets "$targets" --arg app "$app" --arg id "$id" --arg folder "$folder" '
        type=="array" and length>0 and all(.[];(.rejections|type)=="array" and (.path==$folder or (.path|startswith($folder+"/"))) and
          (.downloadId==null or (.downloadId|ascii_downcase)==$id) and
          (if $app=="Sonarr" then (.episodes|length)>0 and (.series.id as $p|.series.tvdbId as $external|all(.episodes[];.id as $e|any($targets[];.targetId==$e and .parentId==$p and .parentExternalId==$external)))
           else .movie.id as $m|.movie.tmdbId as $external|any($targets[];.targetId==$m and .parentId==$m and .parentExternalId==$external) end))' "$preview" >/dev/null || continue
      status=preserved_unknown
      reason='Downloaded copy preserved; exact source disposition is unproven. Cleanup retains its independent native, queue and filesystem checks'
      if jq -e 'any(.[];(.rejections|length)==0)' "$preview" >/dev/null;then
        status=preserved_importable
        reason='Library episode/movie exists, but Sonarr/Radarr preview does not reject every retained file as a non-upgrade. Downloaded copy preserved; redundant-download quarantine is not authorized. Automatic evidence rechecks continue; no forced import or library change'
      elif jq -e 'all(.[];all(.rejections[];.reason=="notCustomFormatUpgrade"))' "$preview" >/dev/null;then
        status=native_nonupgrade_review
        reason='Native preview reports a non-upgrade; cleanup must independently prove every source file, current target and exact disposition before quarantine. This advisory is not an import or disposal receipt'
      fi
      jq -n --arg id "$id" --arg app "$app" --arg status "$status" --arg reason "$reason" --argjson now "$START_TIME" --slurpfile job "$job" --slurpfile targets "$targets" \
        --slurpfile preview "$preview" '{schema:1,downloadId:$id,app:$app,status:$status,reason:$reason,checkedAt:$now,authority:"report-only",sab:$job[0],targets:$targets,preview:[$preview[0][]|{path,size,episodeIds:[.episodes[]?.id],seriesId:.series.id,movieId:.movie.id,rejectionReasons:[.rejections[].reason]}]}' >"$result" || return 1
      local tmp="$TMP_DIR/handoff-state.json"
      jq --arg id "$id" --slurpfile r "$result" '.monitor.cleanupHandoffs[$id]=$r[0]' "$STATE_FILE" >"$tmp" && save_state "$tmp" || return 1
    done < <(jq -c --argjson now "$START_TIME" '. as $s|[.issues|to_entries[]|select(.value.active==true and .value.classification=="SAB_RECONCILED_SOURCE_PENDING")|(.key|ltrimstr("SAB:")) as $id|
      $s.downloadLedger[$id]|select(.reconciliationKind=="verified-arr-file-record" and .reconciliationCandidateRuns>=2 and .reconciliationLastScanOk==true and (.targets|length)<=40)|
      {id,app,checked:($s.monitor.cleanupHandoffs[.id].checkedAt // 0)}|select($now-.checked>=21600)]|sort_by(.checked,.id)|.[:2][]' "$STATE_FILE")
    # One latest advisory receipt, atomically replaced. No accumulating reports.
    local export="$STATE_DIR/receipts/cleanup-handoffs.json" stage
    stage=$(mktemp "${export%/*}/.cleanup-handoffs.XXXXXX") || return 1
    jq '{schema:1,observedAt:([.monitor.cleanupHandoffs[]?.checkedAt]|max // 0),authority:"report-only",downloads:(.monitor.cleanupHandoffs // {})}' "$STATE_FILE" >"$stage" || { rm -f "$stage";return 1; }
    if [[ -f "$export" ]] && cmp -s "$stage" "$export";then rm -f "$stage";else chmod 600 "$stage" && mv "$stage" "$export";fi
}

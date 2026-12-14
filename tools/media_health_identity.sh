# shellcheck shell=bash
# Repair monitoring identities only from complete, exact native grab evidence.
# No Arr/SAB mutations, title guesses, tag edits or library file access.
identity_validation_jq() {
    cat <<'IDENTITY_VALIDATION_JQ'
def identity_extensions_valid:
  def pos:type=="number" and .>0 and floor==.;
  (.monitor.identityCorrections==null or ((.monitor.identityCorrections|type)=="object" and
    all(.monitor.identityCorrections|to_entries[]; .key as $id|.value|.latest as $p|
      (.history|type)=="array" and (.history|length)<=4 and .latest.id==$id and (.latest.appliedAt|pos) and
      (.latest.parentId|pos) and (.latest.parentExternalId|pos) and (.latest.app=="Sonarr" or .latest.app=="Radarr") and
      (.latest.targets|type)=="object" and (.latest.targets|length)>0 and (.latest.targets|length)<=40 and
      all(.latest.targets|to_entries[];.key==.value.key and
        (if $p.app=="Sonarr" then .value.type=="episode" and (.value.episodeId|pos) and .value.seriesId==$p.parentId and (.value.seasonNumber|type)=="number" and .value.seasonNumber>=0 and
            (.value.seasonNumber|floor)==.value.seasonNumber and (.value.episodeNumber|pos)
         else .value.type=="movie" and .value.movieId==$p.parentId end) and
        (.value.preFileKnown|type)=="boolean" and (.value.preFileId|type)=="number" and .value.preFileId>=0 and (.value.preFileId|floor)==.value.preFileId))));
IDENTITY_VALIDATION_JQ
}

identity_overlay_jq() {
    cat <<'IDENTITY_OVERLAY_JQ'
def identity_overlay($observations):
  reduce ((.monitor.identityCorrections // {})|to_entries[]) as $c (. ;
    .downloadLedger[$c.key] as $d | $c.value.latest as $p |
    if $d==null or $p==null then . else
      if $p.app!=$d.app or ($p.targets|type)!="object" or ($p.targets|length)==0 or ($p.parentExternalId // 0)<=0
      then error("Invalid authoritative identity correction") else . end |
      def allowed($t): $p.targets[$t.key]!=null and $p.targets[$t.key].type==$t.type and
        (if $t.type=="episode" then $p.targets[$t.key].seriesId==$t.seriesId and $p.targets[$t.key].episodeId==$t.episodeId
         else $p.targets[$t.key].movieId==$t.movieId end);
      [$d.targets[]|select(allowed(.)|not)] as $extra |
      if ($extra|length)==0 then .
      elif any($observations[];.id==$c.key and (.kind=="arrQueue" or .kind=="arrGrabbed") and
           .observedAt>$p.appliedAt and (.identity.key // "")!="" and (allowed(.identity)|not)) then
        .monitor.identityReview[$c.key]={status:"conflict",checkedAt:0,reason:"Fresh native target evidence conflicts with the last authoritative mapping; automatic actions remain held",runs:0}
      else
        .downloadLedger[$c.key].targets|=with_entries(select(allowed(.value)))
      end
    end);
IDENTITY_OVERLAY_JQ
}

identity_review_note() {
    local id="$1" status="$2" reason="$3" tmp="$TMP_DIR/identity-review-note.json"
    jq --arg id "$id" --arg status "$status" --arg reason "$reason" --argjson now "$START_TIME" '
      .monitor.identityReview //= {} | .monitor.identityReview[$id]=((.monitor.identityReview[$id] // {})+
        {status:$status,reason:$reason,checkedAt:$now})' "$STATE_FILE" >"$tmp" && save_state "$tmp"
}

identity_repair_snapshot() {
    local app="$1" id="$2" output="$3" root key parent kind owner_kind target row
    local record="$TMP_DIR/identity-original.json" history="$TMP_DIR/identity-native-history.json" owner="$TMP_DIR/identity-owner.json"
    local object="$TMP_DIR/identity-object.json" targets="$TMP_DIR/identity-targets.jsonl"
    IDENTITY_REPAIR_REASON='Exact identity proof is incomplete; no mapping was rewritten'
    IDENTITY_REPAIR_STATUS=review
    [[ "$id" =~ ^[a-z0-9-]+$ ]] || return 1
    jq -e --arg id "$id" --arg app "$app" '.downloadLedger[$id]|select(.app==$app and .flowEnrolled==true and
      ([.arrImportedAt,.arrFailedAt,.arrIgnoredAt,.arrReconciledAt,.manuallyDismissedAt,.historicalArchivedAt]|map(. // 0)|max)==0 and
      (.targets|type)=="object" and (.targets|length)>0 and (.targets|length)<=40)' "$STATE_FILE" >"$record" || return 1
    # An existing action journal is immutable evidence; never retarget it.
    if [[ -f "${AUTOMATION_STATE_FILE:-}" ]];then
      automation_document_valid "$AUTOMATION_STATE_FILE" actions && jq -e --arg id "$id" 'all(.actions[];(.downloadId // "")!=$id)' "$AUTOMATION_STATE_FILE" >/dev/null || return 1
    fi
    if [[ -e "${POLICY_STATE_FILE:-}" ]];then
      policy_validate_journal "$POLICY_STATE_FILE" && jq -e --arg id "$id" '.actions[$id]==null' "$POLICY_STATE_FILE" >/dev/null || return 1
    fi
    if [[ -e "${PACK_STATE_FILE:-}" ]];then
      pack_document_valid "$PACK_STATE_FILE" && jq -e --arg id "$id" '.jobs[$id]==null or (.jobs[$id]|(.status=="observing" or .status=="blocked") and (.queueIntentAt // 0)==0 and .disposalPlan==null)' "$PACK_STATE_FILE" >/dev/null || return 1
    fi
    IDENTITY_REPAIR_REASON='Native grab/import evidence disagrees about the series or episode identity; verify the Sonarr series match. All target evidence retained; no forced import is authorized'
    if jq -e '.originalWarning // ""|test("Episode .*was not found in the grabbed release|series.*matched.*by ID";"i")' "$record" >/dev/null;then return 1;fi
    IDENTITY_REPAIR_REASON='Native exact download history could not be obtained; identity assessment will retry'
    IDENTITY_REPAIR_STATUS=waiting
    fetch_arr_history_by_download_id "$app" "$id" "$history" || return 1
    IDENTITY_REPAIR_REASON='Native grab history is incomplete, mixed, terminal or ambiguous; no target can be discarded safely'
    IDENTITY_REPAIR_STATUS=review
    jq -e --arg app "$app" --arg id "$id" '
      def pos:type=="number" and .>0 and floor==.;
      (.records|type)=="array" and .totalRecords==(.records|length) and (.records|length)>0 and (.records|length)<=100 and
      all(.records[];(.downloadId // ""|ascii_downcase)==$id and .eventType=="grabbed" and (.sourceTitle|type)=="string" and
        (.sourceTitle|length)>0 and (.quality.quality.id|pos) and
        (if $app=="Sonarr" then (.seriesId|pos) and (.episodeId|pos) else (.movieId|pos) end)) and
      ([.records[]|{sourceTitle,quality}]|unique|length)==1 and
      (if $app=="Sonarr" then ([.records[].seriesId]|unique|length)==1 and ([.records[].episodeId]|unique|length)<=40
       else ([.records[].movieId]|unique|length)==1 end)' "$history" >/dev/null || return 1
    IFS=$'\t' read -r root key < <(arr_reconciliation_connection "$app")
    if [[ "$app" == Sonarr ]];then kind=episode;owner_kind=series;else kind=movie;owner_kind=movie;fi
    parent=$(jq -r --arg app "$app" '.records[0]|if $app=="Sonarr" then .seriesId else .movieId end' "$history")
    api_get "$root/$owner_kind/$parent" "$key" "$owner" || { IDENTITY_REPAIR_STATUS=waiting;return 1; }
    jq -e --arg app "$app" --argjson parent "$parent" --slurpfile history "$history" '
      def pos:type=="number" and .>0 and floor==.;
      . as $owner|.id==$parent and (if $app=="Sonarr" then (.tvdbId|pos) else (.tmdbId|pos) end) and
      all($history[0].records[];if $app=="Sonarr" then (.series.tvdbId==null or .series.tvdbId==$owner.tvdbId)
        else (.movie.tmdbId==null or .movie.tmdbId==$owner.tmdbId) end)' "$owner" >/dev/null || return 1
    local external;external=$(jq -r --arg app "$app" 'if $app=="Sonarr" then .tvdbId else .tmdbId end' "$owner")
    IDENTITY_REPAIR_REASON='Previously verified provider identity differs; numeric IDs cannot be silently reused'
    jq -e --arg id "$id" --argjson external "$external" '.monitor.identityCorrections[$id].latest as $old|
      $old==null or $old.parentExternalId==$external' "$STATE_FILE" >/dev/null || return 1
    : >"$targets"
    while read -r target;do
      runtime_budget_allows_optional_phase exact-identity-repair || { IDENTITY_REPAIR_STATUS=waiting;return 1; }
      if [[ -n "${IDENTITY_REPAIR_DEADLINE:-}" ]] && (( $(date +%s)>=IDENTITY_REPAIR_DEADLINE ));then
        IDENTITY_REPAIR_REASON='Bounded identity-proof time ended; existing targets preserved until a later scan'
        IDENTITY_REPAIR_STATUS=waiting;return 1
      fi
      IDENTITY_REPAIR_REASON='Exact native target, parent, season or episode numbering did not validate'
      api_get "$root/$kind/$target" "$key" "$object" || { IDENTITY_REPAIR_STATUS=waiting;return 1; }
      jq -e --arg app "$app" --argjson id "$target" --argjson parent "$parent" --slurpfile history "$history" '
        . as $target|.id==$id and (if $app=="Sonarr" then .seriesId==$parent and
          (.seasonNumber|type)=="number" and .seasonNumber>=0 and (.seasonNumber|floor)==.seasonNumber and
          (.episodeNumber|type)=="number" and .episodeNumber>0 and (.episodeNumber|floor)==.episodeNumber and
          all($history[0].records[]|select(.episodeId==$id);(.episode.seasonNumber==null or .episode.seasonNumber==$target.seasonNumber) and
             (.episode.episodeNumber==null or .episode.episodeNumber==$target.episodeNumber)) else .id==$parent end)' "$object" >/dev/null || return 1
      jq -c --arg app "$app" --argjson parent "$parent" --slurpfile old "$record" '
        ((if $app=="Sonarr" then "episode:" else "movie:" end)+(.id|tostring)) as $key |
        ($old[0].targets[$key] // {}) as $prior |
        {key:$key,value:{type:(if $app=="Sonarr" then "episode" else "movie" end),key:$key,
         seriesId:(if $app=="Sonarr" then $parent else null end),episodeId:(if $app=="Sonarr" then .id else null end),
         movieId:(if $app=="Radarr" then .id else null end),seasonNumber:.seasonNumber,episodeNumber:.episodeNumber,
         preFileKnown:($prior.preFileKnown // false),preFileId:($prior.preFileId // 0)}}' "$object" >>"$targets" || return 1
    done < <(jq -r --arg app "$app" '[.records[]|if $app=="Sonarr" then .episodeId else .movieId end]|unique[]' "$history")
    IDENTITY_REPAIR_REASON='A live exact-download queue row conflicts with authoritative grab history'
    local queue="$SONARR_QUEUE";[[ "$app" != Radarr ]] || queue="$RADARR_QUEUE"
    jq -e --arg id "$id" --arg app "$app" --argjson parent "$parent" --slurpfile targets "$targets" '
      all(.records[]|select((.downloadId // ""|ascii_downcase)==$id);. as $q|
        if $app=="Sonarr" then .seriesId==$parent and
          ((.episodeId // 0)>0 or (.episodeIds // []|length)>0) and
          all(([.episodeId // empty]+[.episodeIds[]?]|map(select(.>0))|unique)[];. as $e|any($targets[];.value.episodeId==$e))
        else .movieId==$parent end)' "$queue" >/dev/null || return 1
    jq -n --arg app "$app" --arg id "$id" --argjson parent "$parent" --argjson external "$external" \
      --slurpfile owner "$owner" --slurpfile history "$history" --slurpfile targets "$targets" '
      {app:$app,id:$id,parentId:$parent,parentExternalId:$external,title:$owner[0].title,
       grabEvidence:([$history[0].records[]|{sourceTitle,quality}]|unique),targets:($targets|from_entries)}' >"$output"
}

process_download_identity_repairs() {
    automation_api_ready || return 0
    local rows="$TMP_DIR/identity-review-candidates.jsonl" id app plan="$TMP_DIR/identity-proof.json" fp count=0 tmp="$TMP_DIR/identity-progress.json"
    local IDENTITY_REPAIR_DEADLINE=$(( $(date +%s)+15 ))
    jq -c --argjson now "$START_TIME" '. as $s|[.downloadLedger[]?|select(.flowEnrolled==true and
      ([.arrImportedAt,.arrFailedAt,.arrIgnoredAt,.arrReconciledAt,.manuallyDismissedAt,.historicalArchivedAt]|map(. // 0)|max)==0)|
      select((.app=="Sonarr" and ([.targets[]?|.seriesId]|unique|length)>1) or
        (.app=="Radarr" and (.targets|length)>1) or $s.monitor.identityReview[.id].status=="conflict")|
      {id,app,checked:($s.monitor.identityReview[.id].checkedAt // 0),
       priority:(if $s.monitor.identityReview[.id].status=="observing" and $now-($s.monitor.identityReview[.id].checkedAt // 0)<1800 then 0 else 1 end)}]|
      sort_by(.priority,.checked,.id)|.[:2][]' "$STATE_FILE" >"$rows" || return 1
    while IFS=$'\t' read -r id app;do
      [[ -n "$id" ]] || continue
      automation_api_ready "$app" read || continue
      runtime_budget_allows_optional_phase exact-identity-review || break
      (( $(date +%s)<IDENTITY_REPAIR_DEADLINE )) || break
      count=$((count+1))
      if ! identity_repair_snapshot "$app" "$id" "$plan";then
        identity_review_note "$id" "$IDENTITY_REPAIR_STATUS" "$IDENTITY_REPAIR_REASON" || return 1
        continue
      fi
      fp=$(jq -Sc . "$plan"|sha256sum|cut -d ' ' -f1)
      jq --arg id "$id" --arg fp "$fp" --argjson now "$START_TIME" '
        .monitor.identityReview[$id] as $old |
        .monitor.identityReview[$id]={status:"observing",fingerprint:$fp,reason:"Unambiguous native grab/target/provider identity verified; second independent scan required",checkedAt:$now,
          firstAt:(if $old.fingerprint==$fp and $now-($old.checkedAt // 0)<=1800 then $old.firstAt else $now end),
          runs:(if $old.fingerprint==$fp and $now-($old.checkedAt // 0)<=1800 then ($old.runs // 0)+(if $now>$old.checkedAt then 1 else 0 end) else 1 end)}' "$STATE_FILE" >"$tmp" && save_state "$tmp" || return 1
      jq -e --arg id "$id" --argjson now "$START_TIME" '.monitor.identityReview[$id]|.runs>=2 and $now-.firstAt>=240' "$STATE_FILE" >/dev/null || continue
      jq --arg id "$id" --argjson now "$START_TIME" --slurpfile p "$plan" '
        .downloadLedger[$id].targets as $before |
        (.monitor.identityCorrections[$id].history // []) as $history |
        .monitor.identityCorrections[$id]={latest:($p[0]+{appliedAt:$now}),history:($history+[{at:$now,beforeTargets:$before,targets:$p[0].targets,fingerprint:.monitor.identityReview[$id].fingerprint}]|.[-4:])} |
        .downloadLedger[$id].targets=$p[0].targets |
        .downloadLedger[$id].reconciliationCandidateRuns=0 | .downloadLedger[$id].reconciliationCandidateFingerprint="" |
        .downloadLedger[$id].reconciliationLastCheckedAt=0 | .downloadLedger[$id].reconciliationLastAttemptAt=0 |
        .monitor.identityReview[$id].status="corrected" | .monitor.identityReview[$id].reason="Monitoring target mapping repaired from two exact native-history/provider proofs; previous targets retained in audit"' \
        "$STATE_FILE" >"$tmp" && save_state "$tmp" || return 1
      local title;title=$(jq -r .title "$plan")
      automation_event "identity:$app:$id:$fp" "$app" "$title" \
        "Download ID: $id. Action: corrected the monitor's exact target mapping from complete native grab history and current provider/episode IDs on two scans. Previous targets retained in identityCorrections audit; no application, tag, monitoring or media changes. Import/reconciliation still requires its own fresh safeguards." || return 1
    done < <(jq -r '[.id,.app]|@tsv' "$rows")
    jq --argjson now "$START_TIME" --argjson count "$count" '. as $s|
      .monitor.identityReview|=(. // {}|with_entries(select(.key as $id|$s.downloadLedger[$id]!=null)))|
      .monitor.identityCorrections|=(. // {}|with_entries(select(.key as $id|$s.downloadLedger[$id]!=null)))|
      .monitor.workProgress.identityReview={observedAt:$now,checked:$count}' "$STATE_FILE" >"$tmp" && save_state "$tmp"
}

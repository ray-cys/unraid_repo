# Receipt-backed housekeeping only; never remove payload or category roots.
sab_empty_folder_record() {
    is_true "$DRY_RUN" && return 0
    local source="$1" folder="$2" status="$3" detail="$4" file="$MC_ROOT/receipts/sab/source-removals.json" temp
    if [[ "${SAB_EMPTY_PROOF_KIND:-}" == native-completed-job ]];then
        file="$MC_ROOT/receipts/sab/empty-release-folders.json"
        [[ ! -L "$file" ]] || return 1
        [[ -e "$file" ]] || printf '{"schema":1,"records":{}}' >"$file"
        temp=$(mktemp "$TMP_DIR/.empty-native.XXXXXX") || return 1
        jq --arg folder "$folder" --arg status "$status" --arg detail "$detail" --argjson row "$SAB_EMPTY_ROW" --argjson now "$(date +%s)" '
          if .schema!=1 or (.records|type)!="object" then error("Invalid empty-folder receipt") else
          .records[$folder]={path:$folder,status:$status,detail:$detail,downloadId:$row.downloadId,
            proofKind:"native-completed-job",sab:$row.sab,observedAt:$now} |
          .records|=with_entries(select(.value.observedAt>=$now-90*86400)) |
          .records|=(to_entries|sort_by(.value.observedAt)|.[-2000:]|from_entries) end' "$file" >"$temp" && ops_publish_checkpoint "$temp" "$file"
        return $?
    fi
    temp=$(mktemp "$TMP_DIR/.empty-folder.XXXXXX") || return 1
    jq --arg source "$source" --arg folder "$folder" --arg status "$status" --arg detail "$detail" --argjson now "$(date +%s)" '
      if .records[$source].action!="quarantined" then error("Source receipt changed") else
      .records[$source].emptyFolder={path:$folder,status:$status,detail:$detail,observedAt:$now} end' "$file" >"$temp" && ops_publish_checkpoint "$temp" "$file"
}

sab_empty_folder_referenced() {
    local folder="$1" native="$2" id="$3" rc=0
    jq -en --arg folder "$folder" --arg native "$native" --arg base "${folder##*/}" --arg id "${id,,}" \
      --slurpfile sab "$SAB_QUEUE_FILE" --slurpfile history "$SAB_HISTORY_FILE" \
      --slurpfile sonarr "$SONARR_QUEUE_FILE" --slurpfile radarr "$RADARR_QUEUE_FILE" '
      def ref: . as $v | type=="string" and (.==$base or .==$folder or startswith($folder+"/") or
        .==$native or startswith($native+"/") or
        (startswith("/") and .!="/" and (($folder|startswith($v+"/")) or ($native|startswith($v+"/")))));
      [ $sab[0].queue.slots[], ($history[0][]|select((.status//""|ascii_downcase)!="completed")),
        $sonarr[0].records[], $radarr[0].records[] ] |
      any(.[]; ((.nzo_id//.downloadId//""|ascii_downcase)==$id) or
        any([.filename,.name,.title,.storage,.path,.outputPath][]?; ref))' >/dev/null 2>&1 || rc=$?
    # Invalid/unavailable evidence protects the folder too.
    ((rc!=1))
}

sab_empty_references_valid() {
    jq -e '(.queue.slots|type)=="array"' "$SAB_QUEUE_FILE" >/dev/null &&
    jq -e 'type=="array"' "$SAB_HISTORY_FILE" >/dev/null &&
    jq -e '(.records|type)=="array" and (.totalRecords|type)=="number" and (.records|length)==.totalRecords' "$SONARR_QUEUE_FILE" >/dev/null &&
    jq -e '(.records|type)=="array" and (.totalRecords|type)=="number" and (.records|length)==.totalRecords' "$RADARR_QUEUE_FILE" >/dev/null
}

sab_reconcile_quarantined_source() {
    # A missing source alone is never success. Require this exact policy/job's
    # durable move receipt, the same native job tuple, and a still-absent source.
    [[ "${POLICY_CLEANUP_MATCHED:-false}" == true ]] || return 1
    local owner="$1" id="$2" item="$3" file="$MC_ROOT/receipts/sab/source-removals.json" row source root dest
    [[ -f "$file" && ! -L "$file" ]] || return 1
    row=$(jq -ec --arg app "$owner" --arg id "${id,,}" --argjson item "$item" --slurpfile p "$TMP_DIR/policy-cleanup-match.json" '
      [.records[]|select(.action=="quarantined" and .sourceAbsent==true and .app==$app and .downloadId==$id and
       .policyStartedAt==$p[0].startedAt and .targetId==$p[0].targetId and
       .sab==($item|{nzo_id,name,storage,completed,category}))]|if length==1 then .[0] else empty end' "$file") || return 1
    source=$(jq -r .originalPath <<<"$row");dest=$(jq -r .destination <<<"$row");root=$(root_for_owner "$owner")
    [[ "$source" == "$root/"* && ! -e "$source" && ! -L "$source" && $(realpath -m -- "$source") == "$source" ]] || return 1
    policy_cleanup_record quarantined 'Earlier downloaded-copy quarantine verified from exact move receipt; no repeat payload action' "$source" "$dest" || return 2
    sab_cleanup_blocker "$id" "$owner" 'Earlier downloaded copy already quarantined; exact receipt verified; library files unchanged' resolved || return 2
}

process_empty_release_folders() {
    local file="$MC_ROOT/receipts/sab/source-removals.json" list="$TMP_DIR/empty-release-candidates.jsonl"
    local row source owner id root rel folder native identity stamp entries refreshed=0 now
    if [[ -e "$file" || -L "$file" ]];then
      [[ -f "$file" && ! -L "$file" ]] || return 1
      jq -e '.schema==1 and (.records|type)=="object"' "$file" >/dev/null || return 1
    jq -c '.records|to_entries[]|select(.key==.value.originalPath and .value.action=="quarantined" and .value.sourceAbsent==true and
      (.value.app=="Sonarr" or .value.app=="Radarr") and (.value.at|type)=="number" and .value.at>0 and .value.at==(.value.at|floor) and
      (.value.downloadId|type)=="string" and ((.value.emptyFolder.status//"")|IN("removed","absent")|not))|.value' "$file" >"$list" || return 1
    else : >"$list";fi
    # Index only empty immediate children of completed categories; never walk a
    # library or compare every historical job through separate shell processes.
    local empty="$TMP_DIR/empty-release-paths" catroot
    : >"$empty"
    for owner in Sonarr Radarr;do
        catroot=$(root_for_owner "$owner")
        [[ -n "$catroot" && -d "$catroot" && ! -L "$catroot" && $(realpath -e -- "$catroot") == "$catroot" ]] || return 1
        find "$catroot" -mindepth 1 -maxdepth 1 -type d -empty -print0 >>"$empty" || return 1
    done
    jq -Rs 'split("\u0000")|map(select(length>0))' "$empty" >"$empty.json" || return 1
    # Completed native jobs also prove an idle release boundary; no import or
    # payload-disposal authority is inferred. They keep the ordinary age guard.
    jq -c --arg native "${SAB_CONTAINER_COMPLETE_ROOT:-}" --arg host "$SAB_COMPLETE_ROOT" \
      --arg tv "${SAB_TV_CATEGORY:-tv}" --arg movie "${SAB_MOVIE_CATEGORY:-movie}" \
      --arg tvRoot "$(root_for_owner Sonarr)" --arg movieRoot "$(root_for_owner Radarr)" --slurpfile folders "$empty.json" '
      .[]|select((.status//""|ascii_downcase)=="completed" and (.storage|type)=="string" and (.nzo_id|type)=="string")|
      . as $job|(.category//""|ascii_downcase) as $cat|
      (if $cat==($tv|ascii_downcase) then "Sonarr" elif $cat==($movie|ascii_downcase) then "Radarr" else "" end) as $app|
      select($app!="")|
      (if (.storage|startswith($host+"/")) then .storage
       elif $native!="" and (.storage|startswith($native+"/")) then $host+(.storage|ltrimstr($native)) else "" end) as $source|
      (if $app=="Sonarr" then $tvRoot else $movieRoot end) as $root|
      select($source|startswith($root+"/"))|
      ($root+"/"+($source|ltrimstr($root+"/")|split("/")[0])) as $folder|
      select($folders[0]|index($folder)!=null)|
      (.completed|tonumber?) as $at|select($source!="" and $at>0 and $at==($at|floor))|
      {originalPath:$source,app:$app,downloadId:(.nzo_id|ascii_downcase),at:$at,proofKind:"native-completed-job",
       sab:($job|{nzo_id,name,storage,completed,category})}' "$SAB_HISTORY_FILE" >>"$list" || return 1
    while IFS= read -r row;do
        mc_work_allowed sab || return 21
        SAB_EMPTY_ROW="$row";SAB_EMPTY_PROOF_KIND=$(jq -r '.proofKind//"quarantine-receipt"' <<<"$row")
        source=$(jq -r .originalPath <<<"$row");owner=$(jq -r .app <<<"$row");id=$(jq -r .downloadId <<<"$row")
        [[ "$id" =~ ^[A-Za-z0-9-]+$ ]] || continue
        root=$(root_for_owner "$owner")
        [[ -n "$root" && -d "$root" && ! -L "$root" && $(realpath -e -- "$root") == "$root" && "$source" == "$root/"* ]] || continue
        [[ $(realpath -m -- "$source") == "$source" ]] || continue
        rel=${source#"$root/"};rel=${rel%%/*}
        [[ -n "$rel" && "$rel" != . && "$rel" != .. && "$rel" != __ADMIN__ && "$rel" != _ADMIN_ ]] || continue
        folder="$root/$rel"
        if [[ ! -e "$folder" && ! -L "$folder" ]] && [[ $(jq -r '.emptyFolder.status//""' <<<"$row") == intent ]];then
            sab_empty_folder_record "$source" "$folder" absent 'Earlier folder-removal intent reconciled by current absence; no new deletion' || return 1
            continue
        fi
        [[ -n "${SAB_CONTAINER_COMPLETE_ROOT:-}" && "$folder" == "${SAB_COMPLETE_ROOT%/}/"* ]] || continue
        [[ -d "$folder" && ! -L "$folder" && $(realpath -e -- "$folder") == "$folder" ]] || continue
        # No directory walk: rmdir is allowed only for an empty release boundary.
        entries=$(find "$folder" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null) || continue
        [[ -z "$entries" ]] || continue
        stamp=$(stat -c %Y -- "$folder") || return 1
        if [[ "$SAB_EMPTY_PROOF_KIND" == native-completed-job ]];then
            now=$(date +%s)
            ((now-stamp>=${MIN_PATH_STABLE_HOURS:-24}*3600 && now-$(jq -r .at <<<"$row")>=${MIN_COMPLETED_AGE_HOURS:-24}*3600)) || continue
        else ((stamp<=$(jq -r .at <<<"$row")+60)) || continue;fi
        # A manual restore/request always vetoes automatic housekeeping.
        if [[ -f "$file" ]] && jq -e --arg folder "$folder" 'any(.records[];
          (.action=="restored" or .action=="restore_requested") and
          (.originalPath==$folder or (.originalPath|startswith($folder+"/"))))' "$file" >/dev/null;then continue;fi
        identity=$(stat -c '%d:%i:%f:%y:%z' -- "$folder") || return 1
        now=$(date +%s)
        if ((now-refreshed>=30));then
            fetch_sab_history && refresh_active_state && sab_empty_references_valid || { log WARNING 'Empty release folders preserved: fresh complete SAB/Arr references unavailable';return 1; }
            refreshed=$now
        fi
        native="${SAB_CONTAINER_COMPLETE_ROOT%/}${folder#"${SAB_COMPLETE_ROOT%/}"}"
        if sab_empty_folder_referenced "$folder" "$native" "$id";then
            log DEBUG "Empty release folder preserved: current SAB/Arr reference: $folder";continue
        fi
        check_mover_guard 'before empty release folder removal' || return $?
        if is_true "$DRY_RUN";then log INFO "DRY RUN: would remove empty download folder: $folder; no payload files deleted";continue;fi
        sab_empty_folder_record "$source" "$folder" intent 'Fresh references checked; rmdir only; no payload deletion authorized' || return 1
        # Anchor the category directory and recheck the exact candidate inode.
        if (cd -P -- "$root" && [[ ! -L "./$rel" && $(stat -c '%d:%i:%f:%y:%z' -- "./$rel") == "$identity" ]] && rmdir -- "./$rel");then
            sab_empty_folder_record "$source" "$folder" removed 'Empty download folder removed; no payload files deleted' || return 1
            SAB_EMPTY_FOLDERS_REMOVED=$((${SAB_EMPTY_FOLDERS_REMOVED:-0}+1))
            RECOVERY_DETAILS+=("Empty download folder removed: $folder; no payload files deleted; category root retained.")
            log INFO "Empty download folder removed: $folder; no payload files deleted; category root retained."
            if jq -e '(.sab|type)=="object" and (.policyStartedAt|type)=="number"' <<<"$row" >/dev/null;then
                local reconcile_rc=0 item
                item=$(jq -c .sab <<<"$row")
                POLICY_CLEANUP_MATCHED=false
                policy_cleanup_match "$owner" "$id" "$item" || true
                sab_reconcile_quarantined_source "$owner" "$id" "$item" || reconcile_rc=$?
                ((reconcile_rc!=2)) || return 1
            fi
        else
            sab_empty_folder_record "$source" "$folder" preserved 'Folder changed, became nonempty or could not be removed; retained for recheck' || return 1
            log INFO "Empty release folder changed or could not be removed; preserved: $folder"
        fi
    done <"$list"
}

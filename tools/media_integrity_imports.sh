# Import receipts enqueue read-only sampling, never Arr mutation authority.
# Native file/parent/target IDs and path are re-read before dispatch admission.
integrity_import_refresh() {
    local receipts="${INTEGRITY_IMPORT_RECEIPTS:-/mnt/vault/cloud/logs/script/media_health_monitor/receipts/import-receipts.json}"
    local queue="$STATE_DIR/state/import-priority.json" rows="$TMP_DIR/import-candidates.json" prior="$TMP_DIR/import-prior.json"
    local now deadline saved_deadline="$RECOVERY_DEADLINE" row app parent target file imported key relative native kind checked=0 fd
    [[ -f "$receipts" && ! -L "$receipts" && $(stat -c %s "$receipts") -le 8388608 && ! -L "$queue" ]] || return 0
    now=$(date +%s);deadline=$((now+8));RECOVERY_DEADLINE=$deadline
    if [[ -e "$queue" ]];then
      (( $(stat -c %s "$queue")<=8388608 )) || { RECOVERY_DEADLINE=$saved_deadline;return 1; }
      jq -e '.schema==1 and (.requests|type)=="object"' "$queue" >/dev/null || { RECOVERY_DEADLINE=$saved_deadline;return 1; }
      cp "$queue" "$prior" || return 1
    else printf '{"schema":1,"requests":{}}\n' >"$prior";fi
    jq '[.files[]|select((.sample.verifiedAt // 0)>0 and (.importSource.fileId // 0)>0 and (.importSampleVerifiedAt // 0)>=(.importSource.importedAt // 1))|{key:(.importSource.app+":"+(.importSource.fileId|tostring)),value:true}]|from_entries' "$TMP_DIR/state.json" >"$TMP_DIR/import-completed.json" || return 1
    jq -n --argjson owners "$INTEGRITY_LIBRARY_OWNERS" --slurpfile done "$TMP_DIR/import-completed.json" --slurpfile receipts "$receipts" --slurpfile state "$TMP_DIR/state.json" --slurpfile prior "$prior" --argjson now "$now" '
      def pos:type=="number" and .>0 and floor==.;
      select($receipts[0].version==1 and ($receipts[0].receipts|type)=="object")|
      [$receipts[0].receipts[]|select(.conflict==false and (.app=="Sonarr" or .app=="Radarr"))|.app as $app|.downloadId as $download|
       .targets[]|select((.fileId|pos) and (.parentId|pos) and (.targetId|pos) and (.importedAt|pos) and .importedAt<=$now and .importedAt>=$now-14*86400 and (.pathAtImport|type)=="string")|
       .+{app:$app,downloadId:$download,key:($app+":"+(.fileId|tostring))}]|
      unique_by(.key)|map(select($done[0][.key]!=true and $prior[0].requests[.key].status!="superseded")|. as $r|select(any($owners[];.source==($r.app|ascii_downcase) and (.native as $n|$r.pathAtImport|startswith($n+"/")))))|map(.+{lastCheckedAt:($prior[0].requests[.key].lastCheckedAt // 0)})|sort_by(.lastCheckedAt,(-.importedAt))|{candidateCount:length,oldestAt:(map(.importedAt)|min // 0),rows:.[0:64]}' >"$rows" || { RECOVERY_DEADLINE=$saved_deadline;return 1; }
    # Retained queue entries expire into normal-library coverage, never recovery.
    jq --slurpfile done "$TMP_DIR/import-completed.json" --slurpfile rows "$rows" --argjson now "$now" '.observedAt=$now|.candidateCount=$rows[0].candidateCount|.oldestAt=$rows[0].oldestAt|.requests|=with_entries(select(.value.importedAt>=$now-14*86400 and $done[0][.key]!=true))' "$prior" >"$prior.next" && mv "$prior.next" "$prior" || return 1
    while IFS= read -r row;do
      ((checked<8 && $(date +%s)<deadline)) || break
      app=$(jq -r .app <<<"$row");key=$(jq -r .key <<<"$row");native=$(jq -r .pathAtImport <<<"$row")
      relative=$(integrity_native_relative "$app" "$native") || continue
      integrity_scope_allows "$relative" || continue
      # Successful current-source samples are already durable; receipt polling
      # must not re-open media or repeatedly call APIs for completed imports.
      if jq -e --arg path "$relative" --argjson row "$row" '.files[$path] as $f|$f.importSource.fileId==$row.fileId and ($f.importSampleVerifiedAt // 0)>=$row.importedAt and ($f.sample.verifiedAt // 0)>0' "$TMP_DIR/state.json" >/dev/null;then
        jq --arg key "$key" 'del(.requests[$key])' "$prior" >"$prior.next" && mv "$prior.next" "$prior";continue
      fi
      if jq -e --arg key "$key" --argjson now "$now" '(.requests[$key].lastCheckedAt // 0)>$now-300' "$prior" >/dev/null;then continue;fi
      checked=$((checked+1));parent=$(jq -r .parentId <<<"$row");target=$(jq -r .targetId <<<"$row");file=$(jq -r .fileId <<<"$row");imported=$(jq -r .importedAt <<<"$row")
      local state=pending reason='Native import check pending' response="$TMP_DIR/import-native.json" object="$TMP_DIR/import-target.json"
      if recovery_connection "$app";then
        if [[ "$app" == Sonarr ]];then kind=episode;else kind=movie;fi
        if recovery_api GET "/$kind/$target" "$object" && [[ "$RECOVERY_HTTP" == 200 ]] &&
           jq -e --argjson target "$target" --argjson file "$file" --argjson parent "$parent" --arg app "$app" '.id==$target and (if $app=="Sonarr" then .seriesId==$parent and .episodeFileId==$file else .id==$parent and .movieFileId==$file end)' "$object" >/dev/null &&
           recovery_api GET "/${kind}file/$file" "$response" && [[ "$RECOVERY_HTTP" == 200 ]] &&
           jq -e --argjson file "$file" --argjson parent "$parent" --arg app "$app" '.id==$file and (.path|type)=="string" and (if $app=="Sonarr" then .seriesId==$parent else .movieId==$parent end)' "$response" >/dev/null;then
          native=$(jq -r .path "$response")
          relative=$(integrity_native_relative "$app" "$native") || continue
          integrity_scope_allows "$relative" || continue
          state=ready;reason='Exact current native target/file/path verified; sampling only'
        else
          reason='Native identity unavailable; import retained without decoding or replacement'
          if [[ "$RECOVERY_HTTP" == 404 ]] || { [[ -f "$object" ]] && jq -e --argjson target "$target" --argjson file "$file" --arg app "$app" '.id==$target and (if $app=="Sonarr" then (.episodeFileId|type)=="number" and .episodeFileId!=$file else (.movieFileId|type)=="number" and .movieFileId!=$file end)' "$object" >/dev/null; };then
            state=superseded;reason='Exact native target/file no longer current; no sampling or recovery inferred'
          fi
        fi
      fi
      jq --arg key "$key" --arg path "$relative" --arg status "$state" --arg reason "$reason" --argjson row "$row" --argjson now "$now" '.requests[$key]=$row+{path:$path,status:$status,reason:$reason,lastCheckedAt:$now}' "$prior" >"$prior.next" && mv "$prior.next" "$prior" || return 1
    done < <(jq -c '.rows[]' "$rows")
    RECOVERY_DEADLINE=$saved_deadline
    exec {fd}>"$STATE_EXPORT_LOCK" || return 1
    flock -s -w 2 "$fd" || { exec {fd}>&-;return 0; }
    jq '.requests|= (to_entries|sort_by((if .value.status=="ready" then 0 elif .value.status=="pending" then 1 else 2 end),(-.value.importedAt))|.[0:2000]|from_entries)' "$prior" >"$prior.next" && mv "$prior.next" "$prior" || { exec {fd}>&-;return 1; }
    chmod 600 "$prior";mv "$prior" "$queue";local rc=$?;exec {fd}>&-;return "$rc"
}

integrity_import_plan() {
    local queue="$STATE_DIR/state/import-priority.json" now;now=$(date +%s)
    printf '{}\n' >"$TMP_DIR/new-imports.json"
    [[ -f "$queue" && ! -L "$queue" ]] || return 0
    jq -e '.schema==1 and (.requests|type)=="object"' "$queue" >/dev/null || return 1
    jq --argjson now "$now" '[.requests[]|select(.status=="ready" and .lastCheckedAt<=$now and .lastCheckedAt>=$now-900)]|sort_by(.importedAt)|.[0:8]|map({key:.path,value:{app,fileId,parentId,targetId,importedAt,downloadId}})|from_entries' "$queue" >"$TMP_DIR/new-imports.json" || return 1
    jq '{pending:(.candidateCount // 0),oldestAt:(.oldestAt // 0)}' "$queue" >"$TMP_DIR/import-queue-summary.json" || return 1
    jq --slurpfile summary "$TMP_DIR/import-queue-summary.json" --slurpfile imports "$TMP_DIR/new-imports.json" '.importQueueSummary=$summary[0]|.deepPriority=.paths|.newImports=$imports[0]|.paths=(.paths+($imports[0]|keys)|unique)' "$TMP_DIR/recovery-schedule.json" >"$TMP_DIR/recovery-schedule.next" && mv "$TMP_DIR/recovery-schedule.next" "$TMP_DIR/recovery-schedule.json"
}

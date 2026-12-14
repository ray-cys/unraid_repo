# Current destinations may replace imported files; durable exact IDs, native
# external identity, chronology and every source video must still agree.
cleanup_source_receipt_coverage() {
    local receipt="$1" source="$2" list="$TMP_DIR/reconcile-source-files" expected="$TMP_DIR/reconcile-source-paths" path dropped resolved base
    : >"$expected" || return 1
    [[ -d "$source" && ! -L "$source" ]] || return 1
    [[ -z $(find "$source" -xdev ! -type f ! -type d -print -quit) ]] || return 1
    [[ $(find "$source" -xdev -type d -printf '%D\n' | sort -u | wc -l) == 1 ]] || return 1
    find "$source" -xdev -type f -print0 >"$list" || return 1
    while IFS= read -r dropped;do
        [[ "$dropped" == /* && "$dropped" != *'/../'* && "$dropped" != *$'\n'* ]] || return 1
        if [[ "$dropped" == "$source/"* ]];then path="$dropped"
        elif [[ -n "${SAB_CONTAINER_COMPLETE_ROOT:-}" && "$dropped" == "$SAB_CONTAINER_COMPLETE_ROOT/"* ]];then path="${SAB_COMPLETE_ROOT%/}${dropped#"$SAB_CONTAINER_COMPLETE_ROOT"}"
        else return 1;fi
        resolved=$(realpath -e -- "$path" 2>/dev/null) || return 1
        [[ "$resolved" == "$source/"* && -f "$resolved" && ! -L "$path" ]] || return 1
        printf '%s\n' "$resolved" >>"$expected" || return 1
    done < <(jq -r '.targets[].droppedPath // empty' "$receipt")
    [[ -s "$expected" ]] || return 1
    while IFS= read -r -d '' path;do
        base="${path##*/}";base="${base,,}"
        case "$base" in *.mkv|*.mp4|*.m4v|*.avi|*.mov|*.ts|*.m2ts|*.wmv|*.webm)
            [[ "$path" != *$'\n'* ]] || return 1
            # Additional sample/trailer videos must be explicitly accounted for
            # as well; a filename alone never authorizes their disposal here.
            resolved=$(realpath -e -- "$path" 2>/dev/null) || return 1
            grep -Fxq -- "$resolved" "$expected" || return 1;;esac
    done <"$list"
}

# Collision-suffixed files are never accepted by filename/size alone. Native
# read-only preview must map EVERY source video to saved exact IDs and explicitly
# reject it as a custom-format non-upgrade for an existing verified target.
cleanup_native_preview_source_coverage() {
    local receipt="$1" source="$2" owner="$3" id="$4" native root key row path resolved size list="$TMP_DIR/preview-source-files" seen="$TMP_DIR/preview-source-seen" preview="$TMP_DIR/reconcile-native-preview.json"
    [[ -n "${SAB_CONTAINER_COMPLETE_ROOT:-}" && "$source" == "${SAB_COMPLETE_ROOT%/}/"* && -d "$source" && ! -L "$source" ]] || return 1
    native="${SAB_CONTAINER_COMPLETE_ROOT%/}${source#"${SAB_COMPLETE_ROOT%/}"}"
    jq -e --arg native "$native/" 'all(.targets[];(.droppedPath|type)=="string" and (.droppedPath|startswith($native)))' "$receipt" >/dev/null || return 1
    [[ -z $(find "$source" -xdev ! -type f ! -type d -print -quit) ]] || return 1
    [[ $(find "$source" -xdev -type d -printf '%D\n' | sort -u | wc -l) == 1 ]] || return 1
    # A different active job may share the folder. Preserve it even if this ID
    # is no longer queued; incomplete snapshots remain protected by this guard.
    if orphan_has_live_reference "$source" "$owner";then return 1;fi
    case "$owner" in Sonarr) root="${SONARR_URL%/}/api/v3";key=$SONARR_API_KEY;;Radarr) root="${RADARR_URL%/}/api/v3";key=$RADARR_API_KEY;;*) return 1;;esac
    arr_get "$root/manualimport" "$key" "$preview" "folder=$native" "downloadId=$id" 'filterExistingFiles=false' || return 1
    jq -e --slurpfile receipt "$receipt" --arg owner "$owner" --arg id "$id" --arg native "$native/" '
      ($receipt[0].targets|[.[]]) as $targets |
      type=="array" and length>0 and all(.[];
        (.path|type)=="string" and (.path|startswith($native)) and
        (.size|type)=="number" and .size>0 and (.downloadId==null or (.downloadId|ascii_downcase)==$id) and
        (.rejections|type)=="array" and (.rejections|length)>0 and all(.rejections[];.reason=="notCustomFormatUpgrade") and
        (if $owner=="Sonarr" then
          (.episodes|type)=="array" and (.episodes|length)>0 and
          (.series.id as $parent | .series.tvdbId as $external |
            all(.episodes[];.id as $episode | any($targets[];.kind=="episode" and .targetId==$episode and .parentId==$parent and .parentExternalId==$external and $external>0)))
         else .movie.id as $movie | .movie.tmdbId as $external |
           any($targets[];.kind=="movie" and .targetId==$movie and .parentId==$movie and .parentExternalId==$external and $external>0) end))' "$preview" >/dev/null || return 1
    : >"$seen" || return 1
    while IFS= read -r row;do
        path=$(jq -r .path <<<"$row");path="$source${path#"$native"}"
        resolved=$(realpath -e -- "$path" 2>/dev/null) || return 1
        [[ "$resolved" == "$source/"* && "$resolved" == "$path" && -f "$resolved" && -r "$resolved" && ! -L "$resolved" ]] || return 1
        size=$(stat_size "$resolved") || return 1
        jq -e --argjson size "$size" '.size==$size' <<<"$row" >/dev/null || return 1
        printf '%s\n' "$resolved" >>"$seen" || return 1
    done < <(jq -c '.[]' "$preview")
    find "$source" -xdev -type f -print0 >"$list" || return 1
    while IFS= read -r -d '' path;do
        case "${path,,}" in *.mkv|*.mp4|*.m4v|*.avi|*.mov|*.ts|*.m2ts|*.wmv|*.webm) grep -Fxq -- "$path" "$seen" || return 1;;esac
    done <"$list"
    jq '[.[]|{path,size,seriesId:.series.id,parentExternalId:(.series.tvdbId // .movie.tmdbId),episodeIds:[.episodes[]?.id],movieId:.movie.id,rejectionReasons:[.rejections[].reason]}]' "$preview" >"$TMP_DIR/reconciled-source-preview.json"
}

cleanup_current_targets_still_valid() {
    local proof="$1" row app kind root key object="$TMP_DIR/reconciled-target-now.json" media="$TMP_DIR/reconciled-media-now.json" parent="$TMP_DIR/reconciled-parent-now.json" parent_kind
    jq -e '.destinationReconciled==true and (.currentTargets|type)=="array" and (.currentTargets|length)>0' "$proof" >/dev/null || return 1
    while IFS= read -r row;do
        app=$(jq -r .owner <<<"$row");kind=$(jq -r .kind <<<"$row")
        case "$app:$kind" in Sonarr:episode) root="${SONARR_URL%/}/api/v3";key=$SONARR_API_KEY;parent_kind=series;;Radarr:movie) root="${RADARR_URL%/}/api/v3";key=$RADARR_API_KEY;parent_kind=movie;;*) return 1;;esac
        arr_get "$root/$kind/$(jq -r .targetId <<<"$row")" "$key" "$object" &&
        arr_get "$root/${kind}file/$(jq -r .fileId <<<"$row")" "$key" "$media" &&
        arr_get "$root/$parent_kind/$(jq -r .parentId <<<"$row")" "$key" "$parent" || return 1
        jq -e --argjson e "$row" '.id==$e.targetId and .hasFile==true and (if $e.kind=="episode" then .seriesId==$e.parentId and .episodeFileId==$e.fileId and .seasonNumber==$e.seasonNumber and .episodeNumber==$e.episodeNumber else .id==$e.parentId and .movieFileId==$e.fileId end)' "$object" >/dev/null || return 1
        jq -e --argjson e "$row" '.id==$e.fileId and .path==$e.nativePath and .size>0 and (if $e.kind=="episode" then .seriesId==$e.parentId else .movieId==$e.parentId end)' "$media" >/dev/null || return 1
        jq -e --argjson e "$row" '.id==$e.parentId and (if $e.kind=="episode" then .tvdbId else .tmdbId end)==$e.parentExternalId' "$parent" >/dev/null || return 1
    done < <(jq -c '.currentTargets[]' "$proof")
    if jq -e '(.sourcePreview|length)>0' "$proof" >/dev/null;then
        jq '.importReceipt' "$proof" >"$TMP_DIR/final-source-receipt.json" || return 1
        cleanup_native_preview_source_coverage "$TMP_DIR/final-source-receipt.json" "$(jq -r .sourcePath "$proof")" "$(jq -r .owner "$proof")" "$(jq -r .downloadId "$proof")" || return 1
    fi
}

# Advisory reports can explain a hold; they NEVER supply import/disposal proof.
cleanup_handoff_reason() {
    local owner="$1" id="${2,,}" item="$3" file="${CLEANUP_HANDOFF_FILE:-/mnt/vault/cloud/logs/script/media_health_monitor/receipts/cleanup-handoffs.json}"
    [[ -f "$file" && ! -L "$file" ]] || return 1
    local reason
    reason=$(jq -er --arg app "$owner" --arg id "$id" --argjson job "$item" --argjson now "$(date +%s)" '
      select(.schema==1 and .authority=="report-only")|.downloads[$id]|
      select(.schema==1 and .app==$app and .downloadId==$id and .authority=="report-only" and .checkedAt<=$now and $now-.checkedAt<=25200 and
        .sab==($job|{nzo_id,name,storage,completed,category}))|.reason|select(type=="string" and length>0)' "$file") || return 1
    POLICY_PROOF_REASON=$reason
}

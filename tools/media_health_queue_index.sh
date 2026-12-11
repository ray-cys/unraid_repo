# shellcheck shell=bash
# Read-only, per-invocation indexes. Never authorize mutations from these files;
# final command guards fetch fresh native queues independently.
prepare_media_queue_index() {
    local output="$1" sonarr="$2" radarr="$3" sab="$4" now="${5:-$START_TIME}"
    jq -n --argjson now "$now" --slurpfile s "$sonarr" --slurpfile r "$radarr" --slurpfile b "$sab" '
      def pos:type=="number" and .>0 and floor==.;
      def rows($app): .records[] | . as $q |
        {app:$app,queueId:.id,downloadId:(.downloadId // ""|ascii_downcase),status:(.status // "unknown"),
         trackedStatus:(.trackedDownloadStatus // "unknown"),state:(.trackedDownloadState // "unknown"),
         parentId:(if $app=="Sonarr" then .seriesId else .movieId end),
         ids:(if $app=="Sonarr" then
           if (.episodeIds // []|type)=="array" and all(.episodeIds[]?;pos) and
             ((.episodeId // 0)==0 or (.episodeId|pos)) and
             ((.episodeIds // []|length)==0 or (.episodeId // 0)==0 or (.episodeId as $e|.episodeIds|index($e))!=null)
           then ([.episodeIds[]?,(.episodeId // empty)]|map(select(pos))|unique) else [] end
           else [(.movieId // empty)]|map(select(pos)) end)};
      if ($s[0].records|type)!="array" or ($r[0].records|type)!="array" or ($b[0].queue.slots|type)!="array"
      then error("Incomplete native queue index inputs") else . end |
      ([$s[0]|rows("Sonarr")] + [$r[0]|rows("Radarr")]) as $rows |
      {schema:1,observedAt:$now,
       downloads:(reduce ($rows[]|select(.downloadId!="")) as $q ({};.[$q.downloadId]+=[ $q ])),
       targets:(reduce ($rows[]|select((.parentId|pos) and (.ids|length)>0)|. as $q|.ids[]|
         {key:($q.app+":"+($q.parentId|tostring)+":"+tostring),row:$q}) as $x ({};.[$x.key]+=[ $x.row ])),
       unknownParents:(reduce ($rows[]|select((.ids|length)==0 and (.parentId|pos))) as $q
         ({};.[($q.app+":"+($q.parentId|tostring))]+=[ $q ])),
       unknownApps:([$rows[]|select((.parentId|pos)|not)|.app]|unique),
       sab:(reduce $b[0].queue.slots[] as $q ({};.[($q.nzo_id // ""|ascii_downcase)]={
         downloadId:($q.nzo_id // ""|ascii_downcase),category:($q.cat // $q.category // ""|ascii_downcase),status:$q.status})),
       unmappedSAB:([$b[0].queue.slots[]|. as $q|(.nzo_id // ""|ascii_downcase) as $id|
         select(all($rows[];.downloadId!=$id))|{downloadId:$id,category:($q.cat // $q.category // ""|ascii_downcase),status:$q.status}])}
      ' >"$output"
}

media_ownership_jq() {
    cat <<'OWNERSHIP_JQ'
def media_ownership($app;$id;$d;$i;$cat):
      if $i.schema!=1 or ($i.targets|type)!="object" then error("Invalid ownership index") else . end |
      [($i.downloads[$id][]?),($d.targets[]?|. as $t|
        (if $app=="Sonarr" then ($t.seriesId // 0) else ($t.movieId // 0) end) as $parent |
        (if $app=="Sonarr" then ($t.episodeId // 0) else ($t.movieId // 0) end) as $target |
        $i.targets[$app+":"+($parent|tostring)+":"+($target|tostring)][]?)]|unique_by([.app,.queueId]) as $owners |
      [($d.targets[]?|(if $app=="Sonarr" then .seriesId else .movieId end)|tostring) as $parent|
        $i.unknownParents[$app+":"+$parent][]?] as $unknown |
      if any($owners[];.app!=$app) then {status:"review",reasonCode:"cross_app_identity",reason:"The exact download ID is tracked by a different Arr application; identity requires review",owners:$owners}
      elif ($owners|length)>0 or $i.sab[$id]!=null then
        {status:"waiting",reasonCode:"target_owned",reason:"Another current native queue entry owns this download or exact target; waiting for its import or disposition",owners:$owners,sabOwner:$i.sab[$id]}
      elif ($unknown|length)>0 or ($i.unknownApps|index($app))!=null then
        {status:"review",reasonCode:"unknown_queue_scope",reason:"A native queue row has incomplete target IDs in the affected application/series; overlap cannot be excluded",owners:$unknown}
      elif any($i.unmappedSAB[];.category==$cat) then
        {status:"review",reasonCode:"unknown_sab_owner",reason:"An untracked SAB job in the same category has no verified native target mapping; competing import cannot be excluded",owners:[$i.unmappedSAB[]|select(.category==$cat)]}
      else {status:"ready",reasonCode:"unowned",reason:"No current native job owns the exact targets",owners:[]} end;
OWNERSHIP_JQ
}

missed_import_ownership() {
    local app="$1" id="$2" record="$3" index="$4" output="$5" category="$SAB_TV_CATEGORY"
    [[ "$app" != Radarr ]] || category="$SAB_MOVIE_CATEGORY"
    jq -n --arg app "$app" --arg id "$id" --arg cat "${category,,}" --slurpfile d "$record" --slurpfile i "$index" \
      "$(media_ownership_jq)"' media_ownership($app;$id;$d[0];$i[0];$cat)' >"$output"
}

prepare_arr_queue_rows() {
    jq -c --arg app "$1" '
      def pad:tostring|if length<2 then "0"+. else . end;
      .records[]?|. as $q|. + {_monitorFields:[(.id // ""),(.downloadId // ""),
        (if $app=="Sonarr" and (.series.title // "")!="" then .series.title+
          (if .episode.seasonNumber!=null and .episode.episodeNumber!=null then " - S"+(.episode.seasonNumber|pad)+"E"+(.episode.episodeNumber|pad)+
             (if (.episode.title // "")!="" then " - "+.episode.title else "" end) else "" end)
         elif $app=="Radarr" and (.movie.title // "")!="" then .movie.title+(if (.movie.year // 0)>0 then " ("+(.movie.year|tostring)+")" else "" end)
         else (.title // "Unknown") end),(.title // "Unknown"),(.status // "unknown"),(.trackedDownloadStatus // "unknown"),(.trackedDownloadState // "unknown"),(.added // ""),
        ((.status // ""|ascii_downcase|IN("downloading","queued","paused")) and
         (.trackedDownloadStatus // ""|ascii_downcase)=="ok" and
         (.trackedDownloadState // ""|ascii_downcase|IN("downloading","queued","paused")) and
         (.errorMessage==null or .errorMessage=="") and (.statusMessages==null or (.statusMessages|type)=="array" and (.statusMessages|length)==0))]}' "$2" >"$3"
}

queue_cached_classification() {
    local fingerprint file value
    fingerprint=$(printf '%s\0' "$1" "$2" "$3" "$4" | sha256sum | cut -d ' ' -f1) || return 1
    file="$TMP_DIR/queue-classification-$fingerprint"
    if [[ -f "$file" ]];then cat "$file";return 0;fi
    value=$(classify_issue "$1" "$2" "$3" "$4") || return 1
    [[ ! "$value" =~ ^[A-Z0-9_]+$ ]] || printf '%s\n' "$value" >"$file"
    printf '%s\n' "$value"
}

queue_cached_normalization() {
    local fingerprint file value
    fingerprint=$(printf '%s\0' "$1" "$2" "$3" "$4" | sha256sum | cut -d ' ' -f1) || return 1
    file="$TMP_DIR/queue-normalization-$fingerprint"
    if [[ -f "$file" ]];then cat "$file";return 0;fi
    value=$(normalize_arr_message "$(arr_pattern_raw_message "$1" "$2" "$3" "$4")") || return 1
    printf '%s\n' "$value" >"$file" || return 1
    printf '%s\n' "$value"
}

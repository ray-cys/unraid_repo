# shellcheck shell=bash
# Recover dropped SAB imports through the existing Auto-command journal only.
# Library files are never scanned on the host, moved, deleted or force-imported.
missed_import_note() {
    local id="$1" pending="$2" reason="$3" status="${4:-}" code="${5:-assessment}" owners="${6:-}" tmp="$TMP_DIR/missed-note.json"
    [[ -n "$status" ]] || { status=review;[[ "$pending" != true ]] || status=waiting; }
    [[ -n "$owners" ]] || owners='[]'
    jq --arg id "$id" --argjson pending "$pending" --arg reason "$reason" --arg status "$status" --arg code "$code" \
      --argjson owners "$owners" --argjson now "$START_TIME" '
      .monitor.missedImports //= {} | .monitor.missedImports[$id]={pending:$pending,status:$status,reasonCode:$code,reason:$reason,owners:$owners,checkedAt:$now} |
      .monitor.missedImports|=with_entries(select(.value.checkedAt>=$now-30*86400))' "$STATE_FILE" >"$tmp" && save_state "$tmp"
}

missed_import_publish_progress() {
    local rows="$1" assessed="$2" open="$3" preparation="$4" progress="$TMP_DIR/missed-assessment-progress.json"
    jq --slurpfile rows "$rows" --argjson now "$START_TIME" --argjson assessed "$assessed" --argjson open "$open" --argjson prep "$preparation" '
      .monitor.workProgress.missedImportAssessment={observedAt:$now,assessed:$assessed,admissionOpen:$open,preparationOpen:$prep,
        ownedWaiting:([$rows[]|select(.status=="waiting")]|length),ownershipReview:([$rows[]|select(.status=="review")]|length),
        unowned:([$rows[]|select(.status=="ready")]|length)}' "$STATE_FILE" >"$progress" && save_state "$progress"
}

missed_import_preparation_open() {
    jq -e --argjson now "$START_TIME" --argjson lead "$((MONITOR_EXPECTED_INTERVAL_MINUTES*180))" '
      .monitor.sabSchedule | .valid==true and .observedAt<=$now and .observedAt>=$now-1200 and
      (.mode=="continuous" or (.nextResumeAt>$now and .nextResumeAt-$now<=$lead))' "$STATE_FILE" >/dev/null
}

missed_import_assessment_time() {
    [[ -z "${MISSED_IMPORT_ASSESS_DEADLINE:-}" ]] || (( $(date +%s)<MISSED_IMPORT_ASSESS_DEADLINE )) || {
        MISSED_IMPORT_NOTE_PENDING=true;MISSED_IMPORT_REASON_CODE=assessment_deferred
        MISSED_IMPORT_REASON='Bounded recovery-assessment time ended; partial checks authorize no import. A later scheduled assessment retries'
        return 1
    }
}

missed_import_preflight() {
    local index="$1" output="$2"
    jq -c --slurpfile i "$index" --slurpfile actions "$AUTOMATION_STATE_FILE" --argjson maxAttempts "$AUTOMATION_IMPORT_RETRY_MAX_ATTEMPTS" --argjson now "$START_TIME" --arg tv "${SAB_TV_CATEGORY,,}" --arg movie "${SAB_MOVIE_CATEGORY,,}" \
      "$(media_ownership_jq)"'
      . as $state | .downloadLedger[]?|. as $d|
      select(.app=="Sonarr" or .app=="Radarr")|
      select(.flowEnrolled==true and (.sabCompletedAt // 0)>0 and $now-.sabCompletedAt>=21600 and
        ([.arrImportedAt,.arrFailedAt,.arrIgnoredAt,.arrReconciledAt,.manuallyDismissedAt,.historicalArchivedAt]|map(. // 0)|max)==0)|
      select((.targets|type)=="object" and (.targets|length)>0 and (.targets|length)<=40 and
        all(.targets[];(.preFileKnown!=true or (.preFileId // 0)==0)) and
        (if .app=="Sonarr" then all(.targets[];.type=="episode") and ([.targets[].seriesId]|unique|length)==1
         else (.targets|length)==1 and all(.targets[];.type=="movie") end))|
      media_ownership(.app;.id;.;$i[0];(if .app=="Sonarr" then $tv else $movie end)) as $owner |
      [$actions[0].actions[]|select(.app==$d.app and .kind=="import-retry" and .downloadId==$d.id)] as $attempts |
      (if $owner.status!="ready" then $owner
       elif ($attempts|length)>=$maxAttempts then {status:"review",reasonCode:"retries_exhausted",owners:[],
         reason:"Native Auto import attempts exhausted; payload preserved. Review the import/source blocker; no further retry or replacement search authorized"}
       elif ($attempts|length)>0 and $now-([$attempts[].startedAt]|max)<14400 then {status:"waiting",reasonCode:"retry_spacing",owners:[],
         reason:"Native Auto import requested; exact file verification continues. Four-hour retry spacing remains in force"}
       else $owner end) + {id:$d.id,app:$d.app}' \
      "$STATE_FILE" >"$output"
}

missed_import_publish_owner_notes() {
    local rows="$1" tmp="$TMP_DIR/missed-owner-notes.json"
    jq --slurpfile rows "$rows" --argjson now "$START_TIME" '
      .monitor.missedImports //= {} |
      reduce ($rows[]|select(.status!="ready")) as $r (. ;
        .monitor.missedImports[$r.id] as $old |
        if $old.reasonCode==$r.reasonCode and $old.owners==$r.owners and $now-($old.checkedAt // 0)<900 then . else
          .monitor.missedImports[$r.id]={pending:($r.status=="waiting"),status:$r.status,reasonCode:$r.reasonCode,
            reason:$r.reason,owners:$r.owners,checkedAt:$now} end) |
      .monitor.missedImports|=with_entries(select(.value.checkedAt>=$now-30*86400))' "$STATE_FILE" >"$tmp" && save_state "$tmp"
}

missed_import_folder() {
    local storage="$1" root="$2" input="$TMP_DIR/missed-path.json"
    jq -nc --arg storage "$storage" --arg root "$root" '{storage:$storage,root:$root}' >"$input" || return 1
    # Only the configured SAB completed-download mount is touched, as nobody.
    timeout --kill-after=2 10 docker exec -i --user 99:100 "${SAB_CONTAINER:-sabnzbd}" python3 -I -c '
import json,os,stat,sys
v=json.load(sys.stdin);p=v["storage"];r=v["root"]
def safe(s):return isinstance(s,str) and s.startswith("/") and os.path.normpath(s)==s and not any(c in s for c in "\x00\r\n\t\\") and os.path.realpath(s)==s
if not safe(p) or not safe(r) or not p.startswith(r+"/"):raise ValueError("unsafe completed path")
s=os.lstat(p)
if stat.S_ISREG(s.st_mode):p=os.path.dirname(p)
elif not stat.S_ISDIR(s.st_mode):raise ValueError("nonregular completed source")
if p==r or not p.startswith(r+"/"):raise ValueError("shared completed root refused")
print(p)
' <"$input" 2>"$TMP_DIR/missed-path.err"
}
missed_import_snapshot() {
    local app="$1" id="$2" output="$3" root key base kind owner_kind parent target folder signature query pid
    local ledger="$TMP_DIR/missed-ledger.json" sab="$TMP_DIR/missed-sab.json" history="$TMP_DIR/missed-history.json"
    local owner="$TMP_DIR/missed-owner.json" object="$TMP_DIR/missed-object.json" prior="$TMP_DIR/missed-prior.json"
    local profiles="$TMP_DIR/missed-profiles.json" formats="$TMP_DIR/missed-formats.json" profile="$TMP_DIR/missed-profile.json"
    local source="$TMP_DIR/missed-source.json" preview="$TMP_DIR/missed-preview.json" targets="$TMP_DIR/missed-targets.jsonl" row
    MISSED_IMPORT_NOTE_PENDING=false;MISSED_IMPORT_REASON_CODE=eligibility;MISSED_IMPORT_OWNERS='[]'
    MISSED_IMPORT_REASON='Complete collector and exact unresolved download identity required';MISSED_IMPORT_REASON_CODE=collector_incomplete
    automation_api_ready "$app" import || return 1
    [[ "$id" =~ ^[a-z0-9-]+$ ]] || return 1
    jq -e --arg id "$id" --arg app "$app" '.downloadLedger[$id]|select(.app==$app and .flowEnrolled==true and
      ([.arrImportedAt,.arrFailedAt,.arrIgnoredAt,.arrReconciledAt,.manuallyDismissedAt,.historicalArchivedAt]|map(. // 0)|max)==0 and
      (.targets|type)=="object" and (.targets|length)>0 and (.targets|length)<=40)' "$STATE_FILE" >"$ledger" || return 1
    MISSED_IMPORT_REASON='Existing policy, pack, manual hold or recovery workflow owns this download';MISSED_IMPORT_REASON_CODE=workflow_owned
    row="${POLICY_STATE_FILE:-$STATE_DIR/state/policy-actions.json}"
    [[ ! -e "$row" ]] || { [[ -f "$row" && ! -L "$row" ]] && jq -e --arg id "$id" '.actions[$id]==null' "$row" >/dev/null; } || return 1
    row="${PACK_STATE_FILE:-$STATE_DIR/state/pack-actions.json}"
    if [[ -e "$row" ]];then
      [[ -f "$row" && ! -L "$row" ]] && pack_document_valid "$row" || return 1
      jq -e --arg id "$id" '.jobs[$id]==null or (.jobs[$id]|(.status=="observing" or .status=="blocked") and (.queueIntentAt // 0)==0 and .disposalPlan==null)' "$row" >/dev/null || return 1
      jq -e --arg id "$id" 'all(.actions[];(.packId // "")!=$id)' "$AUTOMATION_STATE_FILE" >/dev/null || return 1
    fi
    MISSED_IMPORT_REASON='Exact SAB completion is missing, failed, too recent or in the wrong category';MISSED_IMPORT_REASON_CODE=sab_completion
    local sab_history="$SAB_HISTORY" category="$SAB_TV_CATEGORY"
    [[ "$app" != Radarr ]] || category="$SAB_MOVIE_CATEGORY"
    if [[ "${MISSED_IMPORT_REFRESH_SAB:-false}" == true ]];then
      sab_history="$TMP_DIR/missed-fresh-sab-history.json";fetch_sab_history "$sab_history" || return 1
    fi
    jq --arg id "$id" --arg category "${category,,}" --argjson now "$START_TIME" '[.history.slots[]?|select((.nzo_id|ascii_downcase)==$id)]|
      select(length==1)|.[0]|select(.status=="Completed" and (.fail_message // "")=="" and
      (.category // .cat // ""|ascii_downcase)==$category and (.completed|tonumber)>0 and $now-(.completed|tonumber)>=21600)|
      {nzo_id,name,storage,completed,category:(.category // .cat)}' "$sab_history" >"$sab" || return 1
    [[ -s "$sab" ]] || return 1
    case "$app" in
      Sonarr) base="$AUTOMATION_SONARR_COMPLETE_ROOT";kind=episode;owner_kind=series;;
      Radarr) base="$AUTOMATION_RADARR_COMPLETE_ROOT";kind=movie;owner_kind=movie;;*) return 1;;
    esac
    MISSED_IMPORT_REASON='SAB completed path is missing, unsafe or not an isolated job folder';MISSED_IMPORT_REASON_CODE=source_path
    [[ "$base" == /* && "$base" != / ]] || return 1
    folder=$(missed_import_folder "$(jq -r .storage "$sab")" "$base") || return 1
    MISSED_IMPORT_REASON='Grab history must agree with every exact ledger target; mixed identities are protected';MISSED_IMPORT_REASON_CODE=grab_identity
    IFS=$'\t' read -r root key < <(arr_reconciliation_connection "$app")
    fetch_arr_history_by_download_id "$app" "$id" "$history" || return 1
    jq -e --arg id "$id" --arg app "$app" --slurpfile d "$ledger" '
      ([.records[]|select(.eventType=="grabbed")]) as $g |
      .totalRecords==(.records|length) and all(.records[];(.downloadId // ""|ascii_downcase)==$id and (.eventType|IN("downloadFolderImported","downloadFailed","downloadIgnored")|not)) and
      ($g|length)>0 and ([$g[]|{sourceTitle,quality}]|unique|length)==1 and
      (if $app=="Sonarr" then
        ([$d[0].targets[]|select(.type=="episode")|{parent:.seriesId,id:.episodeId}]|sort_by(.parent,.id))==([$g[]|{parent:.seriesId,id:.episodeId}]|unique|sort_by(.parent,.id)) and
        ([$d[0].targets[].seriesId]|unique|length)==1
       else ($d[0].targets|length)==1 and ([$d[0].targets[]|select(.type=="movie")|.movieId]|sort)==([$g[].movieId]|unique|sort) end)' "$history" >/dev/null || return 1
    parent=$(jq -r '[.targets[]|.seriesId // .movieId]|unique|select(length==1)|.[0]' "$ledger")
    [[ "$parent" =~ ^[1-9][0-9]*$ ]] || return 1
    MISSED_IMPORT_REASON='Durable prior import or manual disposition protects these targets from automatic resurrection';MISSED_IMPORT_REASON_CODE=prior_disposition
    jq -e --arg app "$app" --slurpfile wanted "$ledger" '
      all(.downloadLedger[]?|select(.app==$app and ((.arrImportedAt // 0)>0 or (.manuallyDismissedAt // 0)>0 or .reconciliationKind=="target-satisfied"));
        all(.targets[]?;. as $old|all($wanted[0].targets[];
          if $app=="Sonarr" then .seriesId!=$old.seriesId or .episodeId!=$old.episodeId else .movieId!=$old.movieId end)))' "$STATE_FILE" >/dev/null || return 1
    row="$STATE_DIR/receipts/import-receipts.json"
    if [[ -e "$row" ]];then
      [[ -f "$row" && ! -L "$row" ]] && automation_document_valid "$row" receipts || return 1
      jq -e --arg app "$app" --slurpfile wanted "$ledger" 'all(.receipts[]?|select(.app==$app);all(.targets[];. as $prior|
        all($wanted[0].targets[];if $app=="Sonarr" then .seriesId!=$prior.parentId or .episodeId!=$prior.targetId else .movieId!=$prior.targetId end)))' "$row" >/dev/null || return 1
    fi
    MISSED_IMPORT_REASON='Target is recovery-held, unmonitored, protected by tags, or profile evidence is unverified';MISSED_IMPORT_REASON_CODE=target_controls
    media_recovery_app_held "$app" "$parent" && return 1
    api_get "$root/$owner_kind/$parent" "$key" "$owner" && api_get "$root/qualityprofile" "$key" "$profiles" && api_get "$root/customformat" "$key" "$formats" || return 1
    media_control_tags_allow "$app" "$owner" || return 1
    jq -e --argjson parent "$parent" --arg app "$app" '.id==$parent and .monitored==true and
      (if $app=="Sonarr" then .tvdbId>0 else .tmdbId>0 end)' "$owner" >/dev/null || return 1
    pid=$(jq -r .qualityProfileId "$owner");jq --argjson id "$pid" '.[]|select(.id==$id)' "$profiles" >"$profile" || return 1
    jq -e 'type=="object" and (.minFormatScore|type)=="number"' "$profile" >/dev/null || return 1
    signature=$(pack_profile_signature "$profiles" "$formats") || return 1
    jq -e --arg app "$app" --arg signature "$signature" --argjson now "$START_TIME" '.profiles[$app]|.signature==$signature and .holdUntil<=$now and $now-.checkedAt<=5400' "$AUTOMATION_STATE_FILE" >/dev/null || return 1
    : >"$targets"
    while IFS= read -r row;do
      runtime_budget_allows_optional_phase missed-import-proof && missed_import_assessment_time || return 1
      target=$(jq -r '.episodeId // .movieId' <<<"$row")
      [[ "$target" =~ ^[1-9][0-9]*$ ]] || return 1
      MISSED_IMPORT_REASON='Every exact target must still be missing and monitored; prior imports/deletions are protected';MISSED_IMPORT_REASON_CODE=target_not_missing
      api_get "$root/$kind/$target" "$key" "$object" && automation_target_history "$kind" "$target" "$root" "$key" "$prior" || return 1
      jq -e 'all(.records[];.eventType!="episodeFileDeleted" and .eventType!="movieFileDeleted" and .eventType!="downloadFolderImported")' "$prior" >/dev/null || return 1
      jq -e --argjson id "$target" --argjson parent "$parent" --arg app "$app" --argjson old "$row" --slurpfile owner "$owner" '
        .id==$id and .monitored==true and .hasFile==false and (.episodeFileId // .movieFileId // 0)==0 and
        (if $app=="Sonarr" then .seriesId==$parent and (.seasonNumber|type)=="number" and .episodeNumber>0 and
          ($old.seasonNumber==null or .seasonNumber==$old.seasonNumber) and ($old.episodeNumber==null or .episodeNumber==$old.episodeNumber) and
          (.seasonNumber as $season|any($owner[0].seasons[]?;.seasonNumber==$season and .monitored==true)) else true end)' "$object" >/dev/null || return 1
      jq --arg kind "$kind" '{type:$kind,key:($kind+":"+(.id|tostring)),episodeId:(if $kind=="episode" then .id else null end),movieId:(if $kind=="movie" then .id else null end),seriesId,seasonNumber,episodeNumber,preFileKnown:true,preFileId:0}' "$object" >>"$targets" || return 1
    done < <(jq -c '.targets[]' "$ledger")
    MISSED_IMPORT_REASON='A current Arr/SAB job may own one of these targets; no competing import allowed';MISSED_IMPORT_REASON_CODE=target_ownership
    local sq="$TMP_DIR/missed-sonarr-queue.json" rq="$TMP_DIR/missed-radarr-queue.json" bq="$TMP_DIR/missed-sab-queue.json"
    fetch_arr_queue Sonarr "$SONARR_API_ROOT" "$SONARR_API_KEY" "$sq" && fetch_arr_queue Radarr "$RADARR_API_ROOT" "$RADARR_API_KEY" "$rq" && fetch_sab_queue "$bq" || return 1
    local index="$TMP_DIR/missed-fresh-index.json" ownership="$TMP_DIR/missed-fresh-ownership.json"
    prepare_media_queue_index "$index" "$sq" "$rq" "$bq" || return 1
    missed_import_ownership "$app" "$id" "$ledger" "$index" "$ownership" || return 1
    if [[ "$(jq -r .status "$ownership")" != ready ]];then
        MISSED_IMPORT_REASON=$(jq -r .reason "$ownership")
        MISSED_IMPORT_REASON_CODE=$(jq -r .reasonCode "$ownership")
        MISSED_IMPORT_OWNERS=$(jq -c .owners "$ownership")
        [[ "$(jq -r .status "$ownership")" != waiting ]] || MISSED_IMPORT_NOTE_PENDING=true
        return 1
    fi
    missed_import_assessment_time || return 1
    MISSED_IMPORT_REASON='Complete stable source inventory and rejection-free native preview are required';MISSED_IMPORT_REASON_CODE=source_inventory
    pack_source_inventory "$folder" "$base" "$source" || return 1
    MISSED_IMPORT_REASON_CODE=native_preview
    MISSED_IMPORT_REASON='Native import preview has not yet passed exact identity, source inventory and profile checks'
    query=$(jq -nr --arg folder "$folder" --arg id "$id" '"folder="+($folder|@uri)+"&downloadId="+($id|@uri)+"&filterExistingFiles=false"')
    api_get "$root/manualimport?$query" "$key" "$preview" || return 1
    if ! missed_import_preview_valid "$app" "$id" "$parent" "$source" "$targets" "$profile" "$preview";then
      MISSED_IMPORT_REASON_CODE=native_preview_refused
      MISSED_IMPORT_REASON="Native preview refused automatic import: $(jq -r '[.[]?.rejections[]?|(.reason // "unsupported native rejection")]|unique|.[0:5]|join("; ")' "$preview"). Exact identity, source coverage and profile requirements remain mandatory; payload retained. Native preview is rechecked at the next eligible assessment"
      return 1
    fi
    jq -n --arg app "$app" --arg id "$id" --arg folder "$folder" --arg signature "$signature" --slurpfile t "$targets" --slurpfile owner "$owner" --slurpfile sab "$sab" --slurpfile source "$source" --slurpfile preview "$preview" '
      {schema:1,app:$app,downloadId:$id,folder:$folder,profileSignature:$signature,sab:$sab[0],source:$source[0],preview:$preview[0],
       parentId:$owner[0].id,parentExternalId:(if $app=="Sonarr" then $owner[0].tvdbId else $owner[0].tmdbId end),
       targets:($t|map({key:.key,value:.})|from_entries),title:$owner[0].title}' >"$output"
}
missed_import_preview_valid() {
    jq -e --arg app "$1" --arg id "$2" --argjson parent "$3" --slurpfile source "$4" --slurpfile targets "$5" --slurpfile profile "$6" '
      def pos:type=="number" and .>0 and floor==.;
      type=="array" and length>0 and length<=200 and
      all(.[];. as $v|(.rejections|type)=="array" and (.rejections|length)==0 and (.size|pos) and
        (.downloadId==null or (.downloadId|ascii_downcase)==$id) and
        any($source[0].files[];.video==true and $v.path==($source[0].folder+"/"+.relative) and .size==$v.size) and
        (.customFormatScore|type)=="number" and .customFormatScore>=$profile[0].minFormatScore and
        (.quality.quality.id|pos) and
        (.quality.quality.id as $q|any($profile[0].items[]|select(.allowed==true);.quality.id==$q or any(.items[]?;.quality.id==$q))) and
        (if $app=="Sonarr" then .series.id==$parent and (.episodes|length)>0 and all(.episodes[];. as $e|
          any($targets[];.episodeId==$e.id and .seriesId==$parent and .seasonNumber==$e.seasonNumber and .episodeNumber==$e.episodeNumber))
         else (.movie.id // .movieId)==$parent end)) and
      ([.[].path]|sort)==([$source[0].files[]|select(.video)|$source[0].folder+"/"+.relative]|sort) and
      (if $app=="Sonarr" then ([.[].episodes[].id]|sort)==([$targets[].episodeId]|sort) else length==1 and ($targets|length)==1 end)' "$7" >/dev/null
}
missed_import_command_guard() {
    local candidate="$1" fresh="$TMP_DIR/missed-final.json" app id expected actual
    app=$(jq -r .app "$candidate");id=$(jq -r .downloadId "$candidate")
    jq -e '.missedImport.schema==1 and .kind=="import-retry" and .parentId==.missedImport.parentId and .app==.missedImport.app and
      .command=={name:(if .app=="Sonarr" then "DownloadedEpisodesScan" else "DownloadedMoviesScan" end),path:.missedImport.folder,downloadClientId:.downloadId,importMode:"Auto"} and
      .missedImport.downloadId==.downloadId' "$candidate" >/dev/null || return 1
    if ! START_TIME=$(date +%s) automation_window_open;then
        MISSED_IMPORT_NOTE_PENDING=true;MISSED_IMPORT_REASON_CODE=admission_window
        MISSED_IMPORT_REASON='Native SAB admission window is closed; existing source proof is preserved for revalidation'
        return 1
    fi
    expected=$(jq -Sc .missedImport "$candidate"|sha256sum|cut -d ' ' -f1) || return 1
    jq -e --arg id "missed:$app:$id" --arg fp "$expected" --argjson now "$START_TIME" '.observations[$id]|.fingerprint==$fp and .runs>=2 and .lastAt<=$now and $now-.firstAt>=240 and $now-.lastAt<=1200' "$AUTOMATION_STATE_FILE" >/dev/null || return 1
    MISSED_IMPORT_REFRESH_SAB=true missed_import_snapshot "$app" "$id" "$fresh" || return 1
    actual=$(jq -Sc . "$fresh"|sha256sum|cut -d ' ' -f1)
    MISSED_IMPORT_REASON='Source, native preview, identity or profile changed before dispatch; payload preserved'
    if ! jq -e --slurpfile old "$candidate" '.parentId==$old[0].missedImport.parentId and .parentExternalId==$old[0].missedImport.parentExternalId' "$fresh" >/dev/null;then
        MISSED_IMPORT_REASON_CODE=provider_changed;return 1
    fi
    if [[ "$expected" != "$actual" ]];then
        MISSED_IMPORT_NOTE_PENDING=true;MISSED_IMPORT_REASON_CODE=evidence_changed
        return 1
    fi
    if ! START_TIME=$(date +%s) automation_window_open;then
        MISSED_IMPORT_NOTE_PENDING=true;MISSED_IMPORT_REASON_CODE=admission_window
        MISSED_IMPORT_REASON='Native SAB admission window closed during fresh checks; no import was submitted'
        return 1
    fi
    return 0
}
missed_import_followup() {
    local action="$1" action_key="$2" record="$TMP_DIR/missed-followup-record.json" previous="${DOWNLOAD_LEDGER_RECONCILIATION_RESULTS_FILE:-}" result="$TMP_DIR/missed-followup-result.jsonl" fp runs files
    local root key owner="$TMP_DIR/missed-followup-owner.json" owner_kind=movie
    [[ "$(jq -r .app "$action")" != Sonarr ]] || owner_kind=series
    IFS=$'\t' read -r root key < <(arr_reconciliation_connection "$(jq -r .app "$action")")
    if ! api_get "$root/$owner_kind/$(jq -r .parentId "$action")" "$key" "$owner" ||
      ! jq -e --slurpfile a "$action" '.id==$a[0].parentId and (if $a[0].app=="Sonarr" then .tvdbId else .tmdbId end)==$a[0].parentExternalId' "$owner" >/dev/null;then
      automation_state_update '.actions[$id].proofRuns=0|.actions[$id].proofFingerprint=""' --arg id "$action_key";return $?
    fi
    jq '{id:.downloadId,app,targets:.missedImport.targets,sabQueuedAt:.startedAt,arrGrabbedAt:.startedAt}' "$action" >"$record" || return 1
    DOWNLOAD_LEDGER_RECONCILIATION_RESULTS_FILE="$result";: >"$result"
    record_arr_database_file_reconciliation "$(jq -r .downloadId "$action")" "$(jq -r .app "$action")" "$(cat "$record")" || true
    DOWNLOAD_LEDGER_RECONCILIATION_RESULTS_FILE="$previous"
    local -a objects=();local target app object file_id media added
    app=$(jq -r .app "$action")
    local valid=true
    jq -se 'length==1 and .[0].scanOk==true and .[0].evidenceFound==true and .[0].kind=="verified-arr-file-record"' "$result" >/dev/null || valid=false
    if [[ "$valid" == true ]];then
      while read -r target;do
        if [[ "$app" == Sonarr ]];then object="$TMP_DIR/sonarr-reconcile-episode-$target.json";else object="$TMP_DIR/radarr-reconcile-movie-$target.json";fi
        objects+=("$object")
        file_id=$(jq -r '.episodeFileId // .movieFileId' "$object") || { valid=false;break; }
        if [[ "$app" == Sonarr ]];then media="$TMP_DIR/sonarr-reconcile-episodefile-$file_id.json";else media="$TMP_DIR/radarr-reconcile-moviefile-$file_id.json";fi
        added=$(date_to_epoch "$(jq -r '.dateAdded // ""' "$media")")
        if ! [[ "$added" =~ ^[0-9]+$ ]] || ((added<$(jq -r .startedAt "$action") || added>START_TIME+120));then valid=false;break;fi
      done < <(jq -r '.missedImport.targets[]|.episodeId // .movieId' "$action")
    fi
    if [[ "$valid" != true ]];then
      automation_state_update '.actions[$id].proofRuns=0|.actions[$id].proofFingerprint=""' --arg id "$action_key";return $?
    fi
    fp=$(jq -r .fingerprint "$result")
    automation_state_update '.actions[$id].proofRuns=(if .actions[$id].proofFingerprint==$fp then (.actions[$id].proofRuns // 0)+1 else 1 end)|.actions[$id].proofFingerprint=$fp' --arg id "$action_key" --arg fp "$fp" || return 1
    runs=$(jq -r --arg id "$action_key" '.actions[$id].proofRuns' "$AUTOMATION_STATE_FILE")
    ((runs>=2)) || return 0
    files=$(jq -sc '[.[]|.episodeFileId // .movieFileId]|sort|unique' "${objects[@]}") || return 1
    automation_state_update '.actions[$id]+={outcome:"import_verified",verifiedAt:$now,verifiedFileIds:$files,verifiedFileId:$files[0],verificationScope:"Every exact target has a fresh valid file record on two scans; import initiator unproven"}' --arg id "$action_key" --argjson now "$START_TIME" --argjson files "$files" || return 1
    local id;id=$(jq -r .downloadId "$action")
    if [[ "$app" == Sonarr && -f "${PACK_STATE_FILE:-}" ]] && jq -e --arg id "$id" '.jobs[$id].missedImportDelegated==true' "$PACK_STATE_FILE" >/dev/null;then
      pack_update '.jobs[$id].status="resolved"|.jobs[$id].reason="Missed-import recovery verified every exact target file on two scans; import initiator unproven; no script payload disposal"' --arg id "$id" || return 1
    fi
}
automation_missed_import_retries() {
    [[ "$AUTOMATION_MISSED_IMPORT_ENABLED" == true ]] && automation_api_ready || return 0
    local row app id count last plan="$TMP_DIR/missed-plan.json" candidate="$TMP_DIR/missed-candidate.json" fp target
    local index="${MEDIA_QUEUE_INDEX:-$TMP_DIR/native-queue-index.json}" preflight="$TMP_DIR/missed-preflight.jsonl" admission_open=false preparation_open=false pending status assessed=0
    local MISSED_IMPORT_ASSESS_DEADLINE="${MISSED_IMPORT_ASSESS_DEADLINE:-}"
    # Assessment runs outside mutation windows. Rebuild only from fresh complete
    # native collections if the main collector has not already made its index.
    if [[ ! -s "$index" ]];then
        prepare_media_queue_index "$index" "$SONARR_QUEUE" "$RADARR_QUEUE" "$SAB_QUEUE" || return 1
    fi
    missed_import_preflight "$index" "$preflight" || return 1
    missed_import_publish_owner_notes "$preflight" || return 1
    automation_window_open && admission_open=true
    if [[ "$admission_open" == true ]] || missed_import_preparation_open;then preparation_open=true;fi
    if [[ "$preparation_open" != true ]];then
        local waiting="$TMP_DIR/missed-preparation-wait.json"
        jq --slurpfile rows "$preflight" --argjson now "$START_TIME" '
          reduce ($rows[]|select(.status=="ready")) as $r (. ;
            .monitor.missedImports[$r.id] as $old |
            if $old==null or $old.reasonCode=="target_owned" or ($old.reasonCode=="preparation_window" and $now-$old.checkedAt>=900) then
              .monitor.missedImports[$r.id]={pending:true,status:"waiting",reasonCode:"preparation_window",owners:[],checkedAt:$now,
                reason:"Exact targets have no current queue owner; bounded source preparation is scheduled before the next verified native SAB window"}
            else . end)' "$STATE_FILE" >"$waiting" && save_state "$waiting" || return 1
        missed_import_publish_progress "$preflight" 0 "$admission_open" false || return 1
        return 0
    fi
    MISSED_IMPORT_ASSESS_DEADLINE=$(( $(date +%s)+30 ))
    while IFS= read -r row;do
      if ! runtime_budget_allows_optional_phase missed-import-assessment || ! missed_import_assessment_time;then break;fi
      assessed=$((assessed+1))
      app=$(jq -r .app <<<"$row");id=$(jq -r .id <<<"$row")
      automation_api_ready "$app" import || continue
      count=$(jq --arg id "$id" --arg app "$app" '[.actions[]|select(.app==$app and .kind=="import-retry" and .downloadId==$id)]|length' "$AUTOMATION_STATE_FILE")
      last=$(jq --arg id "$id" --arg app "$app" '[.actions[]|select(.app==$app and .kind=="import-retry" and .downloadId==$id)|.startedAt]|max // 0' "$AUTOMATION_STATE_FILE")
      if ((count>=AUTOMATION_IMPORT_RETRY_MAX_ATTEMPTS));then missed_import_note "$id" false 'Three native Auto import attempts exhausted; payload preserved. Review the import/source blocker; no further retry or replacement search authorized' review retries_exhausted;continue;fi
      if ((count>0 && START_TIME-last<14400));then missed_import_note "$id" true 'Native Auto import requested; exact file verification continues. Four-hour retry spacing remains in force' waiting retry_spacing;continue;fi
      if ! missed_import_snapshot "$app" "$id" "$plan";then
        status=review;[[ "${MISSED_IMPORT_NOTE_PENDING:-false}" != true ]] || status=waiting
        missed_import_note "$id" "${MISSED_IMPORT_NOTE_PENDING:-false}" "$MISSED_IMPORT_REASON" "$status" "${MISSED_IMPORT_REASON_CODE:-eligibility}" "${MISSED_IMPORT_OWNERS:-[]}" || return 1
        continue
      fi
      fp=$(jq -Sc . "$plan"|sha256sum|cut -d ' ' -f1)
      if ! automation_observe_candidate "missed:$app:$id" "$fp";then
        missed_import_note "$id" true 'Exact missed-import checks passed; awaiting a second stable observation. No forced import or acknowledgement is required' observing stable_proof || return 1
        continue
      fi
      # Only the existing submission path can admit a command; it independently
      # checks the current clock/window, source, identity, maintenance and budget.
      if [[ "$admission_open" != true ]] || ! automation_app_controls_ready "$app" import || ! automation_action_budget;then
        missed_import_note "$id" true 'Two exact source/target observations passed; awaiting the approved native SAB window, controls and shared action budget. Fresh dispatch checks remain mandatory' ready_waiting_window admission || return 1
        continue
      fi
      target=$(jq -r '[.targets[]|.episodeId // .movieId]|min' "$plan")
      jq --argjson target "$target" '. as $p|{key:($p.app+":missed-import:"+$p.downloadId),app,kind:"import-retry",downloadId,
        mediaKind:(if .app=="Sonarr" then "episode" else "movie" end),targetId:$target,parentId,title,
        identity:([.targets[]|select((.episodeId // .movieId)==$target)]|first),parentExternalId,
        reason:["Completed SAB download absent from Arr queue; every missing target and source file verified"],missedImport:.,
        command:{name:(if .app=="Sonarr" then "DownloadedEpisodesScan" else "DownloadedMoviesScan" end),path:.folder,downloadClientId:.downloadId,importMode:"Auto"}}' "$plan" >"$candidate" || return 1
      local root key;IFS=$'\t' read -r root key < <(arr_reconciliation_connection "$app")
      if automation_submit_command "$candidate" "$root" "$key";then
        missed_import_note "$id" true 'Guarded Auto import admitted or locally deferred by the shared action budget; awaiting verified file records, not assuming command success' waiting import_followup || return 1
        if [[ "$app" == Sonarr && -f "${PACK_STATE_FILE:-}" ]] && jq -e --arg id "$id" '.jobs[$id]!=null' "$PACK_STATE_FILE" >/dev/null &&
          jq -e --arg id "$id" 'any(.actions[];.downloadId==$id and .missedImport!=null and (.status=="accepted" or .status=="completed"))' "$AUTOMATION_STATE_FILE" >/dev/null;then
          pack_update '.jobs[$id].missedImportDelegated=true|.jobs[$id].reason="Guarded missed-import Auto recovery owns follow-up; no queue disposition or payload disposal authorized"' --arg id "$id" || return 1
        fi
      else
        status=review;pending=false
        if [[ "${MISSED_IMPORT_NOTE_PENDING:-false}" == true ]];then status=waiting;pending=true;fi
        if [[ "$pending" == true ]];then
            missed_import_note "$id" true "$MISSED_IMPORT_REASON" "$status" "${MISSED_IMPORT_REASON_CODE:-final_guard}" || return 1
        else missed_import_note "$id" false 'Final identity/source/maintenance/command check refused or request outcome is unverified; payload preserved' review final_guard || return 1;fi
      fi
    done < <(jq -sc --slurpfile a "$AUTOMATION_STATE_FILE" --slurpfile s "$STATE_FILE" --argjson now "$START_TIME" \
        --argjson max "$AUTOMATION_MISSED_IMPORT_MAX_CHECKS" --argjson window "$admission_open" \
        --argjson interval "$((MONITOR_EXPECTED_INTERVAL_MINUTES*180))" '
      [.[]|select(.status=="ready")|. as $r|
       ($a[0].observations["missed:"+.app+":"+.id] // {}) as $o|
       ($s[0].monitor.missedImports[.id].checkedAt // 0) as $checked|
       (($o.runs // 0)==1 and $now-($o.lastAt // 0)<1800) as $confirm|
       select($window or $confirm or $s[0].monitor.missedImports[.id].reasonCode=="preparation_window" or $now-$checked>=$interval)|
       .+{priority:(if $window and ($o.runs // 0)>=2 and $now-($o.lastAt // 0)<=1200 then 0 elif $confirm then 1 else 2 end),checked:$checked}]
       |sort_by(.priority,.checked,.id)|.[:$max][]' "$preflight")
    missed_import_publish_progress "$preflight" "$assessed" "$admission_open" true
}

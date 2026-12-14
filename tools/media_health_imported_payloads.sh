# shellcheck shell=bash
# Import receipts change reporting only. They confer no cleanup/import authority.
imported_payload_message() { printf '%s' 'Exact native import recorded; retained download source awaits guarded media_cleanup assessment'; }
reconciled_source_message() { printf '%s' 'Library target previously verified; downloaded copy preserved while cleanup proves its disposition. This is not a missing-import failure or proof that this download imported'; }
prepare_imported_payload_index() {
    IMPORTED_PAYLOAD_INDEX="$TMP_DIR/imported-payload-index.json"
    printf '{}' >"$IMPORTED_PAYLOAD_INDEX"
    [[ "$SAB_HISTORY_OK" == true && "$SONARR_QUEUE_OK" == true && "$RADARR_QUEUE_OK" == true ]] || return 0
    local receipts="$STATE_DIR/receipts/import-receipts.json"
    [[ -f "$receipts" && ! -L "$receipts" ]] && arr_import_receipt_document_valid "$receipts" || return 0
    prepare_sab_history_index || return 1
    jq -n --argjson now "$START_TIME" --slurpfile history "$TMP_DIR/sab-normalized-history.json" --slurpfile state "$STATE_FILE" --slurpfile receipts "$receipts" '
      def pos:type=="number" and .>0 and floor==.;
      reduce ($history[0][]|select((.status // ""|ascii_downcase)=="completed")) as $job ({};
        ($job.nzo_id // ""|ascii_downcase) as $id | $state[0].downloadLedger[$id] as $d |
        $receipts[0].receipts[$d.app+":"+$id] as $r |
        if $id!="" and $d!=null and $r!=null and $r.conflict==false and $r.downloadId==$id and
          $r.sab.nzo_id==$job.nzo_id and $r.sab.name==($job.name // $job.nzb_name) and $r.sab.storage==$job.storage and
          (($r.sab.completed|tonumber?) // 0)>0 and (($r.sab.completed|tonumber?) // 0)==(($job.completed|tonumber?) // 0) and
          ($r.sab.category // ""|ascii_downcase)==($job.category // $job.cat // ""|ascii_downcase) and
          ($d.targets|type)=="object" and ($d.targets|length)>0 and
          (if $d.app=="Sonarr" then ([ $d.targets[].seriesId ]|unique|length)==1 else ($d.targets|length)==1 end) and
          all($d.targets[];. as $target|any($r.targets[];
            (.parentExternalId|pos) and (.importedAt|pos) and .importedAt<=$now and
            (if $d.app=="Sonarr" then .kind=="episode" and .targetId==$target.episodeId and .parentId==$target.seriesId and
              (.seasonNumber==$target.seasonNumber or $target.seasonNumber==null) and (.episodeNumber==$target.episodeNumber or $target.episodeNumber==null)
             else .kind=="movie" and .targetId==$target.movieId and .parentId==$target.movieId end)))
        then .[$id]={app:$d.app,importedAt:$r.lastImportAt,targets:($d.targets|length),proof:"exact-native-import-receipt"} else . end)' >"$IMPORTED_PAYLOAD_INDEX.next" && mv "$IMPORTED_PAYLOAD_INDEX.next" "$IMPORTED_PAYLOAD_INDEX" || return 1
    # Historical target-file proof is a separate outcome, never an import receipt
    # or present-day library/disposal proof. Conflicting native receipts still hold.
    jq --argjson now "$START_TIME" --arg tv "${SAB_TV_CATEGORY,,}" --arg movie "${SAB_MOVIE_CATEGORY,,}" --slurpfile history "$TMP_DIR/sab-normalized-history.json" --slurpfile state "$STATE_FILE" --slurpfile receipts "$receipts" '
      reduce ($history[0][]|select((.status // ""|ascii_downcase)=="completed")) as $job (. ;
        ($job.nzo_id // ""|ascii_downcase) as $id | $state[0].downloadLedger[$id] as $d |
        if .[$id]==null and $d!=null and $receipts[0].receipts[$d.app+":"+$id]==null and
          (if $d.app=="Sonarr" then ($job.category // $job.cat // ""|ascii_downcase)==$tv else ($job.category // $job.cat // ""|ascii_downcase)==$movie end) and
          $d.release==($job.name // $job.nzb_name) and ($job.storage|type)=="string" and ($job.storage|startswith("/")) and
          ($d.sabCompletedAt // 0)>0 and $d.sabCompletedAt==(($job.completed|tonumber?) // 0) and
          $d.reconciliationKind=="verified-arr-file-record" and $d.reconciliationCandidateRuns>=2 and $d.reconciliationLastScanOk==true and
          ($d.reconciliationCandidateFingerprint // ""|test("^[a-f0-9]{64}$")) and $d.arrReconciledAt>=$d.sabCompletedAt and $d.arrReconciledAt<=$now and
          ($d.targets|type)=="object" and ($d.targets|length)>0 and
          (if $d.app=="Sonarr" then all($d.targets[];.type=="episode" and .seriesId>0 and .episodeId>0) and ([ $d.targets[].seriesId ]|unique|length)==1
           elif $d.app=="Radarr" then ($d.targets|length)==1 and all($d.targets[];.type=="movie" and .movieId>0) else false end)
        then .[$id]={app:$d.app,verifiedAt:$d.arrReconciledAt,ledgerTargets:($d.targets|length),proof:"previous-two-scan-file-record"} else . end) |
      with_entries(.key as $id|($state[0].monitor.reviewedNotices["SAB:"+$id].reopenedAt // 0) as $changed|
        select($changed==0 or (.value.proof=="exact-native-import-receipt" and .value.importedAt>$changed)))' "$IMPORTED_PAYLOAD_INDEX" >"$IMPORTED_PAYLOAD_INDEX.next" && mv "$IMPORTED_PAYLOAD_INDEX.next" "$IMPORTED_PAYLOAD_INDEX"
}
reconcile_imported_payload_alerts() {
    [[ -s "${IMPORTED_PAYLOAD_INDEX:-}" ]] || return 0
    local rows="$TMP_DIR/imported-payload-corrections.jsonl" tmp="$TMP_DIR/state.imported-payloads.json" id sig message
    message=$(imported_payload_message)
    : >"$rows"
    local row classification
    while IFS= read -r row;do
        IFS=$'\t' read -r id classification < <(jq -r '[.id,.classification]|@tsv' <<<"$row")
        message=$(imported_payload_message);[[ "$classification" != SAB_RECONCILED_SOURCE_PENDING ]] || message=$(reconciled_source_message)
        sig=$(issue_signature SABnzbd "$id" "$classification" INFO waiting "$message") || return 1
        jq -nc --arg id "$id" --arg signature "$sig" --arg classification "$classification" --arg message "$message" \
          '{id:$id,key:("SAB:"+$id),signature:$signature,classification:$classification,message:$message}' >>"$rows" || return 1
    done < <(jq -c --slurpfile proof "$IMPORTED_PAYLOAD_INDEX" '.issues|to_entries[]|select(.value.active==true and .value.classification=="SAB_STRANDED_MEDIA")|.key|select(startswith("SAB:"))|ltrimstr("SAB:")|select($proof[0][.]!=null)|{id:.,classification:(if $proof[0][.].proof=="exact-native-import-receipt" then "SAB_IMPORTED_PAYLOAD_PENDING" else "SAB_RECONCILED_SOURCE_PENDING" end)}' "$STATE_FILE")
    [[ -s "$rows" ]] || return 0
    jq --slurpfile rows "$rows" --arg message "$message" --argjson now "$START_TIME" '
      reduce $rows[] as $r (.;.issues[$r.key] += {signature:$r.signature,classification:$r.classification,severity:"INFO",stage:"waiting",message:$r.message,reminderCount:0} |
        .monitor.notification.outbox|=(. // {}|with_entries(select(.value.issueKey!=$r.key or (.value.event!="new" and .value.event!="reminder"))))) |
      .monitor.importedPayloadCorrections={observedAt:$now,count:($rows|length),nativeImportReceipts:([$rows[]|select(.classification=="SAB_IMPORTED_PAYLOAD_PENDING")]|length),previousFileProof:([$rows[]|select(.classification=="SAB_RECONCILED_SOURCE_PENDING")]|length),sampleIds:[$rows[0:8][].id],reason:"Native import receipts or previous two-scan target-file evidence replace the false missing-import claim; source disposition remains independently guarded"}' "$STATE_FILE" >"$tmp" && save_state "$tmp" || return 1
    local count;count=$(wc -l <"$rows")
    log "Corrected $count retained-source alert(s) using native import/previous file evidence; no media moved/deleted or imports forced"
    queue_group_notification 'Monitor:imported-payload-classification' "imported-payloads:$START_TIME" Monitor 'Retained download alerts reconciled' IMPORTED_PAYLOAD_CLASSIFICATION INFO 0 \
      "Finding: $count retained downloads have native import or earlier target-file evidence."$'\n'"Action taken: Reclassified misleading stranded/missing-import alerts as pending guarded source assessment. Actual import receipts and earlier file verification remain separate outcomes. No files were moved/deleted and no import was forced."$'\n'"Recommended next step: media_cleanup owns current destination/source checks and any verified disposal; review only its specific blockers." progress
}

reconcile_identity_alert_presentation() {
    local rows="$TMP_DIR/identity-alert-presentations.jsonl" id sig tmp="$TMP_DIR/state.identity-alerts.json" message
    message='Native grab/import evidence disagrees about series or episode identity; verify the Sonarr match. Automatic import remains guarded; payload and library media preserved'
    : >"$rows"
    while read -r id;do
      sig=$(issue_signature Sonarr "FLOW:DOWNLOAD:$id" DOWNLOAD_FLOW_IDENTITY_REVIEW WARNING review DOWNLOAD_FLOW_IDENTITY_REVIEW) || return 1
      jq -nc --arg id "$id" --arg sig "$sig" '{key:("FLOW:DOWNLOAD:"+$id),signature:$sig}' >>"$rows" || return 1
    done < <(jq -r '. as $state|.issues|to_entries[]|select(.value.active==true and .value.classification=="DOWNLOAD_FLOW_IMPORT_MISSING")|
      .key|select(startswith("FLOW:DOWNLOAD:"))|ltrimstr("FLOW:DOWNLOAD:")|. as $id|
      select($state.downloadLedger[$id].app=="Sonarr" and ($state.downloadLedger[$id].originalWarning // ""|test("Episode .*was not found in the grabbed release|series.*matched.*by ID";"i")))' "$STATE_FILE")
    [[ -s "$rows" ]] || return 0
    jq --slurpfile rows "$rows" --arg message "$message" --argjson now "$START_TIME" '
      reduce $rows[] as $r (.;.issues[$r.key] += {signature:$r.signature,classification:"DOWNLOAD_FLOW_IDENTITY_REVIEW",severity:"WARNING",stage:"review",message:$message,normalizedMessage:"DOWNLOAD_FLOW_IDENTITY_REVIEW",reminderCount:0} |
        .monitor.notification.outbox|=(. // {}|with_entries(select(.value.issueKey!=$r.key or (.value.event!="new" and .value.event!="reminder"))))) |
      .monitor.identityAlertCorrections={observedAt:$now,count:($rows|length),reason:"Native matching conflict presented explicitly; no import, media deletion or resolution inferred"}' "$STATE_FILE" >"$tmp" && save_state "$tmp"
}

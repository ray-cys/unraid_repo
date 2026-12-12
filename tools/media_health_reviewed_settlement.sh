# shellcheck shell=bash
# User-confirmed administrative settlement is not an import/disposal receipt.
# Stable native identity + source inventory prevent age-only repeat alerts;
# new jobs or changed metadata/inventory re-enter ordinary monitoring.
reviewed_native_fingerprint() {
    jq -Sc '{id:(.nzo_id // ""|ascii_downcase),name:(.name // .nzb_name),storage,completed:(.completed|tonumber),category:(.category // .cat|ascii_downcase),status:(.status|ascii_downcase)}' "$1" | sha256sum | cut -d ' ' -f1
}
reviewed_source_matches() {
    local id="${1,,}" item="$2" stats="$3" baseline="$TMP_DIR/reviewed-source-baseline.json" native="$TMP_DIR/reviewed-source-native.json" fingerprint inventory tmp="$TMP_DIR/state.reviewed-source-change.json"
    REVIEWED_SOURCE_CHANGED=false
    jq --arg key "SAB:$id" '.monitor.reviewedNotices[$key] // null' "$STATE_FILE" >"$baseline" || return 1
    jq -e '.kind=="sab-source" and (.reopenedAt // 0)==0' "$baseline" >/dev/null || return 1
    printf '%s' "$item" >"$native";fingerprint=$(reviewed_native_fingerprint "$native") || return 1
    inventory=$(jq -er '.inventoryFingerprint|select(test("^[a-f0-9]{64}$"))' <<<"$stats") || return 1
    if jq -e --arg native "$fingerprint" --arg inventory "$inventory" '.nativeFingerprint==$native and .inventoryFingerprint==$inventory' "$baseline" >/dev/null;then return 0;fi
    REVIEWED_SOURCE_CHANGED=true
    jq --arg key "SAB:$id" --argjson now "$START_TIME" '.monitor.reviewedNotices[$key].reopenedAt=$now | .monitor.reviewedNotices[$key].reopenReason="Native source identity or file inventory changed after user review"' "$STATE_FILE" >"$tmp" && save_state "$tmp" || return 1
    return 1
}
reviewed_history_matches() {
    local key="$1" signature="$2"
    jq -e --arg key "$key" --arg signature "$signature" '.monitor.reviewedNotices[$key]|.kind=="history" and .signature==$signature' "$STATE_FILE" >/dev/null
}
settlement_collect_native() {
    local app base key contract="$TMP_DIR/settlement-contract.json"
    SONARR_QUEUE="$TMP_DIR/settlement-sonarr.json";RADARR_QUEUE="$TMP_DIR/settlement-radarr.json";SAB_QUEUE="$TMP_DIR/settlement-sab-queue.json";SAB_HISTORY="$TMP_DIR/settlement-sab-history.json"
    for app in Sonarr Radarr;do
      if [[ "$app" == Sonarr ]];then base=$SONARR_URL;key=$SONARR_API_KEY;else base=$RADARR_URL;key=$RADARR_API_KEY;fi
      arr_contract_cached "$app" "$base" "$key" "$TMP_DIR" "$contract" || return 1
      if [[ "$app" == Sonarr ]];then SONARR_API_ROOT=$(jq -er .root "$contract");fetch_arr_queue "$app" "$SONARR_API_ROOT" "$key" "$SONARR_QUEUE" || return 1
      else RADARR_API_ROOT=$(jq -er .root "$contract");fetch_arr_queue "$app" "$RADARR_API_ROOT" "$key" "$RADARR_QUEUE" || return 1;fi
    done
    fetch_sab_queue "$SAB_QUEUE" && fetch_sab_history "$SAB_HISTORY" || return 1
    monitor_discover_paths || return 1
    mountpoint -q "$SAB_REQUIRED_MOUNT" || return 1
}
settlement_record() {
    local key="$1" output="$2" stats="$TMP_DIR/settlement-source-stats.json" issue="$TMP_DIR/settlement-issue.json" job="$TMP_DIR/settlement-job.json" id kind native inventory='absent' path root ledger
    jq --arg key "$key" '.issues[$key]' "$STATE_FILE" >"$issue" || return 1
    jq -e --argjson cutoff "${REVIEWED_SETTLEMENT_CUTOFF:-$START_TIME}" --arg key "$key" '.active==true and (.firstSeen // 0)<=$cutoff and (
      (($key|startswith("FLOW:DOWNLOAD:")) and (.classification|test("^DOWNLOAD_FLOW_(IMPORT_MISSING|IDENTITY_REVIEW|REVIEW_REQUIRED|SAB_VANISHED|NOT_REACHED_SAB)$"))) or
      (($key|startswith("SAB:")) and (.classification|test("^SAB_(STRANDED_(MEDIA|ARCHIVE|OTHER)|IMPORTED_PAYLOAD_PENDING|RECONCILED_SOURCE_PENDING)$"))) or
      .classification=="ARR_DOWNLOAD_FAILED_HISTORY")' "$issue" >/dev/null || return 1
    id=${key#FLOW:DOWNLOAD:};kind=flow
    if [[ "$key" == SAB:* ]];then id=${key#SAB:};kind=sab-source
    elif [[ "$key" != FLOW:DOWNLOAD:* ]];then kind=history;id='';fi
    if [[ -n "$id" ]];then
      id=${id,,};[[ "$id" =~ ^[a-z0-9-]+$ ]] || return 1
      jq -en --arg id "$id" --slurpfile s "$SONARR_QUEUE" --slurpfile r "$RADARR_QUEUE" --slurpfile b "$SAB_QUEUE" '
        all($s[0].records[], $r[0].records[];(.downloadId // ""|ascii_downcase)!=$id) and all($b[0].queue.slots[];(.nzo_id // ""|ascii_downcase)!=$id)' >/dev/null || return 1
      # Uncertain or active command journals remain immutable and ineligible.
      local actions="$STATE_DIR/state/automation-actions.json" policy="$STATE_DIR/state/policy-actions.json" packs="$STATE_DIR/state/pack-actions.json"
      if [[ -f "$actions" ]];then automation_document_valid "$actions" actions && jq -e --arg id "$id" 'all(.actions[];(.downloadId // "")!=$id or .outcome=="import_verified" or .status=="failed")' "$actions" >/dev/null || return 1;fi
      if [[ -f "$policy" ]];then policy_validate_journal "$policy" && jq -e --arg id "$id" '.actions[$id]==null or .actions[$id].status=="done"' "$policy" >/dev/null || return 1;fi
      if [[ -f "$packs" ]];then pack_document_valid "$packs" && jq -e --arg id "$id" '.jobs[$id]==null or (.jobs[$id].queueIntentAt // 0)==0 or .jobs[$id].status=="resolved"' "$packs" >/dev/null || return 1;fi
    fi
    if [[ "$kind" == sab-source ]];then
      jq --arg id "$id" '[.history.slots[]|select((.nzo_id // ""|ascii_downcase)==$id)]|select(length==1)|.[0]|select((.status|ascii_downcase)=="completed")' "$SAB_HISTORY" >"$job" || return 1
      [[ -s "$job" ]] || return 1
      root=$(sab_category_root "$(jq -r '.category // .cat // ""' "$job")");[[ -n "$root" ]] || return 1
      path=$(resolve_sab_path "$(cat "$job")" "$root") || return 1
      if [[ -e "$path" ]];then
        analyze_sab_path "$path" >"$stats" || return 1
        jq -e --argjson cutoff "${REVIEWED_SETTLEMENT_CUTOFF:-$START_TIME}" '.latestFileModifiedAt<=$cutoff' "$stats" >/dev/null || return 1
        inventory=$(jq -er '.inventoryFingerprint|select(test("^[a-f0-9]{64}$"))' "$stats") || return 1
      fi
      native=$(reviewed_native_fingerprint "$job") || return 1
    elif [[ "$kind" == flow ]];then
      jq -e --arg id "$id" '.downloadLedger[$id]!=null' "$STATE_FILE" >/dev/null || return 1
      native=$(jq -Sc --arg id "$id" '.downloadLedger[$id]|select(.!=null)|{id,app,release,sabCompletedAt,targets}' "$STATE_FILE"|sha256sum|cut -d ' ' -f1) || return 1
    else native=$(jq -r .signature "$issue");fi
    jq -nc --arg key "$key" --arg id "$id" --arg kind "$kind" --arg native "$native" --arg inventory "$inventory" --slurpfile issue "$issue" '
      {key:$key,id:$id,kind:$kind,signature:$issue[0].signature,ackId:$issue[0].ackId,classification:$issue[0].classification,
       title:$issue[0].title,nativeFingerprint:$native,inventoryFingerprint:$inventory}' >"$output"
}
settle_reviewed_notices() {
    local execute=false manifest='' count='' reason='' arg output="$STATE_DIR/reports/reviewed-settlement-preview.json" rows="$TMP_DIR/settlement-rows.jsonl" skipped="$TMP_DIR/settlement-skipped.jsonl" key row="$TMP_DIR/settlement-row.json" tmp="$TMP_DIR/state.reviewed-settlement.json" batch audit
    REVIEWED_SETTLEMENT_EXECUTED=false
    local REVIEWED_SETTLEMENT_CUTOFF=$START_TIME
    while (($#));do
      case "$1" in
        --execute) execute=true;shift;;
        --manifest|--confirm-count|--reason|--before-epoch)
          arg=$1;[[ -n "${2:-}" ]] || return 2
          case "$arg" in --manifest) manifest=$2;;--confirm-count) count=$2;;--reason) reason=$2;;--before-epoch) REVIEWED_SETTLEMENT_CUTOFF=$2;;esac;shift 2;;
        *) printf 'Unknown reviewed-settlement option: %s\n' "$1" >&2;return 2;;
      esac
    done
    [[ "$REVIEWED_SETTLEMENT_CUTOFF" =~ ^[1-9][0-9]*$ ]] && ((REVIEWED_SETTLEMENT_CUTOFF<=START_TIME)) || return 2
    if [[ "$execute" == true ]];then
      [[ "$manifest" == "$output" && -f "$manifest" && ! -L "$manifest" && "$count" =~ ^[1-9][0-9]*$ && -n "$reason" ]] || { printf 'Execution requires the saved preview manifest, its exact positive count and a reason\n' >&2;return 2; }
      jq -e --argjson now "$START_TIME" --argjson count "$count" '.schema==1 and .kind=="user-reviewed-notices" and .previewAt<=$now and .previewAt>=$now-3600 and (.scopeCutoff|type)=="number" and .scopeCutoff<=.previewAt and (.records|length)==$count and ([.records[].key]|unique|length)==$count' "$manifest" >/dev/null || return 2
      REVIEWED_SETTLEMENT_CUTOFF=$(jq -er .scopeCutoff "$manifest")
      cp "$manifest" "$TMP_DIR/settlement-reviewed.json";manifest="$TMP_DIR/settlement-reviewed.json"
    fi
    settlement_collect_native || { printf 'Settlement deferred: complete native queues/history and source mapping are required\n' >&2;return 3; }
    : >"$rows";: >"$skipped"
    local keys="$TMP_DIR/settlement-keys"
    if [[ "$execute" == true ]];then jq -r '.records[].key' "$manifest" >"$keys"
    else
      jq -r '.issues|to_entries[]|select(.value.active==true)|select(
        ((.key|startswith("FLOW:DOWNLOAD:")) and (.value.classification|test("^DOWNLOAD_FLOW_(IMPORT_MISSING|IDENTITY_REVIEW|REVIEW_REQUIRED|SAB_VANISHED|NOT_REACHED_SAB)$"))) or
        ((.key|startswith("SAB:")) and (.value.classification|test("^SAB_(STRANDED_(MEDIA|ARCHIVE|OTHER)|IMPORTED_PAYLOAD_PENDING|RECONCILED_SOURCE_PENDING)$"))) or
        .value.classification=="ARR_DOWNLOAD_FAILED_HISTORY")|.key' "$STATE_FILE" >"$keys" || return 1
    fi
    while IFS= read -r key;do
      if settlement_record "$key" "$row";then cat "$row" >>"$rows"
      else
        if [[ "$execute" == true ]];then printf 'Reviewed selection changed or is now protected: %s\n' "$key" >&2;return 3;fi
        jq -nc --arg key "$key" '{key:$key,reason:"Current native job, unresolved journal or exact source mapping/inventory could not be safely excluded"}' >>"$skipped"
      fi
    done <"$keys"
    if [[ "$execute" != true ]];then
      mkdir -p "$STATE_DIR/reports"
      jq -sn --slurpfile records "$rows" --slurpfile skipped "$skipped" --argjson at "$START_TIME" --argjson cutoff "$REVIEWED_SETTLEMENT_CUTOFF" '{schema:1,kind:"user-reviewed-notices",previewAt:$at,scopeCutoff:$cutoff,records:$records,skipped:$skipped}' >"$output.next" && mv "$output.next" "$output" || return 1
      jq -r --arg path "$output" '"Reviewable notices: "+(.records|length|tostring)+"; protected/skipped: "+(.skipped|length|tostring)+"\nPreview manifest: "+$path' "$output"
      return 0
    fi
    jq -se --slurpfile old "$manifest" '(sort_by(.key))==($old[0].records|sort_by(.key))' "$rows" >/dev/null || { printf 'Reviewed signatures, native identity or source inventory changed; create a fresh preview\n' >&2;return 3; }
    batch="reviewed-${START_TIME}-$$";audit="$STATE_DIR/receipts/reviewed-settlements/$batch.json"
    mkdir -p "${audit%/*}"
    jq --arg batch "$batch" --arg reason "$reason" --argjson now "$START_TIME" --slurpfile state "$STATE_FILE" '
      .+{batchId:$batch,reviewedAt:$now,reason:$reason,outcome:"administratively-closed-user-verified",nativeMutations:false,previousIssues:(reduce .records[] as $r ({};.[$r.key]=$state[0].issues[$r.key]))}' "$manifest" >"$audit.next" && mv "$audit.next" "$audit" || return 1
    jq --slurpfile rows "$rows" --arg batch "$batch" --arg reason "$reason" --arg audit "$audit" --argjson now "$START_TIME" '
      reduce $rows[] as $r (.;
        .monitor.reviewedNotices[$r.key]=$r+{reviewedAt:$now,batchId:$batch,reopenedAt:0} |
        .issues[$r.key] += {active:false,resolvedAt:$now,administrativelyClosedAt:$now,administrativeOutcome:"user-verified; original import outcome not inferred",administrativeReason:$reason,resolutionKind:"manual-dismissal",resolutionReason:$reason,manuallyDismissedAt:$now,manualDismissalReason:$reason,acknowledgedSignature:"",acknowledgedAt:0} |
        if $r.id!="" and .downloadLedger[$r.id]!=null then
          .downloadLedger[$r.id] += {manuallyDismissedAt:$now,manualDismissalReason:$reason,manualDismissalAckId:$r.ackId,manualDismissalNotifiedAt:$now,manualDismissalBatchId:$batch} else . end |
        .monitor.notification.outbox|=(. // {}|with_entries(select(.value.issueKey!=$r.key))) |
        del(.monitor.pendingResolutions[$r.key])) |
      .monitor.reviewedSettlementBatches[$batch]={reviewedAt:$now,count:($rows|length),reason:$reason,audit:$audit,notifiedAt:0,outcome:"administratively-closed-user-verified"}' "$STATE_FILE" >"$tmp" && save_state "$tmp" || return 1
    REVIEWED_SETTLEMENT_EXECUTED=true
    local -a audits=()
    mapfile -t audits < <(find "${audit%/*}" -maxdepth 1 -type f -name 'reviewed-*.json' | LC_ALL=C sort -r)
    local old
    for old in "${audits[@]:4}";do rm -f -- "$old";done
    printf 'Administratively closed %s user-verified notices. Audit: %s\nNo import, cancellation or source disposal was inferred; no native applications/media were changed.\n' "$count" "$audit"
}
queue_reviewed_settlement_events() {
    local row id count reason tmp="$TMP_DIR/state.reviewed-outcomes.json"
    # Weekly consumers use the shared resolution fields to distinguish operator
    # closure from proven native recovery. Normalize only our own closed records.
    jq '.monitor.reviewedNotices // {}|keys' "$STATE_FILE" >"$TMP_DIR/reviewed-outcome-keys.json" || return 1
    jq --slurpfile keys "$TMP_DIR/reviewed-outcome-keys.json" '
      reduce $keys[0][] as $key (.;
        if .issues[$key].active==false and (.issues[$key].administrativelyClosedAt // 0)>0 then
          .issues[$key].resolutionKind="manual-dismissal" |
          .issues[$key].resolutionReason=.issues[$key].administrativeReason |
          .issues[$key].manuallyDismissedAt=.issues[$key].administrativelyClosedAt |
          .issues[$key].manualDismissalReason=.issues[$key].administrativeReason
        else . end)' "$STATE_FILE" >"$tmp" || return 1
    if ! cmp -s "$tmp" "$STATE_FILE";then save_state "$tmp" || return 1;else rm -f -- "$tmp";fi
    while IFS= read -r row;do
      IFS=$'\t' read -r id count < <(jq -r '[.key,.value.count]|@tsv' <<<"$row")
      reason=$(jq -r .value.reason <<<"$row")
      queue_group_notification "REVIEWED:SETTLEMENT:$id" "$id" Monitor 'Reviewed historical notices closed' USER_REVIEWED_SETTLEMENT INFO 0 \
        "Finding: $count historical notices were confirmed settled by the user."$'\n'"Action taken: Closed the monitoring notices and saved exact baselines/audit evidence. No Arr/SAB/media changes or import/disposal outcomes were inferred."$'\n'"Recommended next step: No acknowledgement required. New download IDs and changed source inventories remain monitored. Reason: $reason" dismissed || return 1
    done < <(jq -c '.monitor.reviewedSettlementBatches // {}|to_entries[]|select(.value.notifiedAt==0)' "$STATE_FILE")
}

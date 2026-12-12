# shellcheck shell=bash
# Read-only deployment validation and bounded workflow scheduling. No scheduler.
monitor_settings_valid() {
    local name value
    for name in SONARR_API_KEY RADARR_API_KEY SAB_API_KEY;do
        value=${!name}
        [[ "$value" =~ ^[A-Za-z0-9_-]{16,256}$ && ! "${value,,}" =~ redact|replace|your_|example|changeme ]] || { printf '%s: private credential missing/placeholder; value withheld\n' "$name" >&2;return 1; }
    done
    for name in SONARR_URL RADARR_URL SAB_URL;do
        value=${!name}
        [[ "$value" =~ ^https?://[^[:space:]\?\#]+$ && "$value" != *'@'* ]] || { printf '%s: invalid service route; value withheld\n' "$name" >&2;return 1; }
    done
}
monitor_validate_connections() (
    monitor_settings_valid || return 1
    TMP_DIR=$(mktemp -d /tmp/media-health-connection.XXXXXX) || return 1
    trap 'rm -rf -- "$TMP_DIR"' EXIT
    STATE_DIR="$TMP_DIR/private";mkdir -p "$STATE_DIR/cache"
    local app base key root failed=0
    for app in Sonarr Radarr;do
        if [[ "$app" == Sonarr ]];then base=$SONARR_URL;key=$SONARR_API_KEY;else base=$RADARR_URL;key=$RADARR_API_KEY;fi
        if arr_contract_cached "$app" "$base" "$key" "$TMP_DIR" "$TMP_DIR/contract.json" >/dev/null 2>&1 &&
           root=$(jq -er .root "$TMP_DIR/contract.json") && api_get "$root/system/status" "$key" "$TMP_DIR/status.json" >/dev/null 2>&1 &&
           jq -e --arg app "$app" '.appName==$app and (.version|type)=="string" and (.version|length)>0' "$TMP_DIR/status.json" >/dev/null;then
            printf '%s: authenticated native API verified\n' "$app"
        else printf '%s: API verification failed; no settings or application actions changed\n' "$app" >&2;failed=1;fi
    done
    if sab_get queue "$TMP_DIR/sab.json" >/dev/null 2>&1 && validate_sab_payload queue "$TMP_DIR/sab.json" "${SAB_URL%/}/api" >/dev/null 2>&1;then
        printf 'SABnzbd: authenticated native API verified\n'
    else printf 'SABnzbd: API verification failed; no settings or application actions changed\n' >&2;failed=1;fi
    return "$failed"
)

# One history pass preserves native IDs and old display rules. Only unknown
# date formats use the existing GNU-date parser, never guessed event times.
collect_arr_history_batch() {
    local app="$1" input="$2" output="$TMP_DIR/ledger-history-$1.jsonl" row epoch
    jq -c --arg app "$app" '
      def pad2:tostring|if length<2 then "0"+. else . end;
      def epoch:if type=="number" then floor else (tonumber? // (try (sub("\\.[0-9]+Z$";"Z")|fromdateiso8601) catch 0)) end;
      .[]?|select(.eventType|IN("grabbed","downloadFolderImported","downloadFailed","downloadIgnored"))|
      (.downloadId // .data.downloadId // .data.downloadClientId // ""|tostring|ascii_downcase) as $id|select($id!="")|
      (.seriesId // .episode.seriesId // .series.id // 0) as $series|
      (.episodeId // .episode.id // 0) as $episode|(.movieId // .movie.id // 0) as $movie|
      {id:$id,app:$app,release:(.sourceTitle // "Unknown release"),
       title:(if $app=="Sonarr" then
         if (.series.title // "")!="" then .series.title+(if .episode.seasonNumber!=null and .episode.episodeNumber!=null then " - S"+(.episode.seasonNumber|pad2)+"E"+(.episode.episodeNumber|pad2)+(if (.episode.title // "")!="" then " - "+.episode.title else "" end) else "" end) else (.sourceTitle // "Unknown") end
         else if (.movie.title // "")!="" then .movie.title+(if (.movie.year // 0)>0 then " ("+(.movie.year|tostring)+")" else "" end) else (.sourceTitle // "Unknown") end end),
       kind:({grabbed:"arrGrabbed",downloadFolderImported:"arrImported",downloadFailed:"arrFailed",downloadIgnored:"arrIgnored"}[.eventType]),status:.eventType,warning:"",
       identity:(if $app=="Sonarr" and $series>0 and $episode>0 then {type:"episode",key:("episode:"+($episode|tostring)),seriesId:$series,episodeId:$episode,seasonNumber:(.episode.seasonNumber // null),episodeNumber:(.episode.episodeNumber // null),preFileKnown:false,preFileId:0}
         elif $app=="Radarr" and $movie>0 then {type:"movie",key:("movie:"+($movie|tostring)),movieId:$movie,preFileKnown:false,preFileId:0} else {} end),
       rawDate:(.date // ""),eventEpoch:((.date // "")|epoch)}' "$input" >"$output" || return 1
    : >"$output.fallback"
    while IFS= read -r row;do
        epoch=$(date_to_epoch "$(jq -r .rawDate <<<"$row")");((epoch>0)) || continue
        jq -c --argjson at "$epoch" '.eventEpoch=$at|.observedAt=$at|del(.rawDate)' <<<"$row" >>"$output.fallback" || return 1
    done < <(jq -c 'select(.eventEpoch<=0)' "$output")
    jq -c 'select(.eventEpoch>0)|.observedAt=.eventEpoch|del(.rawDate)' "$output" >>"$DOWNLOAD_LEDGER_OBSERVATIONS_FILE" || return 1
    cat "$output.fallback" >>"$DOWNLOAD_LEDGER_OBSERVATIONS_FILE" || return 1
    jq -r 'select(.kind=="arrGrabbed" and .eventEpoch>0)|.id' "$output" "$output.fallback" >>"$DOWNLOAD_LEDGER_ENROLLED_IDS_FILE" || return 1
    sort -u "$DOWNLOAD_LEDGER_ENROLLED_IDS_FILE" -o "$DOWNLOAD_LEDGER_ENROLLED_IDS_FILE"
}

monitor_ledger_pending_index() {
    # Rebuild once after fresh observations/dispositions. It is a per-run
    # shortlist only: no cached native proof authorizes a mutation/resolution.
    jq '{pending:[.downloadLedger[]?|select(.flowEnrolled==true and
      ([.arrImportedAt,.arrFailedAt,.arrIgnoredAt,.arrReconciledAt,.manuallyDismissedAt,.sabFailedAt,.historicalArchivedAt]|map(. // 0)|max)==0)],
      batchNotifications:any(.downloadDismissalBatches[]?;(.dismissedAt // 0)>(.notifiedAt // 0)),
      manualNotifications:any(.downloadLedger[]?;(.manuallyDismissedAt // 0)>(.manualDismissalNotifiedAt // 0))}' "$STATE_FILE" >"$TMP_DIR/ledger-pending-index.json"
}
monitor_filesystem_budget() {
    local remaining="$1" available elapsed count="$SAB_FILESYSTEM_BATCH_ITEMS" seconds="$SAB_FILESYSTEM_BATCH_SECONDS"
    elapsed=$(( $(date +%s)-START_TIME ))
    available=$((MONITOR_RUNTIME_BUDGET_SECONDS-MONITOR_RUNTIME_RESERVE_SECONDS-elapsed))
    # Existing baseline always remains the explicit minimum/cap fallback. Grow
    # only with healthy collection and measured spare runtime; no parallel I/O.
    if [[ "$SONARR_QUEUE_OK" == true && "$RADARR_QUEUE_OK" == true && "$SAB_HISTORY_OK" == true && "$SAB_QUEUE_OK" == true ]] && ((available>=90 && remaining>count));then
        if [[ "${MD_ADMISSION_ACTIVE:-false}" == true ]];then
            md_budget "$available" media_health_monitor || return 1
            ((MD_WORK_SECONDS>=90 && MD_WORK_FACTOR<=1)) || { SAB_FILESYSTEM_SLICE_ITEMS=$count;SAB_FILESYSTEM_SLICE_SECONDS=$seconds;return 0; }
        fi
        count=$((count*3));((count<=SAB_FILESYSTEM_MAX_BATCH_ITEMS)) || count=$SAB_FILESYSTEM_MAX_BATCH_ITEMS
        seconds=$((seconds*2));((seconds<=SAB_FILESYSTEM_MAX_BATCH_SECONDS)) || seconds=$SAB_FILESYSTEM_MAX_BATCH_SECONDS
    fi
    ((seconds<=available)) || seconds=$available
    ((seconds>=1)) || seconds=1
    ((count>=1)) || count=1
    SAB_FILESYSTEM_SLICE_ITEMS=$count;SAB_FILESYSTEM_SLICE_SECONDS=$seconds
}

# An authentication warning is closed only when its native timestamp falls
# inside a recorded failed-SAB-auth incident and two later authenticated scans
# pass. A repeated/new native warning reopens; other clients remain protected.
monitor_sab_auth_recovered() {
    local text="$1" at="$2"
    [[ "$SAB_API_OK" == true && "$SAB_WARNINGS_OK" == true && "$at" =~ ^[1-9][0-9]*$ ]] || return 1
    [[ "$text" == 'API key incorrect,'* && "$text" == *'[curl/'* ]] || return 1
    # Require the actual local endpoint as well as time correlation. A foreign
    # client's wrong key must never be dismissed by this monitor's healthy API.
    local host;host=$(ip -o addr show scope global 2>/dev/null|awk '{split($4,a,"/");print a[1]}' || true)
    [[ -n "$host" ]] || return 1
    local address matched=false
    for address in $host;do
        if [[ "$text" == *"[::ffff:$address]:"* || "$text" == *"[$address]:"* || "$text" == *" $address:"* ]];then matched=true;fi
    done
    [[ "$matched" == true ]] || return 1
    jq -e --argjson at "$at" --argjson now "$START_TIME" '
      .monitor.sabAuthRecovery as $r|$r.healthyScans>=2 and $r.failedFrom>0 and $r.failedUntil>=$r.failedFrom and
      $at>=$r.failedFrom-5 and $at<=$r.failedUntil+60 and $r.healthyAt>$at and $r.healthyAt<=$now' "$STATE_FILE" >/dev/null
}
monitor_record_sab_auth() {
    local next="$TMP_DIR/sab-auth-recovery.json"
    jq --argjson now "$START_TIME" --argjson ok "$SAB_API_OK" '
      (.issues["SABnzbd:service-api"] // {}) as $i|
      .monitor.sabAuthRecovery //= {}|
      if $ok then
        if $i.classification=="SERVICE_API_AUTHENTICATION" and ($i.firstSeen // 0)>0 and ($i.lastSeen // 0)>0 then
          ([.monitor.recentRuns[]?|select(.startedAt<=$i.firstSeen and .completedAt>=$i.firstSeen and .completedAt-.startedAt<=600)|.startedAt]|min // $i.firstSeen) as $from|
          .monitor.sabAuthRecovery.failedFrom=(if .monitor.sabAuthRecovery.failedUntil==$i.lastSeen then [.monitor.sabAuthRecovery.failedFrom // $from,$from]|min else $from end)|.monitor.sabAuthRecovery.failedUntil=$i.lastSeen
        else . end|
        .monitor.sabAuthRecovery.healthyScans=([((.monitor.sabAuthRecovery.healthyScans // 0)+1),2]|min)|.monitor.sabAuthRecovery.healthyAt=$now
      else
        .monitor.sabAuthRecovery.healthyScans=0|
        if $i.active==true and $i.classification=="SERVICE_API_AUTHENTICATION" and ($i.firstSeen // 0)>0 then
          .monitor.sabAuthRecovery.failedFrom=(if .monitor.sabAuthRecovery.incidentFirstSeen==$i.firstSeen then [.monitor.sabAuthRecovery.failedFrom // $now,$now]|min else $now end)|
          .monitor.sabAuthRecovery.failedUntil=([$now,$i.lastSeen // 0]|max)|
          .monitor.sabAuthRecovery.incidentFirstSeen=$i.firstSeen
        else . end
      end' "$STATE_FILE" >"$next" && save_state "$next"
}

# Aggregate recurring exact native parent conflicts. Detection never changes
# matching rules, tags, native series IDs or download payloads.
monitor_identity_collisions() {
    local rows="$TMP_DIR/identity-collisions.json" row key detail message
    jq --argjson now "$START_TIME" '[.downloadLedger[]?|select(.app=="Sonarr" and .flowEnrolled==true and .lastSeen>=$now-7*86400 and ([.arrImportedAt,.arrFailedAt,.arrIgnoredAt,.arrReconciledAt,.manuallyDismissedAt,.sabFailedAt,.historicalArchivedAt]|map(. // 0)|max)==0)|
      [.targets[]?|select(.type=="episode" and .seriesId>0)|.seriesId]|unique|select(length>1)]|
      group_by(.)|map(select(length>=2)|{parents:.[0],attempts:length})' "$STATE_FILE" >"$rows" || return 1
    while IFS= read -r row;do
        key=$(jq -r '.parents|map(tostring)|join("-")' <<<"$row")
        detail=$(jq -r '"Finding: "+(.attempts|tostring)+" download attempts contain conflicting native Sonarr series IDs "+(.parents|map(tostring)|join(", "))+". Action taken: conflicting downloads remain protected; ordinary exact-identity recovery continues. Recommended next step: review the native release matching for these series and consider a scoped release restriction. No title-only reassociation or automatic restriction was applied."' <<<"$row")
        message=$(jq -r '(.attempts|tostring)+" unresolved downloads have conflicting native series IDs "+(.parents|map(tostring)|join(", "))' <<<"$row")
        record_normalized_issue "Monitor:series-collision:$key" Monitor 'Recurring series identity mismatch' ARR_RECURRING_IDENTITY_CONFLICT WARNING review "$message" 0 "$detail" 2 0 0
    done < <(jq -c '.[]' "$rows")
}

monitor_ledger_step() {
    local name="$1" start end rc=0;shift
    start=$(date +%s%N)
    "$@" || rc=$?
    end=$(date +%s%N)
    jq -nc --arg name "$name" --argjson ms "$(((end-start)/1000000))" --argjson rc "$rc" '{name:$name,milliseconds:$ms,exit:$rc}' >>"$TMP_DIR/ledger-step-timings.jsonl" || return 1
    return "$rc"
}
monitor_ledger_timing_checkpoint() {
    local next="$TMP_DIR/ledger-timings-state.json"
    jq --slurpfile steps "$TMP_DIR/ledger-step-timings.jsonl" --argjson now "$START_TIME" '.monitor.workProgress.ledgerTimings={observedAt:$now,steps:$steps,scope:"Measured wall time; includes native reads and local state work. No inferred per-request or media I/O timing."}' "$STATE_FILE" >"$next" && save_state "$next"
}

# Application-scoped gates. Shared SAB evidence and uncertain writes remain
# mandatory; an unrelated Arr outage cannot authorize or veto a different app.
automation_api_ready() {
    local app="${1:-any}" purpose="${2:-read}" api queue health file
    [[ "$SAB_API_OK" == true && "$SAB_HISTORY_OK" == true && "$SAB_QUEUE_OK" == true ]] || return 1
    if [[ "$app" == any ]];then automation_api_ready Sonarr "$purpose" || automation_api_ready Radarr "$purpose";return;fi
    if [[ "$app" == all ]];then automation_api_ready Sonarr "$purpose" && automation_api_ready Radarr "$purpose";return;fi
    case "$app" in
      Sonarr) api=$SONARR_API_OK;queue=$SONARR_QUEUE_OK;health=$SONARR_HEALTH_OK;file=$SONARR_HEALTH;;
      Radarr) api=$RADARR_API_OK;queue=$RADARR_QUEUE_OK;health=$RADARR_HEALTH_OK;file=$RADARR_HEALTH;;*) return 1;;esac
    [[ "$api" == true && "$queue" == true && "$health" == true && -s "$file" ]] || return 1
    # Read-only reconciliation never changes profiles or bypasses native health.
    [[ "$purpose" != read ]] || return 0
    jq -e --arg purpose "$purpose" 'type=="array" and all(.[];
      ((.type // ""|ascii_downcase) as $t |
       (if (.source|type)=="string" then .source elif (.source|type)=="object" then (.source.name // "") else "" end) as $source |
       if $t=="error" then false elif $t=="warning" then
         ($source|test("^(UpdateCheck|UpdateMechanismCheck|ReleaseBranchCheck|BranchCheck)$")) or
         ($purpose=="import" and ($source|test("^(IndexerStatusCheck|IndexerLongTermStatusCheck|IndexerRssCheck|IndexerSearchCheck)$")))
       else $t=="ok" or $t=="notice" end))' "$file" >/dev/null
}

automation_app_controls_ready() {
    local app="$1" purpose="${2:-search}"
    automation_api_ready "$app" "$purpose" || return 1
    [[ -f "${AUTOMATION_STATE_FILE:-}" ]] && automation_document_valid "$AUTOMATION_STATE_FILE" actions || return 1
    jq -e --arg app "$app" --argjson now "$START_TIME" '
      .profiles[$app] as $p|$p!=null and ($p.checkedAt // 0)>0 and $p.checkedAt<=$now and $now-$p.checkedAt<=5400 and
      $p.holdUntil<=$now and ($p.issues|length)==0 and all(.actions[];.status!="intent")' "$AUTOMATION_STATE_FILE" >/dev/null
}

automation_prepare() {
    AUTOMATION_STATE_FILE="$STATE_DIR/state/automation-actions.json"
    AUTOMATION_CONTROLS_OK=false
    if [[ ! -e "$AUTOMATION_STATE_FILE" ]];then
      printf '{"version":1,"actions":{},"observations":{},"profiles":{},"events":{},"missing":{}}\n' >"$TMP_DIR/automation-initial.json"
      automation_publish_document "$TMP_DIR/automation-initial.json" "$AUTOMATION_STATE_FILE" actions || return 1
    fi
    if ! automation_document_valid "$AUTOMATION_STATE_FILE" actions;then
      record_normalized_issue Monitor:automation-state Monitor 'Automation journal invalid' ARR_AUTOMATION_STATE ERROR invalid \
        'New automated actions stopped; journal preserved' 0 'Restore or inspect automation-actions.json before allowing new actions; monitoring continues.'
      return 1
    fi
    automation_state_update '.observations |= with_entries(select(.value.lastAt>=$cutoff)) |
      .events |= with_entries(select(.value.at>=$retention)) |
      .actions |= with_entries(select(.value.status=="intent" or .value.status=="failed" or .value.startedAt>=$retention))' \
      --argjson cutoff "$((START_TIME-86400))" --argjson retention "$((START_TIME-365*86400))" || return 1
    local app
    for app in Sonarr Radarr;do
      automation_api_ready "$app" read || continue
      if ! automation_profile_audit "$app";then
        automation_state_update '.profiles[$app].checkedAt=0' --arg app "$app" || return 1
        record_normalized_issue "Monitor:profile-audit:$app" Monitor "$app profile audit unavailable" ARR_PROFILE_AUDIT WARNING unavailable \
          'Current profile/custom-format catalog could not be validated' 0 "New $app actions wait for successful profile verification; other verified applications remain eligible. No profile or download changed."
        continue
      fi
      if automation_app_controls_ready "$app" import;then AUTOMATION_CONTROLS_OK=true;fi
    done
}

# Reconcile stale presentation notes from durable outcomes, not elapsed time.
# Archived notes retain why they ended and never claim an import that lacks proof.
automation_settle_recovery_notes() {
    local tmp="$TMP_DIR/recovery-notes.json"
    jq --slurpfile a "$AUTOMATION_STATE_FILE" --argjson now "$START_TIME" '
      . as $s | .monitor.missedImports|=(. // {}|with_entries(.key as $id |
        if .value.status=="completed" or .value.status=="archived" then . else
          ([$a[0].actions[]|select(.downloadId==$id and .outcome=="import_verified")]|sort_by(.verifiedAt)|last) as $proof |
          $s.downloadLedger[$id] as $d |
          if $proof!=null then .value += {pending:false,status:"completed",reasonCode:"import_verified",reason:"Exact-target import verified; prior retry/wait note completed",settledAt:$now,actionId:$proof.key}
          elif $d!=null and ([ $d.arrImportedAt,$d.arrIgnoredAt,$d.arrFailedAt,$d.arrReconciledAt,$d.manuallyDismissedAt,$d.historicalArchivedAt ]|map(. // 0)|max)>0 then
            .value += {pending:false,status:"archived",reasonCode:"workflow_closed",reason:"Underlying workflow closed; this archived assessment does not independently prove import",settledAt:$now}
          elif $d==null then .value += {pending:false,status:"archived",reasonCode:"ledger_absent",reason:"Underlying ledger record retired; old assessment archived without inferring recovery",settledAt:$now}
          else . end end))' "$STATE_FILE" >"$tmp" && save_state "$tmp"
}

# Quality policy may change after a real import. Record it separately; it cannot
# negate native exact-file import proof or authorize replacement/deletion.
automation_record_import_quality() {
    local id="$1" root="$2" key="$3" owner="$4" media="$5" profile="$TMP_DIR/followup-quality.json" pid status=unverified
    pid=$(jq -r '.qualityProfileId // 0' "$owner")
    if [[ "$pid" =~ ^[1-9][0-9]*$ ]] && api_get "$root/qualityprofile/$pid" "$key" "$profile";then
      status=$(jq -nr --slurpfile p "$profile" --slurpfile m "$media" '
        $p[0] as $p|$m[0] as $m|
        if ($m.customFormatScore|type)!="number" or ($p.minFormatScore|type)!="number" then "unverified"
        elif $m.customFormatScore<$p.minFormatScore then "below_current_minimum"
        elif ([$p.items[]?|select(.allowed==true)|.quality.id,.items[]?.quality.id]|index($m.quality.quality.id))==null then "quality_not_currently_allowed"
        else "meets_current_profile" end') || status=unverified
    fi
    automation_state_update '.actions[$id].qualityCompliance={status:$status,checkedAt:$now,scope:"Current profile assessment is independent of proven import; no replacement authority"}' \
      --arg id "$id" --arg status "$status" --argjson now "$START_TIME"
}

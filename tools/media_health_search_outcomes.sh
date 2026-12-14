# shellcheck shell=bash
# Search command completion and acquisition/import proof are separate outcomes.
# A native availability flag can mean "announced". Only dated home releases
# authorize movie searches; episodes retain the existing 24-hour air-date grace.
automation_release_eligible() {
    local kind="$1" object="$2" value epoch eligible=0
    if [[ "$kind" == episode ]];then
        value=$(jq -r '.airDateUtc // ""' "$object") || return 1
        epoch=$(date_to_epoch "$value")
        ((epoch>0 && START_TIME-epoch>=86400))
        return
    fi
    jq -e '.isAvailable==true' "$object" >/dev/null || return 1
    while IFS= read -r value;do
        # Reject unknown/malformed dates rather than guessing from added/year,
        # announced status, cinema dates or the generic releaseDate field.
        [[ "$value" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]] || continue
        epoch=$(date_to_epoch "$value")
        if ((epoch>0 && epoch<=START_TIME));then eligible=1;fi
    done < <(jq -r '[.digitalRelease,.physicalRelease][] | select(type=="string")' "$object")
    ((eligible==1))
}

# Bounded read-only follow-up, oldest checked first. A release hold supplies no
# import, cancellation or deletion proof and never rewrites native command history.
automation_refresh_release_holds() {
    automation_api_ready Radarr read || return 0
    local row id target root key state object="$TMP_DIR/search-release-target.json"
    while IFS= read -r row;do
        runtime_budget_allows_optional_phase search-release-followup || break
        id=$(jq -r .key <<<"$row");target=$(jq -r .value.targetId <<<"$row")
        IFS=$'\t' read -r root key < <(arr_reconciliation_connection Radarr)
        if ! api_get "$root/movie/$target" "$key" "$object" || ! jq -e --argjson id "$target" '.id==$id and (.hasFile|type)=="boolean"' "$object" >/dev/null;then
            # Failed refresh is uncertainty: preserve the previous assessment,
            # rotate the cursor, and let the existing API fault reporting own it.
            automation_state_update '.actions[$id].releaseCheckedAt=$now' --arg id "$id" --argjson now "$START_TIME" || return 1
            continue
        fi
        state=awaiting_release
        if jq -e '.hasFile==true' "$object" >/dev/null;then state=file_followup
        elif automation_release_eligible movie "$object";then state=released;fi
        automation_state_update '.actions[$id].releaseCheckedAt=$now | .actions[$id].releaseEligibility=$state |
          .actions[$id].releaseEvidence=$movie[0] |
          if $state=="awaiting_release" then .actions[$id].acquisitionState="awaiting_release" else . end' \
          --arg id "$id" --arg state "$state" --argjson now "$START_TIME" \
          --slurpfile movie <(jq '{id,tmdbId,status,isAvailable,minimumAvailability,digitalRelease,physicalRelease,hasFile}' "$object") || return 1
    done < <(jq -c --argjson now "$START_TIME" '[.actions|to_entries[]|select(.value.app=="Radarr" and .value.kind=="missing-search" and .value.status=="completed" and .value.outcome!="import_verified" and
      ($now-.value.startedAt<30*86400 or .value.releaseEligibility=="awaiting_release") and $now-(.value.releaseCheckedAt // 0)>=21600)]|sort_by(.value.releaseCheckedAt // 0)|.[:4][]' "$AUTOMATION_STATE_FILE")
}

# Retire only obsolete undelivered acquisition-progress notices for proven release
# waits. Keep command failures, verified imports and all unrelated notices.
automation_quiet_release_waits() {
    local tmp
    jq -e 'any(.actions[];.app=="Radarr" and .kind=="missing-search" and .status=="completed" and .outcome!="import_verified" and .releaseEligibility=="awaiting_release" and .acquisitionState=="awaiting_release")' "$AUTOMATION_STATE_FILE" >/dev/null || return 0
    tmp=$(mktemp "${STATE_FILE%/*}/.release-waits.XXXXXX") || return 1
    if ! jq --slurpfile a "$AUTOMATION_STATE_FILE" '
      [$a[0].actions|to_entries[]|select(.value.app=="Radarr" and .value.kind=="missing-search" and .value.status=="completed" and .value.outcome!="import_verified" and .value.releaseEligibility=="awaiting_release" and .value.acquisitionState=="awaiting_release")|"AUTO:EVENT:"+.key] as $keys |
      if (.monitor.notification.outbox|type)=="object" then .monitor.notification.outbox|=with_entries(select(.value as $v | ($v.classification!="ARR_AUTOMATION" or $v.event!="progress" or ($keys|index($v.issueKey))==null))) else . end' "$STATE_FILE" >"$tmp" || ! validate_state_schema "$tmp";then rm -f "$tmp";return 1;fi
    if cmp -s "$tmp" "$STATE_FILE";then rm -f "$tmp";else chmod --reference="$STATE_FILE" "$tmp" && mv "$tmp" "$STATE_FILE";fi
}

automation_report_signature_jq() {
    cat <<'ACTION_SIGNATURE_JQ'
def auto_signature:
  "action:submitted:"+(.outcome // "pending")+
  (if .kind=="missing-search" then ":"+(.acquisitionState // "unassessed") else "" end);
ACTION_SIGNATURE_JQ
}
automation_refresh_search_outcomes() {
    local index="${MEDIA_QUEUE_INDEX:-$TMP_DIR/native-queue-index.json}"
    [[ -s "$index" ]] || return 0
    automation_state_update '
      .actions|=with_entries(
        if .value.kind!="missing-search" then . else
          .value as $a |
          ($a.app+":"+($a.parentId|tostring)+":"+($a.targetId|tostring)) as $key |
          ([($i[0].targets[$key][]?|.downloadId)|select(length>0)]|unique) as $owners |
          (if $a.outcome=="import_verified" then "import_verified"
           elif $a.status=="intent" then "command_unverified"
           elif $a.status=="failed" then "command_failed"
           elif $a.status!="completed" then "command_running"
           elif ($a.proofRuns // 0)>0 then "verifying_import"
           elif ($owners|length)>0 then "download_tracked"
           elif $a.releaseEligibility=="awaiting_release" then "awaiting_release"
           elif $now-$a.startedAt>=30*86400 then "observation_ended_unverified"
           else "search_completed_waiting_acquisition" end) as $stage |
          if $a.acquisitionState==$stage and ($a.acquisitionDownloadIds // [])==$owners then . else
            .value.acquisitionState=$stage|.value.acquisitionDownloadIds=$owners|.value.acquisitionCheckedAt=$now
          end
        end)' --slurpfile i "$index" --argjson now "$START_TIME"
}
automation_search_detail() {
    local file="$1"
    jq -r '
      (.acquisitionState // (if .status=="completed" then "search_completed_waiting_acquisition" else "command_running" end)) as $stage |
      "Acquisition status: "+(if $stage=="import_verified" then "Import verified" elif $stage=="verifying_import" then "File confirmation pending"
        elif $stage=="download_tracked" then "Download tracked" elif $stage=="observation_ended_unverified" then "Follow-up ended; import unverified"
        else "Search completed; acquisition pending" end)+"\nFinding: "+
      (if .outcome=="import_verified" then "Exact-target import verified on two scans."
       elif $stage=="verifying_import" then "A matching file record is present; the second import confirmation is pending."
       elif $stage=="download_tracked" then "The search command completed and a native download now covers the exact target."
       elif $stage=="observation_ended_unverified" then "Search completed; 30-day command follow-up ended without a verified import."
       else "The native search completed; no matching download or verified import has been observed yet." end)+
      "\nAction taken: "+(if .outcome=="import_verified" then "Recorded the verified file outcome; no search replay or library deletion."
        else "Submitted the bounded exact-target search and verified native command completion. Existing media, monitoring and profiles were preserved; no forced import or library deletion." end)+
      "\nRecommended next step: "+(if .outcome=="import_verified" then "No further action for this verified outcome."
        elif $stage=="download_tracked" then "Allow the tracked Arr/SAB job to complete. Its own import/policy faults remain monitored."
        elif $stage=="verifying_import" then "Automatic exact-file verification continues; no manual acknowledgement is required."
        else "Arr retains acquisition ownership. The scheduled missing-media policy rechecks eligibility; command completion alone does not prove a download or import." end)' "$file"
}

# shellcheck shell=bash
# Search command completion and acquisition/import proof are separate outcomes.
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

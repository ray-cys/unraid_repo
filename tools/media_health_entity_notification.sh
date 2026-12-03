# Presentation only: exact identity groups, latest issue outcome and independent
# delivery records. A cleared warning is never promoted to a verified import.
monitor_notice_jq() {
    cat <<'MONITOR_NOTICE_JQ'
def mh_final:
  to_entries | map(.value+{_order:.key}) |
  group_by(.issueKey // .signature // ("record:"+ (._order|tostring))) |
  map(sort_by([(.queuedAt // 0),._order])|last);
def mh_status:
  if (.event // "new")|IN("resolved","completed","reconciled","dismissed","batch-dismissed") then "outcome"
  elif .event=="weekly" then "report"
  elif .severity=="ERROR" then "review"
  elif (.severity=="WARNING" and ((.automation.reason // ""|test("Eligible|Verified candidate|window|budget|grace|stable observations";"i"))|not)) then "review"
  elif .classification=="CF_REJECT_RENAME_CONFLICT" then "review"
  elif .classification=="CF_REJECT" and (.detail // ""|test("AfterRename:.*Existing:.*BeforeRename:")) then "review"
  else "pending" end;
def mh_priority:
  mh_final | if any(.[];mh_status=="review" and .severity=="ERROR") then 0
  elif any(.[];mh_status=="review") then 1 elif any(.[];mh_status=="pending") then 2 else 3 end;
MONITOR_NOTICE_JQ
}
monitor_entity_groups() {
    local input="$1"
    jq -sc --slurpfile state "$STATE_FILE" "$(monitor_notice_jq)"'
      map(. as $r |
        ([try (.detail|capture("Download ID: (?<id>[A-Za-z0-9-]+)").id|ascii_downcase) catch ""]|first // "") as $detailId |
        (if $detailId!="" then $detailId elif (.issueKey // ""|test("^(Sonarr|Radarr):[a-z0-9-]+$";"i")) then (.issueKey|split(":")[1]|ascii_downcase)
         elif (.issueKey // ""|test("^(FLOW:(DOWNLOAD|RECONCILIATION):|PACK:(ACTION|REVIEW):|POLICY:(ACTION|WAITING):)")) then (.issueKey|split(":")|last|ascii_downcase) else "" end) as $id |
        ($state[0].downloadLedger[$id] // {}) as $ledger |
        ([$ledger.targets[]?.seriesId|select(type=="number" and .>0)]|unique) as $series |
        ([$ledger.targets[]?|.movieId // (if .type=="movie" then .id else null end)|select(type=="number" and .>0)]|unique) as $movies |
        (if ($series|length)==1 then "Sonarr" elif ($movies|length)==1 then "Radarr" else (.source // "Monitor") end) as $app |
        (if $app=="Sonarr" then (.title // ""|sub(" - [Ss][0-9]+[Ee][0-9]+.*$";"")) else (.title // "Unidentified item") end) as $label |
        ([try (.title|capture("(?<scope>[Ss][0-9]+[Ee][0-9]+(?:[Ee-][0-9]+)*)").scope) catch ""]|first // "") as $scope |
        .+{media:{app:$app,label:$label,scope:$scope,downloadId:$id,
          key:(if .event=="weekly" then "weekly:"+(.issueKey // .signature // "")
            elif ($series|length)==1 then "sonarr:series:"+($series[0]|tostring)
            elif ($movies|length)==1 then "radarr:movie:"+($movies[0]|tostring)
            elif $id!="" then "download:"+$app+":"+$id
            else "issue:"+(.issueKey // .signature // ($r|tojson)) end)}}) |
      group_by(.media.key)|sort_by([mh_priority,.[0].media.key])|.[]|. as $group|
      ([$group[]|select(.source==.media.app and (.media.app!="Sonarr" or (.title // ""|test(" - [Ss][0-9]+[Ee]"))))|.media.label]|first // $group[0].media.label) as $label|map(.media.label=$label)
    ' "$input"
}
monitor_entity_text() {
    local group="$1" row text rendered="$TMP_DIR/entity-rendered.jsonl"
    if jq -e 'length==1 and .[0].event=="weekly"' <<<"$group" >/dev/null;then
      notification_record_text "$(jq -c '.[0]' <<<"$group")";return $?
    fi
    : >"$rendered"
    # Render the latest transition only; all originals still receive independent
    # ACKs after this page is accepted. Older blocked stages cannot inflate counts.
    while IFS= read -r row;do
      text=$(notification_record_text "$row") || return 1
      jq -nc --argjson r "$row" --arg text "$text" "$(monitor_notice_jq)"'
        def line($prefix): [$text|split("\n")[]|select(startswith($prefix))|ltrimstr($prefix)]|first // "";
        ($r.event // "new") as $event | ($r|mh_status) as $status |
        {status:$status,app:$r.media.app,label:$r.media.label,scope:$r.media.scope,reference:($r.ackId // ""),
         outcome:(if $r.classification=="DOWNLOAD_FLOW_RECONCILED_FILE" and $event=="reconciled" then "Library file record verified in Arr"
           elif $r.classification=="DOWNLOAD_FLOW_RECONCILED_TARGET_SATISFIED" and $event=="reconciled" then "Library target satisfied"
           elif ($event|IN("dismissed","batch-dismissed")) then "Reporting dismissed; recovery unverified"
           elif $event=="resolved" and ($r.classification // ""|test("API_UNAVAILABLE|API_UNREACHABLE|SERVICE_")) then "Service condition cleared"
           elif $event=="resolved" and ($r.detail // ""|contains("Guarded quarantine and source removal verified")) then "Download quarantine verified"
           elif $event=="resolved" then "Warning cleared; import unverified"
           elif $event=="completed" then "Workflow completed"
           elif $event=="reconciled" then "Monitoring issue reconciled"
           elif ($r.classification // ""|test("^(ARR_DOWNLOAD_FAILED_HISTORY|SAB_DOWNLOAD_FAILED_.*|SAB_ERROR|SAB_WARNING)$")) then "Recorded application event"
           elif $status=="review" then "Needs attention"
           elif ($r.automation.reason // "")!="" then "Awaiting automatic handling"
           elif ($r.classification // ""|startswith("CF_REJECT")) then "Awaiting guarded policy evaluation"
           elif $event=="progress" then "Automatic handling in progress"
           else "Monitoring continues" end),
         finding:(if $event=="resolved" and line("  Finding: ")=="Condition is no longer present" then
             (if $r.classification=="TBA_METADATA" then "Episode-title/TBA hold cleared; import is not inferred." else "Previously reported condition is no longer present; no import or file disposal is inferred." end)
           else line("  Finding: ") end),
         action:(line("  Action taken: ")|if test("No corrective action is recorded|Outcome recorded from the evidence above|No additional corrective action is asserted") then "" else sub("^Action taken: |^Action: ";"") end),
         evidence:line("  Evidence: "),automatic:line("  Automatic handling: "),next:line("  Recommended next step: ")}' >>"$rendered" || return 1
    done < <(jq -c "$(monitor_notice_jq) mh_final | sort_by([if mh_status==\"review\" then 0 elif mh_status==\"pending\" then 1 else 2 end,.media.scope])|.[]" <<<"$group")
    jq -sr '
      "- ["+.[0].app+"] "+.[0].label+
      (map("\n  "+(if .scope!="" then .scope+" — " else "" end)+.outcome+
        "\n  Finding: "+.finding+
        (if .evidence!="" then "\n  Evidence: "+.evidence else "" end)+
        (if .action!="" then "\n  Action: "+.action else "" end)+
        (if .status=="review" then "\n  Recommended next step: "+.next+(if .reference!="" then "\n  Reference: "+.reference else "" end)
         elif .status=="pending" then "\n  Pending: "+(if .automatic!="" then .automatic elif .next|startswith("Review the stated finding;") then "The next scan reevaluates this finding; no corrective change is verified yet." else .next end) else "" end))|join("\n"))' "$rendered"
}

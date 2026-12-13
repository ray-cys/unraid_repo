# Presentation only. Delivery, severity, journals and automation remain producer-owned.
media_ops_notify() {
    local -a media_args=("$@")
    local i media_index=-1 media_importance=normal media_summary='' media_message='' media_rendered
    for ((i=0;i<${#media_args[@]};i++));do
      case "${media_args[$i]}" in
        -i) media_importance="${media_args[$((i+1))]:-normal}";;
        -d) media_summary="${media_args[$((i+1))]:-}";;
        -m) media_index=$((i+1));media_message="${media_args[$media_index]:-}";;
      esac
    done
    # Modern issue pages and intentionally complete weekly chunks already have
    # their own semantic renderer. Never truncate or reinterpret those bodies.
    if [[ "$media_message" != *'Finding:'* || "$media_message" != *'Recommended next step:'* ]] &&
       [[ "$media_message" != *$'\n  Findings:'* || "$media_message" != *$'\n  Next step:'* ]] &&
       [[ "$media_message" != 'MEDIA CLEANUP REPORT'* && "$media_message" != 'MEDIA INTEGRITY REPORT'* && "$media_message" != 'Updates in this email:'* && "$media_message" != 'MEDIA STACK WEEKLY REVIEW'* ]];then
      media_rendered=$(jq -nr --arg profile "${OPS_SCRIPT_ID:-media}" --arg importance "$media_importance" --arg summary "$media_summary" --arg raw "$media_message" '
        def short($n): if length>$n then .[0:$n]+"…" else . end;
        ($raw|split("\n")|map(select(length>0))) as $lines |
        ($lines|map(select(test("^(Action:|Recovery:|No .* (started|performed|changed)|.* (preserved|retained|restored|skipped|not attempted))";"i")))|.[0:3]|join(" ")) as $actions |
        "Finding: "+($summary|short(220))+"\n"+($raw|short(1000))+
        "\nAction taken: "+(if $actions!="" then ($actions|short(500)) else "No additional corrective action is asserted by this notice." end)+
        "\nRecommended next step: "+(if $importance=="normal" then "No intervention indicated unless a pending condition is listed above."
          elif $profile=="media_cleanup" then "Review the stated blocker; the next daily run retries eligible work."
          elif $profile=="media_integrity_audit" then "Review the verifier/storage evidence; an unverified check alone does not authorize replacement."
          elif $profile=="media_plex_dbrepair" then "Review the database result and final Plex/container state before another maintenance attempt."
          else "Review the affected application or workflow and its stated blocker." end)') || media_rendered="$media_message"
      if ((media_index>=0));then media_args[$media_index]="$media_rendered";else media_args+=(-m "$media_rendered");fi
    fi
    usr_ops_notify "${media_args[@]}"
}

# A central cleanup event remains an exact independent journal/delivery record.
# This renderer does not merge identities or infer that deferred work succeeded.
# Rendering is read-only. Each source ID and complete message remains an
# independent delivery record; exact entities or one producer event group share
# a heading. Native message chunks are reassembled before selecting action lines.
mc_cleanup_report_jq() {
    cat <<'CLEANUP_REPORT_JQ'
def stable_unique: reduce .[] as $v ([]; if index($v)==null then .+[$v] else . end);
def compact_lines:
  split("\n") | map(gsub("^\\s+|\\s+$";"")) |
  map(select(length>0 and (test("^(SABnzbd Cleanup v|Working folders:|Protected/skipped:|Purge backlog:|Index:|Current index:|Full receipt:|Full report:|Media path:|Removed empty directory with rmdir:|Largest purged files:|Showing |Run:|State:|Log:|202[0-9][- /])";"i")|not))) |
  map(if test("^- Quarantined ") then
        sub(": /.*$"; " — moved to download quarantine")
      elif test("^- Purged ") then empty
      elif test("^- .* /mnt/") then sub(" /mnt/.*$";" (details retained in receipt)")
      elif test("^/mnt/| -> /mnt/|^Recovered interrupted actions: 0|^- Purged |^Exceptions and preserved items:$") then empty
      elif test("^Completed downloads:.*quarantined 0 payload|^Quarantine purge:.*purged 0 payload|^Backup cleanup:.*removed 0 NZB.*0 application") then empty
      elif test("^- (movies|series)/.* - ") then "Purged metadata from: "+(capture("^- (?<folder>(?:movies|series)/.*)/[^/]+ - ").folder)
      elif test("^Backup cleanup:") then sub("^Backup cleanup: [A-Z_]+; removed ";"Expired backup files deleted: ")
      elif test("^Completed downloads:") then sub("^Completed downloads: [A-Z_]+; quarantined ";"Downloaded copies moved to SAB quarantine: ")
      elif test("^Quarantine purge:") then sub("^Quarantine purge: [A-Z_]+; purged ";"Permanently deleted from SAB quarantine: ") | sub(" Recovered interrupted actions: 0[.]?$";"")
      else (if length>700 then .[0:700]+"… (full diagnostics retained)" else . end) end) | stable_unique;
def lifecycle_event: .presentation.workflow as $w | ["tags","retirement-start","retirement"]|index($w)!=null;
def final_lifecycle:
  [.[]|select(lifecycle_event)] | sort_by([.epoch // 0,
    (if .presentation.workflow=="retirement" then 3 elif .presentation.workflow=="retirement-start" then 2 else 1 end),.sourceOffset // 0]) | last;
def report_group:
  . as $g | $g[0] as $e | final_lifecycle as $final |
  (any(.[];.importance=="alert" or .importance=="warning")) as $attention |
  (sort_by(.sourceOffset) | map(.originalMessage) | join("")) as $raw |
  (any(.[];.presentation.schema==1)) as $structured |
  (if $structured then
      ([.[]|select(.presentation.schema==1 and (lifecycle_event|not))|.presentation|.action,
         (if .outcome=="partial" and .nextStep!="None." then .nextStep else empty end),
         (if .workflow==null then .disposition.text else empty end)] +
       (if $final!=null then [$final.presentation as $p |
          "Stage: "+($p.finalStage // (if $p.workflow=="retirement-start" then "Seven-day retirement hold active" elif $p.workflow=="retirement" then $p.finding else "Lifecycle tags reconciled" end)),
          "Action: "+$p.action,
          (if ($p.nextStep // "None.")!="None." then "Next: "+$p.nextStep else empty end)] else [] end))
    else ($raw|compact_lines) end | map(select(type=="string" and length>0)) | stable_unique) as $actions |
  (if $structured then ($e.entityRow.label|sub("^\\[[^]]+\\] ";"")|sub(" — (cleanup|retirement) (completed|partial|cancelled)$";"")) elif $e.module=="sab" then "SAB download copies and expired backups" else $e.subject end) as $label |
  "- ["+($e.entityRow.app // $e.module)+"] "+$label+
  (if $attention then " — NEEDS ATTENTION" elif $final.presentation.outcome=="pending" or $final.presentation.outcome=="partial" then " — pending" else "" end)+
  "\n  "+(if $e.module=="sab" and $attention then
      ($actions|map(select(test("WARNING|ERROR")))) as $held |
      ($actions|map(select(test("WARNING|ERROR")|not))) as $done |
      (["Downloads preserved; guarded checks retry automatically:"]+$held+
       (if ($done|length)>0 then ["Actions completed in this run:"]+$done else [] end)|join("\n  "))
    else ($actions|if length==0 then ($e.description // "Outcome recorded; detailed evidence retained.") else join("\n  ") end) end);

CLEANUP_REPORT_JQ
}
mc_email_events() {
    jq "$(mc_cleanup_report_jq)"'
      . as $state | [.events[] | . as $e |
        (.presentation.entity // {}) as $entity |
        (if ($entity.id|type)=="number" then ($entity.app|ascii_downcase)+":"+($entity.id|tostring)
         elif (.eventGroup // "")!="" then .module+":"+.eventGroup else "event:"+.id end) as $key |
        .+{originalMessage:.message,consumed:(.message|length),sourceOffset:(.sourceOffset // 0),
           entityRow:{key:$key,app:($entity.app // .module),label:($entity.label // .subject)}}] |
      group_by(.entityRow.key) |
      sort_by([if any(.[];.importance=="alert" or .importance=="warning") then 0 else 1 end,([.[].epoch]|min)]) |
      map((report_group) as $text |
        (if any(.[];.importance=="alert" or .importance=="warning") then "Needs attention"
         elif (final_lifecycle).presentation.outcome=="pending" or (final_lifecycle).presentation.outcome=="partial" then "Waiting"
         elif any(.[];(.presentation.outcome=="pending" or .presentation.outcome=="partial") and (lifecycle_event|not)) then "Waiting"
         else "Completed" end) as $section |
        to_entries | map(.value+{emailSection:$section,message:(if .key==0 then $text else "" end)})) | add // []'
}

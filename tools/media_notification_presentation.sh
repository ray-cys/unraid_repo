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
       [[ "$media_message" != 'Updates in this email:'* && "$media_message" != 'MEDIA STACK WEEKLY REVIEW'* ]];then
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
mc_email_events() {
    jq '
      def short($n): gsub("[\\r\\n]+";" ") | if length>$n then .[0:$n]+"…" else . end;
      def structured: .presentation.schema==1 and (.presentation.finding|type)=="string" and (.presentation.action|type)=="string" and (.presentation.nextStep|type)=="string";
      def render:
        (.message|split("\n")|map(select(length>0))) as $lines |
        ($lines|map(select(test("\\[WARNING\\]|\\[ERROR\\]|blocked|unverified|failed|preserving:";"i")))|.[0:2]|join(" ")|short(220)) as $blocker |
        ($lines|map(select(test("^(Sidecars quarantined:|Quarantined |Removed |Purged |All episodes|The fully deleted|Exact |Backup cleanup:|Completed downloads:|Quarantine purge:|Lifecycle |Current result:)";"i")))|.[0:4]|join(" ")|short(340)) as $actions |
        "["+.module+"] "+(.subject|short(150))+
        "\nFinding: "+(if structured then (.presentation.finding|short(200)) else (.description|short(200)) end)+(if $blocker!="" then " — "+$blocker else "" end)+
        "\nAction taken: "+(if structured then (.presentation.action|short(340)) elif $actions!="" then $actions else ($lines|.[0:2]|join(" ")|short(340)) end)+
        (if (.presentation.disposition.text|type)=="string" then "\nFiles: "+(.presentation.disposition.text|short(400)) elif (.fileDisposition.text|type)=="string" then "\nFiles: "+(.fileDisposition.text|short(400)) else "" end)+
        "\nRecommended next step: "+(if structured then .presentation.nextStep else (if .importance=="normal" then "No intervention indicated; pending eligible work is reconsidered on schedule." else "Review the preserved item or phase blocker; eligible work retries on the next daily run." end) end)+
        "\nReference: "+.id[0:12]+" | Collected: "+(.epoch|strflocaltime("%Y-%m-%d %H:%M %Z"));
      . as $state | [.events[] | . as $original |
        (if (structured|not) and (.topic // "")!="" and $state.topics[.topic].status=="healthy" then .importance="normal" | .description+="; historical report, current condition resolved" else . end) |
        . as $effective | render | explode | map(select(.!=8205 and .!=8419 and .!=65039 and (. < 9728 or . > 10175) and (. < 126976 or . > 129791))) | implode as $rendered | $effective+{originalMessage:$original.message,message:$rendered,consumed:($original.message|length)}]
    ' | jq '
      map(. as $e |
        (.presentation.entity // {}) as $entity |
        (.subject // "Cleanup"|sub("^\\[[^]]+\\] ";"")) as $title |
        ($title|sub(" — (cleanup|retirement).*$";"")) as $label |
        (.message|split("\n")) as $lines |
        def line($p):[$lines[]|select(startswith($p))|ltrimstr($p)]|first // "";
        .+{entityRow:{key:(if ($entity.id|type)=="number" then ($entity.app|ascii_downcase)+":"+(if $entity.app=="Sonarr" then "series:" else "movie:" end)+($entity.id|tostring) else "event:"+.id end),
          app:($entity.app // .module),label:($entity.label // $label),scope:.module,
          status:(if .importance=="alert" or .importance=="warning" then "review" elif .presentation.outcome=="pending" then "pending" else "completed" end),
          reason:line("Finding: "),action:line("Action taken: "),next:line("Recommended next step: "),files:line("Files: "),reference:.id[0:12],observedAt:(.epoch|strflocaltime("%Y-%m-%d %H:%M %Z"))}})
    '
}

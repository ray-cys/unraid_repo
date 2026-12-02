# Derive grouping only from exact native target IDs or an exact display label.
# Title fallback is presentation-only and never implies matching download IDs.
monitor_entity_groups() {
    local input="$1"
    jq -sc --slurpfile state "$STATE_FILE" '
      map(. as $r |
        ([try (.detail|capture("Download ID: (?<id>[A-Za-z0-9-]+)").id|ascii_downcase) catch ""]|first // "") as $detailId |
        (if $detailId!="" then $detailId elif (.issueKey // ""|test("^(Sonarr|Radarr):[a-z0-9-]+$";"i")) then (.issueKey|split(":")[1]|ascii_downcase)
         elif (.issueKey // ""|test("^(FLOW:DOWNLOAD:|PACK:(ACTION|REVIEW):|POLICY:ACTION:)")) then (.issueKey|split(":")|last|ascii_downcase) else "" end) as $id |
        ($state[0].downloadLedger[$id] // {}) as $ledger |
        ([$ledger.targets[]?.seriesId|select(type=="number" and .>0)]|unique) as $series |
        ([$ledger.targets[]?|.movieId // (if .type=="movie" then .id else null end)|select(type=="number" and .>0)]|unique) as $movies |
        (if ($series|length)==1 then "Sonarr" elif ($movies|length)==1 then "Radarr" else (.source // "Monitor") end) as $app |
        (if $app=="Sonarr" then (.title // ""|sub(" - [Ss][0-9]+[Ee][0-9]+.*$";"")) else (.title // "Unidentified item") end) as $label |
        ([try (.title|capture("(?<scope>[Ss][0-9]+[Ee][0-9]+(?:[Ee-][0-9]+)*)").scope) catch ""]|first // "") as $scope |
        .+{media:(.media // {app:$app,label:$label,scope:$scope,downloadId:$id,
          key:(if .event=="weekly" then "weekly:"+(.issueKey // .signature // "")
            elif ($series|length)==1 then "sonarr:series:"+($series[0]|tostring)
            elif ($movies|length)==1 then "radarr:movie:"+($movies[0]|tostring)
            else "label:"+$app+":"+$label end)})}) |
      sort_by(.media.key)|group_by(.media.key)|.[]|. as $group|
      ([$group[]|select(.source==.media.app and (.media.app!="Sonarr" or (.title // ""|test(" - [Ss][0-9]+[Ee]"))))|.media.label]|first // $group[0].media.label) as $label|map(.media.label=$label)
    ' "$input"
}
monitor_entity_text() {
    local group="$1" row text rendered="$TMP_DIR/entity-rendered.jsonl"
    if jq -e 'length==1 and .[0].event=="weekly"' <<<"$group" >/dev/null;then
      notification_record_text "$(jq -c '.[0]' <<<"$group")";return $?
    fi
    : >"$rendered"
    # Coalesce repeated transitions for one issue in THIS presentation only.
    # All original records remain on the delivered page and receive their ACK.
    while IFS= read -r row;do
      text=$(notification_record_text "$row") || return 1
      jq -nc --argjson r "$row" --arg text "$text" '
        def line($prefix): [$text|split("\n")[]|select(startswith($prefix))|ltrimstr($prefix)]|first // "";
        ($r.event // "new") as $event |
        {issue:($r.issueKey // $r.signature),key:$r.media.key,app:$r.media.app,label:$r.media.label,scope:$r.media.scope,
         status:(if ($event|IN("resolved","completed","reconciled","dismissed","batch-dismissed")) then "completed" elif ($r.severity // "INFO")!="INFO" and (($r.automation.reason // ""|test("Eligible|Verified candidate|window|budget|grace|stable observations";"i"))|not) then "review" else "pending" end),
         reason:(if $event=="resolved" and line("  Finding: ")=="Condition is no longer present" then (if $r.classification=="TBA_METADATA" then "Earlier episode-title/TBA hold cleared; import is not inferred." else ($r.classification // "Previous warning"|gsub("_";" "))+" cleared; this alone does not prove import." end) else line("  Finding: ") end),
         action:((line("  Action taken: ")|if test("No corrective action is recorded|Outcome recorded from the evidence above") then "" else . end)+(if line("  Automatic handling: ")!="" then " Awaiting guarded automation: "+line("  Automatic handling: ") else "" end)),
         next:line("  Recommended next step: "),reference:($r.ackId // $r.issueKey // ""),observedAt:line("  Observed/queued: ")}' >>"$rendered" || return 1
    done < <(jq -c 'sort_by(.queuedAt // 0)|.[]' <<<"$group")
    jq -sr "$(media_entity_jq) group_by(.issue)|map(last+{action:([.[].action|select(test(\"No corrective action is recorded|Outcome recorded from the evidence above\")|not)]|unique|join(\" \"))})|media_entity_text" "$rendered"
}

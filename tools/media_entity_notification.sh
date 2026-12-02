# Presentation contract only; never changes action/state identity or delivery ACKs.
media_entity_jq() {
cat <<'MEDIAENTITY'
def media_entity_text:
  def clean: tostring|gsub("[\\r\\n]+";" ");
  def distinct: map(select(.!=null and .!=""))|unique;
  . as $records |
  ($records|map(select(.status=="review"))|length) as $review |
  ($records|map(select(.status=="pending"))|length) as $pending |
  ($records|map(select(.status=="completed"))|length) as $completed |
  "- ["+($records[0].app // "Media")+"] "+($records[0].label // "Unidentified item")+
  "\n  Status: "+([($review|select(.>0)|tostring+" require review"),($pending|select(.>0)|tostring+" pending"),($completed|select(.>0)|tostring+" completed/cleared")]|join("; "))+
  "\n  Findings:"+
  ($records|group_by([.status,.scope,.reason])|sort_by([if .[0].status=="review" then 0 elif .[0].status=="pending" then 1 else 2 end,.[0].scope,.[0].reason])|map(
    "\n  - "+(if .[0].status=="completed" then "Completed" elif .[0].status=="review" then "Review" else "Pending" end)+": "+
    (if (.[0].scope // "")!="" then .[0].scope+" — " else "" end)+(.[0].reason|clean)+
    (if length>1 then " ("+(length|tostring)+" related records)" else "" end))|join(""))+
  "\n  Action taken: "+([$records[].action|select(.!=null and .!="" and (test("No corrective action is recorded|Outcome recorded from the evidence above|No additional corrective action is asserted")|not))]|distinct|if length==0 then "Monitoring only; no corrective change recorded for these findings." else join(" ") end)+
  ([$records[].files]|distinct|if length>0 then "\n  Files: "+join(" ") else "" end)+
  "\n  Next step: "+([$records[]|select(.status!="completed")|.next]|distinct|if length==0 then "No further action for the reported outcomes." else join(" ") end)+
  "\n  References: "+([$records[].reference]|distinct|join(", "))+
  ([$records[].observedAt|select(.!=null and .!="")]|distinct|if length>0 then "\n  Observed/queued: "+join("; ") else "" end);
MEDIAENTITY
}

# Cleanup retains every raw event for delivery and full-evidence receipts.
# Only the accepted email body is grouped; file disposition remains explicit.
mc_entity_email_body() {
    jq -r '
      "MEDIA CLEANUP REPORT\n"+
      (map(.observedAt // (.epoch|strflocaltime("%Y-%m-%d")) | .[0:10])|min)+
      (if (map(.observedAt // (.epoch|strflocaltime("%Y-%m-%d")) | .[0:10])|min)!=(map(.observedAt // (.epoch|strflocaltime("%Y-%m-%d")) | .[0:10])|max) then " to "+(map(.observedAt // (.epoch|strflocaltime("%Y-%m-%d")) | .[0:10])|max) else "" end)+
      " — recorded actions and outstanding attention\n"+
      "Arr entries removed: "+([.[]|select(.presentation.workflow=="retirement" and .presentation.outcome=="completed")|.entityRow.key]|unique|length|tostring)+
      " | Retirement holds started: "+([.[]|select(.presentation.workflow=="retirement-start" and .presentation.outcome=="pending")|.entityRow.key]|unique|length|tostring)+"\n\n"+
      ([.[]|select(.message!="")|.message]|join("\n\n"))+
      "\n\nFile handling: sidecars and completed downloads use script-managed quarantine. SABnzbd has no native recycle bin. No library media moved by retirement; native Arr bin not used. Permanent purge is listed separately."' "$1"
}

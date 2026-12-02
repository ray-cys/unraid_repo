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
    jq -r "$(media_entity_jq) group_by(.entityRow.key)|map([.[].entityRow]|media_entity_text)|join(\"\\n\\n\")" "$1"
}

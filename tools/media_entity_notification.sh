# Integrity presentation only; exact path identity and all evidence records remain
# producer-owned. A warning clearing does not prove successful media decoding.
media_entity_jq() {
cat <<'MEDIAENTITY'
def media_entity_text:
  . as $records |
  "- ["+($records[0].app // "Media")+"] "+($records[0].label // "Unidentified item")+
  (if any(.[];.status=="review") then " — NEEDS ATTENTION" elif any(.[];.status=="pending") then " — pending" else " — completed" end)+
  ($records|group_by(.scope)|map(
    . as $scope |
    (if (.[0].scope // "")!="" then "\n  "+.[0].scope else "" end)+
    "\n  Finding: "+([.[].reason|select(.!="")]|unique|join("; "))+
    "\n  Action: "+([.[].action|select(.!=null and .!="")]|unique|join(" "))+
    (if any(.[];.status!="completed") then "\n  Next step: "+([.[]|select(.status!="completed")|.next|select(.!=null and .!="")]|unique|join(" ")) else "" end)+
    (if any(.[];.status=="review") then "\n  Reference: "+([.[]|select(.status=="review")|.reference|select(.!=null and .!="")]|unique|join(", ")) else "" end))|join("\n"));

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
      ([.[]|select(.message!="")] as $rows |
       ["Needs attention","Completed","Waiting"] | map(. as $section |
         [$rows[]|select(.emailSection==$section)|.message] |
         if length>0 then (if $section=="Completed" then "Actions completed" else $section end)+"\n"+join("\n\n") else empty end) | join("\n\n"))+
      "\n\nNext step: "+(if any(.[];.importance=="warning" or .importance=="alert") then "Review the attention entries above; eligible work retries automatically."
        elif any(.[];.presentation.outcome=="pending" or .presentation.outcome=="partial" or (.message|contains(" — pending"))) then "No immediate intervention indicated; guarded pending work retries on schedule."
        else "No further action indicated for these completed outcomes." end)+
      "\n\nFile handling: sidecars enter the native Arr recycle bin for application-owned expiry. SAB downloads use separate script-managed quarantine; SABnzbd has no native recycle bin. Retirement does not move library media."' "$1"
}

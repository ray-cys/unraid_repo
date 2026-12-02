# Integrity presentation only; exact path identity and all evidence records remain
# producer-owned. A warning clearing does not prove successful media decoding.
media_entity_jq() {
cat <<'MEDIAENTITY'
def media_entity_text:
  . as $records |
  "- ["+($records[0].app // "Media")+"] "+($records[0].label // "Unidentified item")+
  ($records|sort_by([if .status=="review" then 0 elif .status=="pending" then 1 else 2 end,.scope])|
    map("\n  "+(if (.scope // "")!="" then .scope+" — " else "" end)+
      (if .status=="review" then "Needs attention" elif .status=="pending" then "Pending verification" else "Outcome recorded" end)+
      ": "+.reason+
      (if (.action // "")!="" then "\n  Action: "+.action else "" end)+
      (if .status=="completed" then "" else "\n  "+(if .status=="review" then "Recommended next step: " else "Pending: " end)+.next end)+
      (if (.reference // "")!="" and (.status=="review" or (.reference|startswith("integrity:"))) then "\n  Reference: "+.reference else "" end))|join("\n"));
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

# shellcheck shell=bash
# Evidence helpers are read-only unless a caller supplies its own staged receipt.
# They never grant media deletion, recovery replay or retention exemptions.
ae_document_valid() {
    local file="$1" kind="${2:-document}" size
    [[ -f "$file" && ! -L "$file" ]] || return 1
    size=$(stat -c %s "$file") || return 1
    ((size>0 && size<=67108864)) || return 1
    jq -e --arg kind "$kind" '
      type=="object" and
      all(to_entries[]|select(.key|IN("schema","version","epoch","startedAt","finishedAt","completedAt","observedAt"));
        .value==null or ((.value|type)=="number" and (.value|isfinite) and .value>=0)) and
      (if $kind=="arr-state" then all(to_entries[]|select(.key|IN("episodes","movies","seriesRetirements","movieRetirements","sidecarManifests","seriesActions","seasonActions"));(.value|type)=="object") else true end) and
      (if .deferral==null then true else .deferral.schema==1 and (.deferral.code|type)=="string" and (.deferral.eligible|type)=="boolean" end)
    ' "$file" >/dev/null 2>&1
}

ae_checkpoint_guard() {
    local temporary="$1" destination="$2" kind=document
    [[ "$destination" == *.json ]] || return 0
    [[ ! -L "$destination" && ! -L "${destination%/*}" ]] || return 1
    case "${destination##*/}" in sonarr-state.json|radarr-state.json) kind=arr-state;;esac
    ae_document_valid "$temporary" "$kind" || { printf 'State publication held: invalid staged %s; committed state retained.\n' "${destination##*/}" >&2;return 1; }
}

ae_space_receipt() {
    # A bounded explanation, never an instruction to discard protected files.
    local root="$1" need="$2" reserve="$3" destination="$4" owner="$5" available tmp
    [[ "$need" =~ ^[0-9]+$ && "$reserve" =~ ^[0-9]+$ && -d "$root" && ! -L "$destination" ]] || return 1
    available=$(df -PB1 -- "$root" | awk 'NR==2{print $4}') || return 1
    [[ "$available" =~ ^[0-9]+$ ]] || return 1
    mkdir -p "${destination%/*}" || return 1
    tmp=$(mktemp "${destination%/*}/.space.XXXXXX") || return 1
    jq -nc --arg owner "$owner" --arg path "$root" --argjson at "$(date +%s)" --argjson available "$available" --argjson need "$need" --argjson reserve "$reserve" '
      {schema:1,owner:$owner,epoch:$at,path:$path,availableBytes:$available,requiredBytes:($need+$reserve),reserveBytes:$reserve,
       shortfallBytes:([0,$need+$reserve-$available]|max),status:(if $available>=$need+$reserve then "SUFFICIENT" else "SHORTFALL" end),
       protected:"Minimum successful backup generations, pending journals and unresolved recovery evidence remain protected",
       cleanup:"Only existing producer retention, expired partials and bounded log/report policies may reclaim space; no extra deletion authorized"}' >"$tmp" &&
      chmod 600 "$tmp" && mv -f "$tmp" "$destination" || { rm -f "$tmp";return 1; }
}

ae_explain_work() {
    local file="$1" name="${2:-}" now
    [[ -f "$file" && ! -L "$file" ]] || { printf 'No saved work evidence; await the owning scheduled run.\n' >&2;return 1; }
    now=$(date +%s)
    jq --arg name "$name" --argjson now "$now" '
      select(.schema==1)|{observedAt,readOnly:true,work:[.work[]?|select($name=="" or .name==$name)|
        {name,executionStatus,producerStatus,proofScope,lastUsefulProgressAt,proofFacets,pending,blocker,
         missedEligibleOpportunities,nextEligibleAttempt,nextStep,sourceUnverified,
         evidenceAgeSeconds:($now-(.lastExecutionCompletedAt // 0))}]}' "$file"
}

ae_explain_download() {
    local file="$1" id="$2"
    [[ "$id" =~ ^[A-Za-z0-9_-]{1,100}$ && -f "$file" && ! -L "$file" ]] || return 1
    jq --arg id "$id" 'select(.version==1 or .schema==1)|{schema:1,readOnly:true,
      actions:[.actions[]?|select((.downloadId|ascii_downcase)==($id|ascii_downcase))|
        {app,downloadId,targetId,parentId,mode,status,workflow,startedAt,handoff,
         cleanup:(.cleanup|{status,reason,at}),replacementState,
         nextStep:(if .workflow=="resolved" then "Verified handoff completed; no action needed"
           elif .workflow=="cleanup_blocked" then "Cleanup retains payload until exact proof and native guards pass; review the stated blocker"
           else "Owning scripts retry on existing eligible runs; an accepted request is not completion" end)}]}' "$file"
}

# Correlate only exact, confirmed missing mounts. Never hide independent faults.
usr_ops_incident_route() (
    [[ "${OPS_SCRIPT_ID:-}" != host_health_watchdog && "${1:-}" =~ ^(warning|alert)$ ]] || return 1
    local summary="$2" message="$3" diagnostic root="${USR_INFRA_ROOT:-/run/user-script-incidents}" file fd tmp id path now boot
    [[ ! -L "$root" && -f "$root/state.json" && ! -L "$root/state.json" ]] || return 1
    # Corruption, hardware, storage errors and unknown causes remain independent.
    if grep -Eqi 'corrupt|I/O error|read.only|SMART|uncorrectable|database|overheat|temperature|checksum' <<<"$summary $message";then return 1;fi
    diagnostic=$(printf '%s\n' "$message" | sed -E '/^(Status|Summary|Actions and findings|Log|State|Runtime|Details|Next step|Action taken):/Id;/^[[:space:]]*$/d')
    # Never delegate a mixed grouped email: unrelated findings must still notify.
    [[ $(printf '%s\n' "$diagnostic"|wc -l) == 1 ]] || return 1
    grep -Eqi '\b(remote|ISS)\b' <<<"$diagnostic" && return 1
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id) || return 1
    file="$root/state.json"
    while IFS=$'\t' read -r id path;do
        [[ "$path" == /mnt/* || "$path" == /boot ]] || continue
        [[ "$diagnostic" == *"$path"* ]] || continue
        grep -Eqi 'not mounted|mount (is )?(missing|unavailable)|missing (required )?mount|required mount.*(missing|unavailable)' <<<"$diagnostic" || continue
        exec {fd}>"$root/state.lock";flock -w 1 "$fd" || return 1
        jq -e --arg id "$id" --arg boot "$boot" --argjson now "$now" '.schema==1 and .owner=="host_health_watchdog" and .boot==$boot and .observedAt<=$now+60 and .expiresAt>=$now and .expiresAt<=.observedAt+600 and any(.roots[];.id==$id and .notifiedAt>0)' "$file" >/dev/null || return 1
        tmp=$(mktemp "$root/.related.XXXXXX") || return 1
        jq --arg id "$id" --arg script "$OPS_SCRIPT_ID" --arg summary "${summary:0:250}" --argjson now "$now" '.related=((.related//[])|map(select(.at>=$now-86400))) | if any(.related[];.root==$id and .script==$script and .summary==$summary) then . else .related+= [{root:$id,script:$script,summary:$summary,at:$now,pending:true}] end | .related=.related[-64:]' "$file" >"$tmp" && mv "$tmp" "$file" || return 1
        printf 'Related mount failure delegated to the existing host incident: %s; %s\n' "$id" "$OPS_SCRIPT_ID" >&2
        return 0
    done < <(jq -r --arg boot "$boot" --argjson now "$now" 'select(.schema==1 and .owner=="host_health_watchdog" and .boot==$boot and .observedAt<=$now+60 and .expiresAt>=$now and .expiresAt<=.observedAt+600)|.roots[]|select(.notifiedAt>0)|[.id,.path]|@tsv' "$file")
    return 1
)
usr_ops_incident_publish() (
    local root="${USR_INFRA_ROOT:-/run/user-script-incidents}" fd temp old='{}' now boot roots
    [[ "${HH_PREPARED:-0}" == 1 && ! -L "$root" ]] || return 0
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id) || return 0
    roots=$(jq -nc --argjson obs "$HH_OBSERVATIONS" --argjson state "$HH_STATE" '$obs|map(. as $o|select(.id|startswith("mount:"))|select(.severity=="critical" and ($state.conditions[.id].active//false))|{id,path:(.id|sub("^mount:";"")),notifiedAt:(if ($state.conditions[.id].pending//"")=="" then ($state.conditions[.id].notifiedAt//0) else 0 end)})') || return 0
    mkdir -m 700 -p "$root" || return 0
    [[ ! -L "$root/state.json" ]] || return 0
    exec {fd}>"$root/state.lock";flock -w 1 "$fd" || return 0
    [[ ! -f "$root/state.json" ]] || old=$(cat "$root/state.json")
    temp=$(mktemp "$root/.incident.XXXXXX") || return 0
    jq -nc --arg boot "$boot" --argjson roots "$roots" --argjson old "$old" --argjson now "$now" '{schema:1,owner:"host_health_watchdog",boot:$boot,observedAt:$now,expiresAt:($now+600),roots:$roots,related:(if $old.boot==$boot then ($old.related//[]) else [] end)}' >"$temp" && chmod 600 "$temp" && mv "$temp" "$root/state.json" || { rm -f "$temp";return 0; }
)
usr_ops_incident_context() {
    USR_SHARED_ATTACHED=false
    local file="${USR_INFRA_ROOT:-/run/user-script-incidents}/state.json" context
    [[ "${HH_PREPARED:-0}" == 1 && -f "$file" && ! -L "$file" ]] || return 0
    context=$(jq -r '.roots as $roots|[.related[]?|select(.pending==true)|select(.root as $id|any($roots[];.id==$id))|.script]|unique|if length>0 then "Related workflows blocked by this confirmed mount incident: "+join(", ")+". No corrective action was forced; owners retry after the mount returns." else "" end' "$file") || return 0
    [[ -n "$context" ]] || return 0
    HH_PENDING_BODY+="${HH_PENDING_BODY:+$'\n\n'}$context";HH_PENDING_IMPORTANCE=alert;USR_SHARED_ATTACHED=true
}
usr_ops_incident_ack() (
    [[ "${USR_SHARED_ATTACHED:-false}" == true ]] || return 0
    local root="${USR_INFRA_ROOT:-/run/user-script-incidents}" tmp fd
    [[ ! -L "$root/state.json" ]] || return 0
    exec {fd}>"$root/state.lock";flock -w 1 "$fd" || return 0
    tmp=$(mktemp "$root/.ack.XXXXXX") || return 0
    jq '.roots as $roots|.related|=map(if .pending==true and (.root as $id|any($roots[];.id==$id)) then .pending=false else . end)' "$root/state.json" >"$tmp" && mv "$tmp" "$root/state.json" || rm -f "$tmp"
)

# Read-only dynamic media policies. Explicit mutation/retention limits remain unchanged.
md_role() {
    local role="$1" variable="$2" selected expected actual
    if [[ -z "${MD_ROLE_SNAPSHOT:-}" ]];then MD_ROLE_SNAPSHOT=$(md_query roles) || return 1;fi
    selected=$(jq -er --arg role "$role" '.roles[$role]|select(length==1)|.[0].container' <<<"$MD_ROLE_SNAPSHOT") || return 1
    expected=$(jq -er --arg role "$role" '.roles[$role][0].id' <<<"$MD_ROLE_SNAPSHOT") || return 1
    actual=$(timeout 6 docker inspect --format '{{.Id}}' "$selected" 2>/dev/null) || return 1
    [[ "$actual" == "$expected" ]] || { MD_ROLE_SNAPSHOT="";return 1; }
    printf -v "$variable" '%s' "$selected"
}
md_budget() {
    # Cap work before known protected maintenance; never interrupt active units.
    # Unknown schedule evidence retains the explicit cap, not a fabricated quiet window.
    local maximum="$1" name="$2" file="${MEDIA_DYNAMIC_RECEIPT:-/mnt/vault/cloud/logs/script/media_stack_report/receipts/dynamic-policy.json}" now next=0 cap load cores available total
    [[ "$maximum" =~ ^[0-9]+$ && "$maximum" -ge 1 ]] || return 1
    now=$(date +%s);cap=$maximum;MD_BUDGET_REASON='Explicit work ceiling; schedule evidence unavailable';MD_WORK_FACTOR=1
    if [[ -f "$file" && ! -L "$file" ]] && jq -e --argjson now "$now" '.schema==1 and .valid==true and .observedAt<=$now and .validUntil>=$now and (.protectedSlots|type)=="array"' "$file" >/dev/null;then
        next=$(jq -r --arg name "$name" --argjson now "$now" '[.protectedSlots[]|select(.name!=$name and .at>$now)]|map(.at)|min // 0' "$file")
        MD_BUDGET_REASON='Verified native maintenance horizon'
        if ((next>0 && next-now-120<cap));then cap=$((next-now-120));MD_BUDGET_REASON='Work capped before upcoming protected maintenance';fi
    fi
    ((cap>=0)) || cap=0
    cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
    read -r load _ </proc/loadavg || load=0
    read -r available total < <(awk '/^MemAvailable:/{a=$2}/^MemTotal:/{t=$2}END{print a+0,t+0}' /proc/meminfo)
    if awk -v l="$load" -v c="$cores" -v a="$available" -v t="$total" 'BEGIN{exit !(l>c*0.85 || (t>0 && a/t<0.15))}';then MD_WORK_FACTOR=2;fi
    if awk -v l="$load" -v c="$cores" -v a="$available" -v t="$total" 'BEGIN{exit !(l>c*1.5 || (t>0 && a/t<0.08))}';then MD_WORK_FACTOR=4;fi
    MD_WORK_SECONDS=$cap
}

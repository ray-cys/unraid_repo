# Same-invocation fresh Arr observations; no second timer or weakened proof.
mc_confirmation_wait() {
    local remaining=$MC_CONFIRM_RECHECK_SECONDS step
    while ((remaining>0));do
      mc_work_allowed arr || return 1
      step=$((remaining<5 ? remaining : 5))
      sleep "$step"
      remaining=$((remaining-step))
    done
}
mc_confirmation_pending() {
    [[ -f "$MC_TMP/arr.result.json" ]] || return 1
    jq -e '(.status|IN("COMPLETED","WARNING")) and
      any(.metrics.applications[]?; .inventoryComplete==true and (.errors // 0)==0 and
        ((.awaitingConfirmation // 0)>0 or (.lateSidecarsAwaitingConfirmation // 0)>0))' "$MC_TMP/arr.result.json" >/dev/null
}
mc_confirmation_merge() {
    local next="$MC_TMP/confirmation-merged.json"
    jq --argjson waited "$MC_CONFIRM_WAITED_SECONDS" '
      def summed($a;$key):[$a[]|.[$key] // 0]|add // 0;
      [.[]|select(.module=="arr")] as $passes |
      if ($passes|length)<2 then . else
        $passes[-1] as $last |
        ($last+{reason:($last.reason+"; fresh confirmation passes="+($passes|length|tostring)+"; wait="+($waited|tostring)+"s"),passes:$passes,confirmationPasses:($passes|length),confirmationWaitSeconds:$waited,
          duration_seconds:([$passes[].duration_seconds]|add),
          metrics:(($last.metrics // {})+{applications:([$passes[].metrics.applications[]?.application]|unique|map(
            . as $app | [$passes[].metrics.applications[]?|select(.application==$app)] as $rows |
            $rows[-1] |
            .inventoryComplete=(if any($last.metrics.applications[]?;.application==$app) then .inventoryComplete else false end) |
            .actionsComplete=(if any($last.metrics.applications[]?;.application==$app) then .actionsComplete else false end) |
            .episodeActions=summed($rows;"episodeActions") |
            .seasonActions=summed($rows;"seasonActions") |
            .seriesActions=summed($rows;"seriesActions") |
            .tagActions=summed($rows;"tagActions") |
            .sidecarsQuarantined=summed($rows;"sidecarsQuarantined") |
            .foldersRemoved=summed($rows;"foldersRemoved") |
            .retired=summed($rows;"retired") |
            .errors=summed($rows;"errors")))})}) as $combined |
        [.[]|select(.module!="arr")]+[$combined] end' "$MC_TMP/outcomes.json" >"$next" && mv "$next" "$MC_TMP/outcomes.json" || return 1
    MC_OUTCOMES=$(jq -r 'map(.module+"="+.status+" ("+(.duration_seconds|tostring)+"s): "+.reason)|join("; ")' "$MC_TMP/outcomes.json") || return 1
    MC_RESULT=$(jq -r 'if any(.[];.status=="FAILED") then "ATTENTION" elif any(.[];.status=="WARNING") then "WARNING" elif any(.[];.status=="DEFERRED") then "DEFERRED" else "RUNNING" end' "$MC_TMP/outcomes.json") || return 1
}
mc_confirmation_rechecks() {
    local pass=1 now remaining
    MC_CONFIRM_WAITED_SECONDS=0
    [[ "$MC_CONFIRM_RECHECK_ENABLED" == true && "$MC_DRY_RUN" != true ]] || return 0
    [[ -f "$MC_TMP/arr.result.json" ]] || return 0
    while ((pass<MC_CONFIRM_MAX_PASSES)) && mc_confirmation_pending;do
      now=$(date +%s);remaining=$((MC_DEADLINE-now))
      if ((remaining<MC_CONFIRM_RECHECK_SECONDS+MC_CONFIRM_MIN_REMAINING_SECONDS));then
        mc_log INFO 'Arr confirmation follow-up deferred: insufficient shared runtime budget; committed work retained'
        break
      fi
      # The first pass must provide complete, fresh evidence before another
      # observation is admitted. Failed/limited modules are not blindly retried.
      mc_log INFO "Arr confirmation follow-up pending: next pass=$((pass+1))/$MC_CONFIRM_MAX_PASSES; waiting ${MC_CONFIRM_RECHECK_SECONDS}s; native guards and shared action budgets remain active"
      mc_confirmation_wait || break
      MC_CONFIRM_WAITED_SECONDS=$((MC_CONFIRM_WAITED_SECONDS+MC_CONFIRM_RECHECK_SECONDS))
      mc_work_allowed arr || break
      pass=$((pass+1))
      mc_run_module arr all "${MC_ARGS[@]}" || return 1
      # Each native pass persists fresh observations. Keep raw outcomes until
      # all passes end so per-pass actions are counted exactly once below.
    done
    mc_confirmation_merge || return 1
    local pending=0
    if [[ -f "$MC_TMP/arr.result.json" ]];then
      pending=$(jq '[.metrics.applications[]?|(.awaitingConfirmation // 0)+(.lateSidecarsAwaitingConfirmation // 0)]|add // 0' "$MC_TMP/arr.result.json") || return 1
    else pending=unverified;fi
    local summary="$MC_TMP/confirmation-summary.json"
    jq --arg pending "$pending" --argjson passes "$pass" --argjson waited "$MC_CONFIRM_WAITED_SECONDS" '
      map(if .module=="arr" then .confirmationPasses=$passes | .confirmationWaitSeconds=$waited |
        .confirmationRemainingRecords=(if $pending=="unverified" then null else ($pending|tonumber) end) |
        if $pending!="unverified" and ($pending|tonumber)>0 and (.status|IN("COMPLETED","WARNING")) then
          .status="DEFERRED" | .reason+=("; "+$pending+" confirmation record(s) remain protected after bounded follow-up; no unverified sidecar move was performed")
        else . end else . end)' "$MC_TMP/outcomes.json" >"$summary" && mv "$summary" "$MC_TMP/outcomes.json" || return 1
    mc_confirmation_merge || return 1
    if [[ "$pending" != unverified ]] && ((pending>0));then
      mc_note arr deferred 'Arr confirmation pending' "$pending record(s) still need fresh proof or an eligible maintenance opportunity. Completed actions are retained; no confirmation or safety guard was bypassed." || return 1
    fi
    mc_log INFO "Arr confirmation review complete: passes=$pass; wait=${MC_CONFIRM_WAITED_SECONDS}s; pending confirmation records=$pending; one grouped delivery remains at run completion"
}

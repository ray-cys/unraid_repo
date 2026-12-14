# API-derived scheduling hints only. Cached metadata never authorizes deletion,
# import or issue resolution; affected sources retain fresh filesystem checks.
monitor_filesystem_candidates() {
    local input="$1" output="$2" cursor="$3"
    jq -sc --slurpfile state "$STATE_FILE" --arg cursor "$cursor" --argjson now "$START_TIME" '
      $state[0] as $s | map(. as $job |
        ($s.monitor.sabFilesystemObservations[.auditKey] // {}) as $old |
        ({name,storage,completed,status,category,fail_message,arr:($s.downloadLedger[.auditKey]|{arrImportedAt,arrReconciledAt,arrIgnoredAt,arrQueueStatus})}|tojson) as $signature |
        (($old.signature // "")!=$signature) as $changed |
        ($s.issues["SAB:"+.auditKey].active==true or $s.issues["SABnzbd:policy-cleanup:"+.auditKey].active==true) as $active |
        .+{_auditSignature:$signature,_auditPriority:($changed or $active),_auditChecked:($old.checkedAt // 0)} |
        select($changed or $active or $now-._auditChecked>=21600) |
        select(._auditPriority or .auditKey>$cursor)) |
      sort_by([if ._auditPriority then 0 else 1 end,._auditChecked,.auditKey])|.[]' "$input" >"$output"
}
monitor_filesystem_remember() {
    [[ -n "${SAB_FILESYSTEM_CURRENT_JOB:-}" ]] || return 0
    jq -nc --argjson job "$SAB_FILESYSTEM_CURRENT_JOB" --argjson now "$START_TIME" \
      '{key:$job.auditKey,value:{signature:$job._auditSignature,checkedAt:$now}}' >>"$TMP_DIR/filesystem-observations.jsonl"
}

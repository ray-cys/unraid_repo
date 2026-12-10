# Derived view only: never grants mutation authority or treats invocation as progress.
audit_overdue_work_view() {
    [[ -s "${AUDIT_CATALOG_FILE:-}" ]] || return 1
    local rows tmp name role cron record receipt execution finished started progress blocker status count window lastdue enabled seen normalized pending scope eligible pending_fields previous_view root artifact source proof_at
    previous_view=$(mktemp "$STATE_DIR/.overdue-previous.XXXXXX") || return 1
    if [[ -f "$STATE_DIR/reports/overdue-work.json" ]];then cp "$STATE_DIR/reports/overdue-work.json" "$previous_view";else printf '{"work":[]}' >"$previous_view";fi
    rows=$(mktemp "$STATE_DIR/.overdue-rows.XXXXXX") || return 1
    while IFS=$'\t' read -r name role cron enabled;do
      record="$STATUS_DIR/execution/$name.json";receipt="$STATUS_DIR/$name.json"
      case "$role" in
        media_health_monitor) receipt=/mnt/vault/cloud/logs/script/media_health_monitor/receipts/health-presentation.json;;
        host_health_monitor) receipt=/mnt/vault/cloud/logs/script/host_health_monitor/receipts/monitor_receipt.json;;
      esac
      pending=false;scope=unknown;eligible=false;normalized='{}'
      execution=UNKNOWN;finished=0;started=0;progress=0;blocker='No producer outcome recorded';status=UNKNOWN;count=0;lastdue=0
      if [[ -f "$record" && ! -L "$record" ]] && jq -e '.schema==1' "$record" >/dev/null;then
        execution=$(jq -r '.executionStatus // "UNKNOWN"' "$record")
        finished=$(jq -r '.finishedAt // 0' "$record");started=$(jq -r '.startedAt // 0' "$record")
      fi
      if [[ -f "$receipt" && ! -L "$receipt" ]] && jq -e 'type=="object"' "$receipt" >/dev/null;then
        normalized=$(ow_normalize "$role" "$receipt" "$NOW") || normalized='{}'
        progress=$(jq -r '.progress // 0' <<<"$normalized");blocker=$(jq -r '.blocker // "Producer outcome unavailable"' <<<"$normalized")
        status=$(jq -r '.status // "UNKNOWN"' <<<"$normalized");pending=$(jq -r '.pending // false' <<<"$normalized");scope=$(jq -r '.scope // "unknown"' <<<"$normalized");eligible=$(jq -r '.eligibleOpportunityVerified // false' <<<"$normalized")

      fi
      if [[ "$progress" == 0 && -f "$STATE_DIR/reports/overdue-work.json" ]];then
        progress=$(jq -r --arg name "$name" '.work[]|select(.name==$name)|.lastUsefulProgressAt // 0' "$STATE_DIR/reports/overdue-work.json");progress=${progress:-0}
      fi
      if [[ "$role" == backup_cache_appdata || "$role" == backup_boot_disk ]] && [[ -f "$STATUS_DIR/producer-paths.json" ]];then
        root=$(jq -r --arg role "$role" '.producers[$role].root // ""' "$STATUS_DIR/producer-paths.json")
        artifact=$(jq -r --arg role "$role" '.producers[$role].artifact // ""' "$STATUS_DIR/producer-paths.json")
        if [[ "$role" == backup_cache_appdata ]];then
            source="$STATUS_DIR/iss-backup-request.json"
            if jq -e --arg root "$root" --argjson now "$NOW" '.schema==1 and .completedAt>0 and .completedAt<=$now and (.generation|startswith($root+"/backup_")) and (.manifestSha256|test("^[a-f0-9]{64}$"))' "$source" >/dev/null 2>&1;then
                artifact=$(jq -r .generation "$source")
                if pd_backup_artifact_valid "$root" "$artifact" appdata && [[ $(sha256sum "$artifact/backup_manifest.tsv"|cut -d ' ' -f1) == "$(jq -r .manifestSha256 "$source")" ]];then progress=$(jq -r .completedAt "$source");status=RECORDED;scope=completed_archive_generation;fi
            fi
        else
            source="$root/.backup_boot_disk_state.json"
            if pd_backup_artifact_valid "$root" "$artifact" boot && jq -e --arg path "$artifact" --argjson now "$NOW" '.backupFile==$path and .successfulAt>0 and .successfulAt<=$now' "$source" >/dev/null 2>&1;then progress=$(jq -r .successfulAt "$source");status=RECORDED;scope=completed_boot_archive;fi
        fi
        blocker='Completed artifact evidence remains separate from invocation and path rediscovery; see backup protection findings'
      fi
      if [[ "$role" == backup_restore_drill && -f "$STATUS_DIR/backup_vault_remote.json" ]];then
        scope=delegated_restore_sample
        progress=$(jq -r --argjson local "$progress" '[.restoreDrillEpoch // 0,$local]|max' "$STATUS_DIR/backup_vault_remote.json")
        blocker=$(jq -r '.restoreDrillSummary // "Remote restore evidence unavailable"' "$STATUS_DIR/backup_vault_remote.json")
      fi
      seen=$(jq -r --arg name "$name" '.scripts[$name]|.scheduleSeenAt // .firstSeen // 0' "$STATE_DIR/receipts/execution-inventory.json" 2>/dev/null) || seen=0
      window=$(audit_execution_window "$role" "${seen:-0}" 1800 2>/dev/null) || window='{}'
      lastdue=$(jq -r '.lastDue // 0' <<<"$window")
      if [[ "$enabled" == true && "$execution" == UNKNOWN ]] && jq -e '.event==true and .cutoff==0' <<<"$window" >/dev/null;then
          status=AWAITING_EVENT
          blocker='No eligible native event observed since this schedule was enrolled; no completion is overdue'
      fi
      pending_fields=$(ow_pending_fields "$previous_view" "$name" "$NOW" "$progress" "$lastdue" "$pending" "$status" "$eligible") || pending_fields='{}'
      if [[ "$enabled" == true && "$pending" == true ]] && jq -e '.missedEligibleOpportunities>=2' <<<"$pending_fields" >/dev/null;then
          finding "$name: pending work missed two observed eligible opportunities; owning safety guards remain enforced"
      fi
      # Future/malformed evidence remains unknown. An idle vault consumer's
      # invocation is not promoted to successful transfer evidence.
      for tmp in finished started progress count lastdue;do
        [[ "${!tmp}" =~ ^[0-9]+$ ]] || printf -v "$tmp" '%s' 0
      done
      jq -nc --arg name "$name" --arg role "$role" --arg cron "$cron" --argjson facets "$(jq -c '{attemptAt:(.attemptAt//0),copyVerifiedAt:(.copyAt//0),sampleVerifiedAt:(.sampleAt//0),deferralCode:(.deferralCode//"UNKNOWN")}' <<<"$normalized")" --arg scope "$scope" --argjson pendingFields "$pending_fields" --argjson enabled "${enabled:-false}" --arg execution "$execution" --arg status "$status" --arg blocker "$blocker" --argjson finish "$finished" --argjson start "$started" --argjson progress "$progress" --argjson count "$count" --argjson due "$lastdue" --argjson now "$NOW" \
       '$pendingFields+{proofFacets:$facets,proofScope:$scope,name:$name,role:$role,scheduled:$enabled,executionStatus:$execution,producerStatus:$status,lastStartedAt:$start,lastExecutionCompletedAt:$finish,lastUsefulProgressAt:$progress,progressAgeSeconds:(if $progress>0 and $progress<=$now then $now-$progress else null end),blocker:$blocker,consecutiveDeferrals:$count,lastScheduledDueAt:$due,nextEligibleAttempt:(if $role=="backup_restore_drill" and ($enabled|not) then "Delegated to verified vault/media backup sessions; no independent timer" elif ($enabled|not) then "Disabled; no scheduled attempt expected" elif $cron=="boot" then "Next first array start of a boot" else "Next enabled User Scripts run ("+$cron+"); native guards still apply" end),scope:"Execution, producer completion and useful progress are separate; a DEFERRED exit is not proof of completed work"}' >>"$rows" || { rm -f "$rows";return 1; }
    done < <(jq -r '.jobs[]|select(.present)|[.name,.role,(if (.cron // "")=="" then (.frequency // "event") else .cron end),(.enabled|tostring)]|@tsv' "$AUDIT_CATALOG_FILE")
    tmp=$(mktemp "$STATE_DIR/.overdue-view.XXXXXX") || { rm -f "$rows";return 1; }
    jq -s --argjson now "$NOW" '{schema:1,observedAt:$now,work:.}' "$rows" >"$tmp" && mv "$tmp" "$STATE_DIR/reports/overdue-work.json" || { rm -f "$rows" "$tmp";return 1; }
    jq -r '.work[]|.name+" | execution="+.executionStatus+" | work="+.producerStatus+" | progress="+(.lastUsefulProgressAt|tostring)+" | "+.nextEligibleAttempt+"\n  "+.blocker' "$STATE_DIR/reports/overdue-work.json" >"$STATE_DIR/reports/overdue-work.txt.next" && mv "$STATE_DIR/reports/overdue-work.txt.next" "$STATE_DIR/reports/overdue-work.txt"
    rm -f "$rows" "$previous_view"
}

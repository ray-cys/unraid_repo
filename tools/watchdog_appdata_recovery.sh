# The backup owns stop/restart policy. The frequent watchdog only invokes its
# bounded recovery mode and reports the result; it never guesses journal IDs.
APPDATA_RECOVERY_HOLDS='{}'
BACKUP_EXCEPTION_NOTIFY=false
watchdog_appdata_recovery() {
    BACKUP_EXCEPTION_NOTIFY=false;APPDATA_RECOVERY_HOLDS='{}'
    local script="${APPDATA_BACKUP_SCRIPT:-/boot/config/plugins/user.scripts/scripts/backup_cache_appdata/script}" result rc=0 run
    [[ -f "$script" && ! -L "$script" ]] || return 0
    grep -q '^ad_status() {' "$script" && grep -Fq -- '--recovery-status)' "$script" || return 0
    result=$(timeout --kill-after=2 12 /bin/bash "$script" --recovery-status 2>/dev/null) || return 0
    jq -e '.schema==1 and (.present|type)=="boolean"' <<<"$result" >/dev/null || return 0
    jq -e '.present==true' <<<"$result" >/dev/null || return 0
    if jq -e '.status=="invalid"' <<<"$result" >/dev/null;then
      BACKUP_EXCEPTION_NOTIFY=true
      observe monitor:backup-recovery CRITICAL 'Appdata recovery journal invalid; automatic recovery withheld. Existing containers unchanged; inspect the saved recovery record.' 1
      return
    fi
    APPDATA_RECOVERY_HOLDS=$(jq -c '.holds // {}' <<<"$result") || APPDATA_RECOVERY_HOLDS='{}'
    if jq -e '.ownerAlive==true' <<<"$result" >/dev/null;then
      if jq -e '.overdue==true' <<<"$result" >/dev/null;then
        BACKUP_EXCEPTION_NOTIFY=true
        observe monitor:backup-overrun WARNING 'Appdata maintenance exceeded its configured recovery target. Backup continues under its live lease; no forced abort or restart. The next media cycle may be deferred.' 1 || return 1
      fi
      return 0
    fi
    if jq -e '.recoverable==true' <<<"$result" >/dev/null;then
      timeout --signal=TERM --kill-after=5 90 /bin/bash "$script" --recover-containers >"$TMP_DIR/appdata-recovery.json" 2>"$TMP_DIR/appdata-recovery.err" || rc=$?
      result=$(timeout --kill-after=2 12 /bin/bash "$script" --recovery-status 2>/dev/null) || result='{}'
      if jq -e '.ownerAlive==true' <<<"$result" >/dev/null && ((rc==75));then return 0;fi
      if ! jq -e '.schema==1 and .status=="complete"' <<<"$result" >/dev/null;then
        observe monitor:backup-recovery WARNING 'Interrupted appdata maintenance recovery is pending. Only exact backup-owned stops are eligible; Plex readiness, changed/removed identity or the three-start limit can hold recovery. Check the backup recovery status; no archive or ISS transfer was started.' 1 || return 1
      fi
    fi
    if jq -e '.status=="complete" and .interruptedRecovery==true and (.restored|length)>0' <<<"$result" >/dev/null;then
      run=$(jq -r .runId <<<"$result")
      if ! jq -e --arg run "$run" '(.backupRecoveryReported // {})|has($run)' "$STATE_WORK" >/dev/null;then
        mutate --arg run "$run" --argjson now "$NOW" --argjson result "$result" '
          .backupRecoveryReported //= {} | .backupRecoveryReported[$run]=$now |
          .backupRecoveryReported=(.backupRecoveryReported|to_entries|sort_by(.value)|.[-16:]|from_entries) |
          .inventoryOutbox //= {} | .inventoryOutbox[("backup-recovery:"+$run)]={at:$now,kind:"recovery",message:("Appdata maintenance recovered: "+($result.restored|join(", "))+". Exact backup-owned containers verified running; no stopped-by-user container started. This is container recovery, not a successful backup claim.")}' || return 1
      fi
    fi
    APPDATA_RECOVERY_HOLDS=$(jq -c '.holds // {}' <<<"$result") || APPDATA_RECOVERY_HOLDS='{}'
}

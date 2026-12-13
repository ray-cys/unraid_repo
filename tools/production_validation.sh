# Read-only post-release evidence; a pending first production run is not failure.
# One bounded receipt is overwritten. No backup, scan, restart or API mutation.
audit_validation_row() {
    jq -cn --arg version "$1" --argjson enrolled "$2" --arg status "$3" --arg detail "$4" --argjson now "$NOW" \
      '{expectedVersion:$version,enrolledAt:$enrolled,checkedAt:$now,status:$status,detail:$detail}'
}
audit_validation_backup_busy() {
    local record="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}/backup_cache_appdata.json" boot
    [[ -f "$record" ]] || record="$STATUS_DIR/execution/backup_cache_appdata.json"
    [[ -f "$record" && ! -L "$record" ]] || return 1
    boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || return 1
    jq -e '.executionStatus=="RUNNING"' "$record" >/dev/null 2>&1 && audit_execution_worker_active "$record" "$boot"
}
audit_production_validation() {
    local file="$STATE_DIR/receipts/production-validation.json" registry="$STATUS_DIR/deployments.json" saved='{"schema":1,"checks":{}}'
    local role version enrolled row status detail next root artifact source count directory inspected receipt
    [[ ! -L "$file" && ! -L "$registry" ]] || { finding 'Production validation: unsafe evidence path; previous records retained';return; }
    if [[ -e "$file" ]];then
        saved=$(jq -ce --argjson now "$NOW" 'select(.schema==1 and (.checks|type)=="object" and all(.checks[];(.expectedVersion|type)=="string" and (.enrolledAt|type)=="number" and .enrolledAt>=0 and .enrolledAt<=$now+60))' "$file") || { finding 'Production validation: saved evidence invalid; previous record retained';return; }
    fi
    next=$(mktemp "$STATE_DIR/.production-validation.XXXXXX") || return 1
    printf '%s\n' "$saved" >"$next" || return 1
    while IFS= read -r role;do
        if ! audit_script_active "$role";then
            jq --arg role "$role" 'del(.checks[$role])' "$next" >"$next.new" && mv "$next.new" "$next" || return 1
            continue
        fi
        version=$(jq -er --arg role "$role" '.scripts[$role].version|select(type=="string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+$"))' "$registry") || { finding "$role: reviewed release unavailable for production validation";continue; }
        enrolled=$(jq -r --arg role "$role" --arg version "$version" --argjson now "$NOW" '.checks[$role]|if .expectedVersion==$version then .enrolledAt else $now end' "$next")
        if [[ $(jq -r --arg role "$role" --arg version "$version" '.checks[$role].expectedVersion==$version' "$next") != true ]];then
            enrolled=$(jq -r --arg role "$role" --argjson now "$NOW" '.scripts[$role].reviewedAt as $at|if ($at|type)=="number" and $at>0 and $at<=$now then $at else $now end' "$registry")
        fi
        status=$(jq -r --arg role "$role" --arg version "$version" '.checks[$role]|if .expectedVersion==$version then (.status // "WAITING_PRODUCTION_RUN") else "WAITING_PRODUCTION_RUN" end' "$next")
        detail=$(jq -r --arg role "$role" --arg version "$version" '.checks[$role]|if .expectedVersion==$version then (.detail // "Awaiting a new production run") else "Awaiting a new successful production run of the reviewed release; prior evidence remains historical." end' "$next")
        if [[ "$role" == backup_cache_appdata ]];then
            source="${PATH_DISCOVERY_REGISTRY:-$STATUS_DIR/producer-paths.json}"
            if audit_validation_backup_busy;then
                status=DEFERRED;detail='Appdata backup is active; retention count is checked after successful publication, not during a staged handover.'
            elif [[ -f "$source" && ! -L "$source" ]] && jq -e --argjson enrolled "$enrolled" --argjson now "$NOW" '.schema==1 and .producers.backup_cache_appdata.verified==true and (.producers.backup_cache_appdata.observedAt|type)=="number" and .producers.backup_cache_appdata.observedAt>=$enrolled and .producers.backup_cache_appdata.observedAt<=$now+60' "$source" >/dev/null;then
                root=$(jq -r '.producers.backup_cache_appdata.root' "$source");artifact=$(jq -r '.producers.backup_cache_appdata.artifact' "$source")
                if pd_backup_artifact_valid "$root" "$artifact" appdata && grep -Fxq "# script_version=$version" "$artifact/backup_manifest.tsv";then
                    count=0;inspected=0
                    while IFS= read -r -d '' directory;do
                        inspected=$((inspected+1));((inspected<=64)) || break
                        if pd_backup_artifact_valid "$root" "$directory" appdata;then count=$((count+1));fi
                        ((count<2)) || break
                    done < <(find "$root" -mindepth 1 -maxdepth 1 -type d -name 'backup_[0-9]*_[0-9]*' ! -name '*.partial' -print0)
                    if ((count>=2));then status=PASSED;detail='At least two completed appdata generations have valid manifest checksums after a new reviewed-release backup. Archive payload verification remains with the producer and restore drills.'
                    else status=ATTENTION;detail="New reviewed-release appdata backup completed, but only $count manifest-verified generation(s) remain; minimum retention is two.";finding "Appdata retention: $detail";fi
                else status=UNVERIFIED;detail='Fresh producer evidence does not match a valid reviewed-release generation; no retention success claimed.';finding "Appdata retention: $detail";fi
            fi
        elif [[ "$role" == media_integrity_audit ]];then
            receipt="$STATUS_DIR/media_integrity_audit.json"
            if [[ -f "$receipt" && ! -L "$receipt" ]] && jq -e --arg version "$version" --argjson enrolled "$enrolled" --argjson now "$NOW" '.scriptVersion==$version and (.epoch|type)=="number" and .epoch>=$enrolled and .epoch<=$now+60 and .mode=="scan" and .stats.validationOnly!=true and (.stats.budgetSeconds|type)=="number" and .stats.budgetSeconds>=60' "$receipt" >/dev/null;then
                if jq -e 'def measured($k): .stats[$k] as $v|if ($v|type)=="number" and $v>=0 then $v else 0 end; (.status|IN("OK","WARNING")) and .stats.inventoryComplete==true and (.coverage.knownFiles==0 or measured("sampleRangesPassed")>0 or measured("segmentsPassed")>0)' "$receipt" >/dev/null;then
                    status=PASSED
                    detail=$(jq -r '"Current reviewed release completed a bounded production scan: sampled files="+((.stats.sampleFilesPassed // 0)|tostring)+", sample ranges="+((.stats.sampleRangesPassed // 0)|tostring)+", deep ranges="+((.stats.segmentsPassed // 0)|tostring)+", producer status="+.status+". Sample success is not complete-file verification; individual findings remain owned by media integrity."' "$receipt")
                elif [[ $(jq -r .status "$receipt") == DEFERRED ]];then status=DEFERRED;detail="Production scan deferred: $(jq -r '.blocker // .summary' "$receipt")"
                else status=ATTENTION;detail='Current production integrity run failed, inventory is incomplete, or no decode progress was recorded for a nonempty library.';finding "Media integrity production validation: $detail";fi
            fi
        else
            receipt="$STATUS_DIR/execution/$role.json"
            if [[ -f "$receipt" && ! -L "$receipt" ]] && jq -e --arg role "$role" --arg version "$version" --argjson enrolled "$enrolled" --argjson now "$NOW" '.schema==1 and .name==$role and .scriptVersion==$version and (.startedAt|type)=="number" and .startedAt>=$enrolled and .startedAt<=$now+60' "$receipt" >/dev/null;then
                case "$(jq -r .executionStatus "$receipt")" in
                  RUNNING) status=DEFERRED;detail='Current reviewed release is running; no completed outcome inferred.';;
                  COMPLETED)
                    if jq -e '.lastExitCode==0 and (.finishedAt|type)=="number" and .finishedAt>=.startedAt' "$receipt" >/dev/null;then
                        status=PASSED;detail='Current reviewed release completed with exit zero. Execution proof only; native outcomes, payload verification and deferred actions remain owned by the producer.'
                    else status=UNVERIFIED;detail='Execution receipt has inconsistent completion evidence; no successful outcome inferred.';fi;;
                  FAILED) status=ATTENTION;detail='Current reviewed release recorded a failed execution; review the owning producer outcome.';;
                esac
            fi
        fi
        row=$(audit_validation_row "$version" "$enrolled" "$status" "$detail") || return 1
        jq --arg role "$role" --argjson row "$row" --argjson now "$NOW" '.checkedAt=$now|.checks[$role]=$row' "$next" >"$next.new" && mv "$next.new" "$next" || return 1
        ACTIONS+=("Production validation — $role: $status; $detail")
    done < <(jq -r '.scripts|to_entries[]|select(.value.executionEvidenceVersioned==true or .key=="backup_cache_appdata" or .key=="media_integrity_audit")|.key|select(test("^[a-z0-9_]+$"))' "$registry")
    # Removed/deactivated owners do not leave stale validation rows.
    while IFS= read -r role;do
        if ! audit_script_active "$role";then jq --arg role "$role" 'del(.checks[$role])' "$next" >"$next.new" && mv "$next.new" "$next" || return 1;fi
    done < <(jq -r '.checks|keys[]' "$next")
    chmod 600 "$next" && mv "$next" "$file"
}

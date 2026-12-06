# shellcheck shell=bash
# Media mirror drill mode. Parent backup owns waking, ISS lease and notifications.
# No writes to either library. Only the unique local staging tree is removed.
md_validate_plan() {
    [[ -f "$1" && ! -L "$1" && $(stat -c %s "$1") -le 65536 ]] || return 1
    jq -e '
      .schema==1 and (.run|test("^[a-zA-Z0-9_-]{1,80}$")) and
      (.remote|test("^[a-zA-Z0-9_.-]+@[a-zA-Z0-9_.-]+$")) and
      (.lease|test("^[a-zA-Z0-9_-]+$")) and
      ([.maxBytes,.maxFiles,.seconds]|all(type=="number" and floor==.)) and
      .maxBytes>0 and .maxBytes<=34359738368 and .maxFiles>0 and .maxFiles<=4 and
      .seconds>=30 and .seconds<=1800 and
      (.sshOptions|type=="array" and length<=40 and all(.[];type=="string" and length<1024 and (contains("\u0000")|not))) and
      (.jobs|type=="array" and length<=4 and all(.[];
        [.source,.destination]|all(type=="string" and startswith("/mnt/") and
          (test("[\u0000-\u001f]")|not) and (split("/")|all(.!=".." and .!=".")))))' "$1" >/dev/null
}

md_add_detail() {
    detail=$(jq -c --arg path "$1" --arg status "$2" --argjson bytes "${3:-0}" \
      '.+[{source:$path,status:$status,bytes:$bytes}]' <<<"$detail")
}

md_sample_worker() {
    local plan=$1 work=$2 result=$3 remote lease rsh lease_q root dest library path rel before after digest restored size key seen available
    local bytes=0 attempted_bytes=0 attempted_files=0 space_limited=0 verified=0 failures=0 raced=0 candidates=0 source_json candidate_json='[]' detail='[]' row dest_file remote_real sum_file coverage='{}' status reason
    local -a options=() search_roots=()
    md_validate_plan "$plan" || return 1
    remote=$(jq -r .remote "$plan");lease=$(jq -r .lease "$plan")
    mapfile -d '' -t options < <(jq -j '.sshOptions[]+"\u0000"' "$plan")
    printf -v rsh '%q ' ssh "${options[@]}"
    printf -v lease_q '%q' "$lease"
    if [[ -f "$LOG_DIR/receipts/media-coverage.json" ]];then
        coverage=$(jq -ce 'select(type=="object")' "$LOG_DIR/receipts/media-coverage.json") || return 1
    fi
    while IFS= read -r row;do
        root=$(jq -r .source <<<"$row");dest=$(jq -r .destination <<<"$row")
        [[ -d "$root" && ! -L "$root" && $(realpath -e "$root") == "$root" ]] || return 1
        for library in movies series;do
            [[ -d "$root/$library" && ! -L "$root/$library" ]] || continue
            # Randomly choose up to eight title directories without walking the
            # full library. Include flat files; rotate least-recent coverage within
            # this bounded window, balancing movies and series below.
            search_roots=()
            timeout --kill-after=2 15 find "$root/$library" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null |
              sort -z -R | head -z -n 8 >"$work/title-roots" || true
            mapfile -d '' -t search_roots <"$work/title-roots"
            timeout --kill-after=2 15 find "$root/$library" -maxdepth 1 -type f \
              \( -iname '*.mkv' -o -iname '*.mp4' -o -iname '*.avi' -o -iname '*.m4v' -o -iname '*.ts' \) -size +0c -size -"$(jq -r '.maxBytes+1' "$plan")"c -print0 >"$work/flat" 2>/dev/null || true
            if ((${#search_roots[@]}>0));then
                timeout --kill-after=2 15 find "${search_roots[@]}" -type f \
              \( -iname '*.mkv' -o -iname '*.mp4' -o -iname '*.avi' -o -iname '*.m4v' -o -iname '*.ts' \) \
              -size +0c -size -"$(jq -r '.maxBytes+1' "$plan")"c -print0 2>"$work/discovery.err" |
              head -z -n 256 >"$work/nested" || true
            else : >"$work/nested";fi
            cat "$work/flat" "$work/nested" | head -z -n 256 >"$work/candidates" || true
            # A bounded traversal may stop early: sample coverage is never a catalogue claim.
            while IFS= read -r -d '' path;do
                [[ $(realpath -e "$path") == "$path" ]] || continue
                rel=${path#"$root/"};key=$(printf '%s\0%s' "$root" "$rel" | sha256sum);key=${key%% *}
                seen=$(jq -r --arg k "$key" '.[$k] // 0' <<<"$coverage")
                candidate_json=$(jq -c --arg path "$path" --arg dest "$dest/$rel" --arg key "$key" --arg library "$library" --argjson seen "$seen" \
                  '.+[{path:$path,dest:$dest,key:$key,seen:$seen,library:$library}]' <<<"$candidate_json") || return 1
            done <"$work/candidates"
        done
    done < <(jq -c '.jobs[]' "$plan")
    candidates=$(jq length <<<"$candidate_json")
    while IFS= read -r row;do
        ((attempted_files<$(jq -r .maxFiles "$plan"))) || break
        path=$(jq -r .path <<<"$row");dest_file=$(jq -r .dest <<<"$row");key=$(jq -r .key <<<"$row")
        before=$(stat -c '%d:%i:%s:%y:%z' -- "$path") || { raced=$((raced+1));md_add_detail "$path" SOURCE_CHANGED;continue; }
        size=$(stat -c %s -- "$path") || continue
        ((attempted_bytes+size<=$(jq -r .maxBytes "$plan"))) || continue
        available=$(df -B1 --output=avail "$work" | awk 'NR==2 {print $1}')
        ((available>=size+1073741824)) || { space_limited=1;reason='Insufficient isolated staging space (1 GiB reserve)';break; }
        attempted_bytes=$((attempted_bytes+size));attempted_files=$((attempted_files+1))
        # Exact destination identity and shared backup owner checked before reading.
        printf -v dest_file '%q' "$dest_file"
        remote_real=$(timeout --kill-after=3 20 ssh "${options[@]}" "$remote" \
          "test \"\$(cat /run/hubble-iss-backup.lock.owner)\" = $lease_q && test ! -L $dest_file && realpath -e -- $dest_file") || { failures=$((failures+1));md_add_detail "$path" DESTINATION_READ_UNVERIFIED "$size";continue; }
        [[ "$remote_real" == "$(jq -r .dest <<<"$row")" ]] || { failures=$((failures+1));md_add_detail "$path" DESTINATION_IDENTITY_UNVERIFIED "$size";continue; }
        sum_file="$work/source.sha256"
        timeout --kill-after=3 180 sha256sum <"$path" >"$sum_file" || { failures=$((failures+1));md_add_detail "$path" SOURCE_READ_UNVERIFIED "$size";continue; }
        digest=$(cut -d ' ' -f1 "$sum_file")
        source_json=$(jq -r .dest <<<"$row")
        # --protect-args preserves spaces/unicode; there is no deletion option.
        if timeout --kill-after=3 180 rsync -t --protect-args --timeout=45 \
          --rsync-path="test \"\$(cat /run/hubble-iss-backup.lock.owner)\" = $lease_q && rsync" \
          -e "$rsh" -- "$remote:$source_json" "$work/restored.payload" >"$work/rsync.log" 2>&1;then
            bytes=$((bytes+size))
            restored=$(timeout --kill-after=3 180 sha256sum -- "$work/restored.payload") || restored=''
            restored=${restored%% *}
            after=$(stat -c '%d:%i:%s:%y:%z' -- "$path") || after=''
            if [[ "$before" != "$after" ]];then status=SOURCE_CHANGED;raced=$((raced+1))
            elif [[ "$digest" =~ ^[a-f0-9]{64}$ && "$digest" == "$restored" ]];then
                status=VERIFIED;verified=$((verified+1))
                coverage=$(jq -c --arg k "$key" --argjson at "$(date +%s)" '.[$k]=$at|to_entries|sort_by(.value)|reverse|.[0:2048]|from_entries' <<<"$coverage") || return 1
            else status=CHECKSUM_MISMATCH;failures=$((failures+1));fi
        else status=RESTORE_FAILED;failures=$((failures+1));fi
        md_add_detail "$path" "$status" "$size" || return 1
        rm -f -- "$work/restored.payload" || return 1
    done < <(jq -c 'group_by(.library)|map(sort_by(.seen,.path)) as $g | [range(0;([$g[]|length]|max//0)) as $i | $g[] | .[$i]//empty][]' <<<"$candidate_json")
    status=OK;reason=${reason:-'Whole-file restore and SHA-256 comparison passed; bounded sample only'}
    if ((failures>0));then status=FAILED;reason='Restore/read/checksum failure; neither source nor mirror was modified'
    elif ((space_limited>0));then status=UNVERIFIED
    elif ((verified==0||raced>0));then status=UNVERIFIED;reason='No complete stable selection, or source changed during checking; not proof of corruption';fi
    printf '%s\n' "$coverage" >"$work/coverage.json" || return 1
    jq -n --arg run "$(jq -r .run "$plan")" --arg status "$status" --arg reason "$reason" --argjson detail "$detail" \
      --argjson verified "$verified" --argjson bytes "$bytes" --argjson attemptedBytes "$attempted_bytes" --argjson attemptedFiles "$attempted_files" --argjson candidates "$candidates" --argjson raced "$raced" --argjson at "$(date +%s)" \
      '{schema:1,run:$run,status:$status,reason:$reason,verified:$verified,bytes:$bytes,attemptedBytes:$attemptedBytes,attemptedFiles:$attemptedFiles,candidatesObserved:$candidates,sourceChanges:$raced,epoch:$at,files:$detail,scope:"Sampled movies/series only; no full mirror or playback certification"}' >"$result"
}

md_sample_main() (
    local plan=$1 result=$2 work='' pid='' rc=0 tmp run fd stale
    md_validate_plan "$plan" || { printf 'Invalid media drill plan\n' >&2;return 2; }
    mountpoint -q "$VAULT_MOUNT" || { printf 'Media restore sample: vault mount unavailable\n' >&2;return 1; }
    [[ "$DRILL_ROOT" == "$VAULT_MOUNT/"* && $(realpath -m "$DRILL_ROOT") == "$DRILL_ROOT" && ! -L "$DRILL_ROOT" && ! -L "$LOG_DIR" ]] || { printf 'Media restore sample: staging/log path safety validation failed\n' >&2;return 1; }
    [[ "$result" == /* && ! -L "$result" && $(realpath -m "$result") == "$result" ]] || { printf 'Media restore sample: receipt path is not canonical or is a symlink: %s\n' "$result" >&2;return 1; }
    usr_ops_storage_prepare "$LOG_DIR" || return 1
    mkdir -p "$DRILL_ROOT" "$LOG_DIR" "${result%/*}" || return 1
    exec {fd}>"$LOCK_FILE";flock -n "$fd" || { printf 'Restore drill already active\n';return 75; }
    usr_run_log_start "$LOG_DIR" || return 1
    log INFO "Media mirror restore sample started"
    while IFS= read -r -d '' stale;do
        [[ ! -L "$stale" && $(realpath -e "$stale") == "$stale" && -f "$stale/.media-drill-owned" && ! -L "$stale/.media-drill-owned" ]] || continue
        [[ $(cat "$stale/.media-drill-owned") == media-mirror-sample-v1 ]] || continue
        rm -rf -- "$stale" || return 1
    done < <(find "$DRILL_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'media-sample.*' -print0)
    work=$(mktemp -d "$DRILL_ROOT/media-sample.XXXXXX") || return 1
    chmod 700 "$work"
    printf 'media-mirror-sample-v1\n' >"$work/.media-drill-owned" || return 1
    md_cleanup() {
        if [[ -n "$pid" ]];then kill -TERM "$pid" 2>/dev/null || true;wait "$pid" 2>/dev/null || true;fi
        [[ -z "$work" ]] || rm -rf -- "$work"
    }
    trap md_cleanup EXIT
    trap 'exit 143' TERM HUP
    trap 'exit 130' INT
    # Worker reuses this installed script; outer timeout bounds discovery, hashes and copy together.
    timeout --signal=TERM --kill-after=5 "$(jq -r .seconds "$plan")" \
      /bin/bash "${BASH_SOURCE[0]}" --media-mirror-worker "$plan" "$work" "$work/result.json" &
    pid=$!;wait "$pid" || rc=$?;pid=''
    run=$(jq -r .run "$plan")
    tmp=$(mktemp "${result%/*}/.media-drill.XXXXXX") || return 1
    if ((rc==0)) && jq -e --arg run "$run" '.schema==1 and .run==$run' "$work/result.json" >/dev/null 2>&1;then
        cp "$work/result.json" "$tmp" || return 1
        [[ ! -L "$LOG_DIR/receipts/media-coverage.json" ]] || return 1
        mv "$work/coverage.json" "$LOG_DIR/receipts/media-coverage.json" || return 1
    else
        jq -n --arg run "$run" --argjson rc "$rc" --argjson at "$(date +%s)" \
          '{schema:1,run:$run,status:"UNVERIFIED",verified:0,bytes:0,epoch:$at,reason:("Bounded worker did not complete; exit="+($rc|tostring)+"; no corruption claim"),files:[]}' >"$tmp" || return 1
    fi
    chmod 600 "$tmp"
    [[ ! -f "$result" ]] || cp -p "$result" "$result.previous"
    mv "$tmp" "$result" || return 1
    jq -e '.status=="OK"' "$result" >/dev/null
)

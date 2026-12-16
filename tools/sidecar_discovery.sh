# API/state discovery hints never authorize a sidecar move or establish file absence.
# Optional refreshes consult only Unraid's RAM power metadata; action-time proofs
# remain immediate and scoped to the exact cleanup candidate.
mc_optional_sidecar_refresh_allowed() {
    local path="$1" snapshot="$VERIFY_RUNTIME_DIR/${APP_CONTEXT:-unknown}.sidecar-power.json" now temp
    now=$(date +%s)
    if [[ ! -f "$snapshot" ]] || ! jq -e --argjson now "$now" '.schema==1 and .observedAt<=$now and .observedAt>=$now-15' "$snapshot" >/dev/null 2>&1;then
      temp=$(mktemp "$VERIFY_RUNTIME_DIR/.sidecar-power.XXXXXX") || return 1
      if ! php -d auto_prepend_file= -d auto_append_file= /dev/stdin "${MC_NATIVE_DISK_STATE_FILE:-/var/local/emhttp/disks.ini}" "$now" >"$temp" <<'MC_SIDECAR_POWER_PHP'
<?php
[$file,$now]=array_slice($argv,1);$now=(int)$now;$rows=[];$valid=false;
if(is_file($file)&&!is_link($file)&&filesize($file)<=1048576&&filemtime($file)<=$now&&filemtime($file)>=$now-30){
 $raw=@parse_ini_file($file,true,INI_SCANNER_RAW);
 if(is_array($raw))foreach($raw as $key=>$row){$name=trim($key,'"');if(!preg_match('/^[a-z][a-z0-9_-]*$/D',$name)||!is_array($row))continue;
  $rows[$name]=['spundown'=>$row['spundown']??null,'rotational'=>$row['rotational']??null,'status'=>$row['status']??null];
 }
 $valid=count($rows)>0;
}
echo json_encode(['schema'=>1,'observedAt'=>$now,'valid'=>$valid,'disks'=>$rows],JSON_THROW_ON_ERROR),"\n";
MC_SIDECAR_POWER_PHP
      then rm -f "$temp";return 1;fi
      mv "$temp" "$snapshot" || return 1
    fi
    # Pure string classification: never stat a candidate path to locate its disk.
    [[ "$path" == /mnt/* && "$path" != *'/../'* && "$path" != *'//'* ]] 2>/dev/null || return 1
    local location="${path#/mnt/}";location=${location%%/*}
    [[ "$location" =~ ^[a-z][a-z0-9_-]*$ ]] || return 1
    jq -e --arg location "$location" '
      def awake: .status=="DISK_OK" and (.rotational=="0" or (.rotational=="1" and .spundown=="0"));
      select(.schema==1 and .valid==true)|
      if $location=="user" or $location=="user0" then
        [.disks|to_entries[]|select(.key|test("^disk[0-9]+$"))|.value] as $disks|
        ($disks|length)>0 and all($disks[];awake)
      elif $location|test("^disk[0-9]+$") then .disks[$location]!=null and (.disks[$location]|awake)
      else [.disks|to_entries[]|select(.key==$location or (.key|test("^"+$location+"[0-9]+$")))|.value] as $members|
        ($members|length)>0 and all($members[];awake)
      end' "$snapshot" >/dev/null 2>&1
}

mc_sidecar_hint() {
    local key="$1" fingerprint="$2" full_at="$3" api="$4" pending="$5"
    jq -nc --arg key "$key" --arg fingerprint "$fingerprint" --arg api "$api" --argjson at "$full_at" --argjson pending "$pending" \
      '{key:$key,value:{fingerprint:$fingerprint,fullAt:$at,apiFingerprint:$api,optionalRefreshPending:$pending}}' >>"$VERIFY_RUNTIME_DIR/$APP_CONTEXT.sidecar-hints.jsonl"
}

mc_capture_sidecars() {
    local app="$1" path="$2" root="$3" media="$4" key="$5" out="$6" previous current now last pending=false after temp read_state="$WORK_STATE"
    local api='' saved_api='' fingerprint='' usable=false rotating=false refresh=false warm=false
    if [[ -d "${MC_SIDECAR_STATE_DIR:-}" ]];then
      read_state="$MC_SIDECAR_STATE_DIR/$key.json"
      [[ -f "$read_state" ]] || printf '{}\n' >"$read_state"
    fi
    previous=$(mktemp "$VERIFY_RUNTIME_DIR/.sidecar-previous.XXXXXX") || return 1
    jq -c --arg key "$key" '.sidecarManifests[$key] // null' "$read_state" >"$previous" || return 1
    now=$(date +%s)
    last=$(jq -r --arg key "$key" '.performance.entities[$key].fullAt // 0' "$read_state") || return 1
    [[ "$last" =~ ^[0-9]+$ ]] || return 1
    saved_api=$(jq -r --arg key "$key" '.performance.entities[$key].apiFingerprint // ""' "$read_state") || return 1
    fingerprint=$(jq -r --arg key "$key" '.performance.entities[$key].fingerprint // ""' "$read_state") || return 1
    if [[ -n "${MC_POLICY_FINGERPRINT:-}" && -n "${MC_SIDECAR_EVIDENCE:-}" ]];then
      api=$(printf '%s\0' "$app" "$path" "$root" "$media" "$MC_POLICY_FINGERPRINT" "$MC_SIDECAR_EVIDENCE"|sha256sum|cut -d ' ' -f1) || return 1
    fi
    jq -e --arg key "$key" --argjson id "$key" '(.performance.pending[$key]!=null) or (.sidecarManifests[$key].cleanupPending // false) or any(.seriesRetirements[$key],.movieRetirements[$key];(.startedAt // "")!="" and .removedFromArrAt==null and .suppressed!=true) or any((.episodes // {})[]; .seriesId==$id and (.missingRuns // 0)>0) or ((.movies[$key].missingRuns // 0)>0)' "$read_state" >/dev/null && pending=true
    if jq -e --arg path "$path" 'type=="object" and .mediaPath==$path and (.files|type)=="array" and all(.files[];(.relativePath|type)=="string" and (.size|type)=="number" and .size>=0 and (.sha256|test("^[a-f0-9]{64}$")))' "$previous" >/dev/null && [[ "$fingerprint" =~ ^[a-f0-9]{64}$ ]] && ((last>0 && now>=last));then usable=true;fi
    [[ ! -f "${MC_ROTATING_IDS:-/nonexistent}" ]] || ! grep -Fxq -- "$key" "$MC_ROTATING_IDS" || rotating=true
    if [[ "$pending" == false && "$usable" == true && -n "$api" ]];then
      # Enrolling a saved capture is a discovery hint, not a new physical scan.
      if [[ -z "$saved_api" && "$rotating" == false ]] && ((now-last<7*86400));then warm=true;fi
      if [[ "$saved_api" == "$api" || "$warm" == true ]];then
        if [[ "$rotating" == true ]] || ((now-last>=7*86400)) || jq -e --arg key "$key" '.performance.entities[$key].optionalRefreshPending==true' "$read_state" >/dev/null;then refresh=true;fi
        if [[ "$refresh" == false ]] || ! mc_optional_sidecar_refresh_allowed "$path";then
          : >"$out" # Preserve the manifest; no media-directory lookup occurred.
          printf 'reused\napi-skipped\n' >>"$VERIFY_RUNTIME_DIR/$APP_CONTEXT.sidecar-work"
          if [[ "$refresh" == true ]];then printf 'refresh-deferred\n' >>"$VERIFY_RUNTIME_DIR/$APP_CONTEXT.sidecar-work";fi
          if [[ "$warm" == true || "$refresh" == true ]];then mc_sidecar_hint "$key" "$fingerprint" "$last" "$api" "$refresh" || return 1;fi
          rm -f "$previous";return 0
        fi
      fi
    fi
    # Optional capture of a new/changed tracked title can wait for known-awake
    # storage. Pending deletion/retirement work retains its original proof path.
    if [[ "$pending" == false ]] && ! mc_optional_sidecar_refresh_allowed "$path";then
      : >"$out";printf 'refresh-deferred\n' >>"$VERIFY_RUNTIME_DIR/$APP_CONTEXT.sidecar-work"
      rm -f "$previous";return 0
    fi
    local miss=api_or_policy_changed
    if [[ "$pending" == true ]];then miss=pending_work
    elif [[ "$usable" == false ]];then miss=missing_or_unusable_manifest
    elif [[ "$rotating" == true ]];then miss=rotation_refresh
    elif ((now-last>=7*86400));then miss=age_refresh;fi
    printf '%s\n' "$miss" >>"$VERIFY_RUNTIME_DIR/$APP_CONTEXT.sidecar-miss-reasons"
    current=$(mktemp "$VERIFY_RUNTIME_DIR/.sidecar-signature.XXXXXX") || return 1
    touch "$current.started" || return 1
    capture_kodi_sidecars "$app" "$path" "$root" "$media" >"$out" || return 1
    temp=$(mktemp "$VERIFY_RUNTIME_DIR/.sidecar-new.XXXXXX") || return 1
    jq -n --slurpfile files "$out" '{files:$files[0]}' >"$temp" || return 1
    after='';mc_timed_call filesystem mc_sidecar_fingerprint "$path" "$media" "$temp" "$current" && after=$(cat "$current")
    if ! find "$path" \( -type f -o -type d \) -cnewer "$current.started" -print -quit >"$current.changed" || [[ -s "$current.changed" ]];then after='';fi
    [[ "$after" =~ ^[a-f0-9]{64}$ ]] || api=''
    mc_sidecar_hint "$key" "$after" "$now" "$api" false || return 1
    printf 'captured\n' >>"$VERIFY_RUNTIME_DIR/$APP_CONTEXT.sidecar-work"
    rm -f "$temp" "$current" "$current.dirs" "$current.records" "$current.records.paths" "$current.changed" "$current.started" "$previous"
}

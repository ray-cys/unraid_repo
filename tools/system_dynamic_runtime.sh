# Read-only native discovery and bounded measured timing. No schedule/app settings writes.
sd_timing_path() {
    local role="${1:-${OPS_SCRIPT_ID:-}}" root="${SD_TIMING_ROOT:-/mnt/vault/cloud/logs/script}"
    [[ "$role" =~ ^[a-z][a-z0-9_]*$ && "$root" == /* && ! -L "$root/$role" && ! -L "$root/$role/state" ]] || return 1
    printf '%s/%s/state/dynamic-timing.json\n' "${root%/}" "$role"
}
sd_record_timing() (
    local key="$1" duration="$2" rc="${3:-0}" role="${4:-${OPS_SCRIPT_ID:-}}" bytes="${5:-0}" file tmp fd export_fd now
    [[ "$key" =~ ^[A-Za-z0-9_./:-]{1,120}$ && "$duration" =~ ^[0-9]+$ && "$rc" == 0 ]] || return 0
    ((duration>0&&duration<=172800)) || return 0
    [[ "$bytes" =~ ^[0-9]+$ && ${#bytes} -le 16 ]] || return 0
    if [[ -z "${SD_TIMING_ROOT:-}" ]];then
        case "$0" in /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) ;; *) return 0;;esac
        mountpoint -q /mnt/vault || return 0
    fi
    file=$(sd_timing_path "$role") || return 0
    [[ ! -L "$file" ]] || return 0
    mkdir -p "${file%/*}" || return 0
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 0;flock -s -n "$export_fd" || return 0
    exec {fd}>"$file.lock" || return 0;flock -n "$fd" || return 0
    now=$(date +%s);tmp=$(mktemp "${file%/*}/.timing.XXXXXX") || return 0
    if [[ -f "$file" ]] && (( $(stat -c %s "$file")<=524288 ));then cat "$file" >"$tmp";else printf '{"schema":1,"samples":{}}' >"$tmp";fi
    jq -ce --arg key "$key" --argjson bytes "$bytes" --argjson seconds "$duration" --argjson at "$now" '
      select(.schema==1 and (.samples|type)=="object")|.samples[$key]=(((.samples[$key]//[])+[{at:$at,seconds:$seconds,bytes:$bytes,logicalBytesPerSecond:($bytes/$seconds)}])|unique_by(.at)|sort_by(.at)|.[-12:])|
      .samples|=with_entries(.value|=map(select(.at>=$at-7776000 and .at<=$at)))|
      .samples|=with_entries(select(.value|length>0))|.samples|= (to_entries|.[-128:]|from_entries)|.observedAt=$at' "$tmp" >"$tmp.next" && chmod 600 "$tmp.next" && mv "$tmp.next" "$file"
    rm -f "$tmp" "$tmp.next"
    return 0
)
sd_allowance() {
    local key="$1" fallback="$2" floor="$3" ceiling="$4" role="${5:-${OPS_SCRIPT_ID:-}}" file evidence='[]' execution
    file=$(sd_timing_path "$role") || { printf '%s\n' "$fallback";return; }
    if [[ -f "$file" && ! -L "$file" ]] && (( $(stat -c %s "$file")<=524288 ));then
        evidence=$(jq -ce --arg key "$key" --argjson now "$(date +%s)" '[.samples[$key][]?|select((.seconds|type)=="number" and .seconds>0 and .seconds<=172800 and .at>=$now-7776000 and .at<=$now)]' "$file") || evidence='[]'
    fi
    if [[ "$key" == total ]];then
        execution="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}/execution/$role.json"
        if [[ -f "$execution" && ! -L "$execution" ]] && (( $(stat -c %s "$execution")<=262144 ));then
            evidence=$(jq -c --argjson known "$evidence" --arg role "$role" --argjson now "$(date +%s)" '$known + (if .name==$role then [.,.previousRun]|map(select((.executionStatus//.status)=="COMPLETED" and (.lastExitCode//.exitCode)==0 and .finishedAt<=$now and .finishedAt>=$now-7776000 and .durationSeconds>0 and .durationSeconds<=172800)|{at:.finishedAt,seconds:.durationSeconds}) else [] end)|unique_by(.at)' "$execution") || evidence='[]'
        fi
    fi
    jq -nr --argjson rows "$evidence" --argjson fallback "$fallback" --argjson floor "$floor" --argjson cap "$ceiling" '
      (if ($rows|length)>0 then (($rows|map(.seconds)|max)*1.30+30|ceil) else $fallback end) as $measured|
      (if ($rows|length)<3 then [$measured,$fallback]|max else $measured end)|[.,$floor]|max|[.,$cap]|min'
}
sd_freshness() {
    local role="$1" fallback="$2" grace="$3" ceiling="$4" evidence interval allowance
    evidence=$(usr_scripts_schedule_evidence "$role") || evidence='{}'
    interval=$(jq -r 'if .verified==true and .event!=true then .intervalSeconds//0 else 0 end' <<<"$evidence")
    if [[ "$interval" =~ ^[1-9][0-9]*$ ]];then
        allowance=$(sd_allowance total "$grace" 1 "$ceiling" "$role") || allowance=$grace
        ((interval+allowance<ceiling)) && printf '%s\n' "$((interval+allowance))" || printf '%s\n' "$ceiling"
    else printf '%s\n' "$fallback";fi
}
sd_pressure_workers() {
    local maximum="$1" load cores available total
    cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1);read -r load _ </proc/loadavg || load=0
    read -r available total < <(awk '/^MemAvailable:/{a=$2}/^MemTotal:/{t=$2}END{print a+0,t+0}' /proc/meminfo)
    if awk -v l="$load" -v c="$cores" -v a="$available" -v t="$total" 'BEGIN{exit !(l>c*.85 || (t>0&&a/t<.15))}';then printf '%s\n' "$((maximum>1?maximum/2:1))";else printf '%s\n' "$maximum";fi
}
sd_profile() {
    local name="$1" info
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 1
    if declare -F docker_cmd >/dev/null;then info=$(docker_cmd inspect "$name" 2>/dev/null) || return 1
    else info=$(timeout 8 docker inspect "$name" 2>/dev/null) || return 1;fi
    jq -er 'select(length==1)|.[0]|(.Config.Labels["unraid.media.role"]//"") as $label|
      if ($label|IN("sonarr","radarr","sabnzbd","qbittorrent","bazarr","kometa","metafusion","imagemaid","recyclarr","pihole","tautulli","seerr","prowlarr")) then $label
      elif (.Config.Image|test("(?:^|/)(?:plex|plexmediaserver|pms-docker|arch-plex(?:pass)?)(?::|@|$)";"i")) or .Config.Labels["unraid.media.plex"]=="true" then "plex"
      else (.Config.Image|ascii_downcase|capture("(?:^|/)(?<role>sonarr|radarr|sabnzbd|qbittorrent|bazarr|kometa|metafusion|imagemaid|recyclarr|pihole|tautulli|seerr|prowlarr)(?::|@|$)").role) end' <<<"$info"
}
sd_resolve_role() {
    local role="$1" ids info after
    ids=$(timeout 8 docker ps -aq --no-trunc) || return 1;[[ -n "$ids" ]] || return 1
    local -a all;mapfile -t all <<<"$ids";((${#all[@]}<=256)) || return 1
    info=$(timeout 10 docker inspect "${all[@]}") || return 1
    after=$(timeout 8 docker ps -aq --no-trunc) || return 1
    [[ $(sort <<<"$ids") == "$(sort <<<"$after")" ]] || return 1
    jq -er --arg role "$role" --argjson count "${#all[@]}" 'select(length==$count)|[.[]|select(.Config.Labels["unraid.media.role"]==$role or (.Config.Image|test("(?:^|/)"+$role+"(?::|@|$)";"i")))|.Name|ltrimstr("/")]|select(length==1)|.[0]' <<<"$info"
}
sd_appdata_locations() {
    # Only the already-approved appdata/system share names may move to a new native pool.
    local result source stage mount
    result=$(php /dev/stdin "${APPDATA_NATIVE_DOCKER_CONFIG:-/boot/config/docker.cfg}" "${APPDATA_NATIVE_SHARES:-/boot/config/shares}" "$SRC_DIR" "$STAGING_DIR" "${APPDATA_SOURCE_EXPLICIT:-}" "${APPDATA_STAGING_EXPLICIT:-}" <<'SD_APPDATA_PHP'
<?php
try{
 [$file,$shares,$source,$stage,$sourceExplicit,$stageExplicit]=array_slice($argv,1);
 if(!is_file($file)){echo json_encode(['source'=>$source,'stage'=>$stage,'stageMount'=>dirname(dirname(dirname($stage))),'nativeAvailable'=>false]);exit;}
 if(is_link($file)||filesize($file)>1048576)throw new Exception('Native Docker configuration unsafe');
 $c=parse_ini_file($file,false,INI_SCANNER_RAW);$native=rtrim($c['DOCKER_APP_CONFIG_PATH']??'','/');
 if($sourceExplicit===''&&$native!==''){
  if(!preg_match('~^/mnt/([A-Za-z0-9_-]+)/([A-Za-z0-9_.-]+)$~D',$native,$m)||$m[2]!==basename($source))throw new Exception('Native appdata scope differs from approved source');
  if($m[1]==='user'){$f=$shares.'/'.$m[2].'.cfg';if(is_link($f)||!is_file($f))throw new Exception('Appdata share policy unavailable');$s=parse_ini_file($f,false,INI_SCANNER_RAW);$pool=$s['shareCachePool']??'';if(!preg_match('/^[A-Za-z0-9_-]+$/D',$pool)||!in_array($s['shareUseCache']??'', ['yes','prefer','only'],true))throw new Exception('Appdata primary pool unverified');$source='/mnt/'.$pool.'/'.$m[2];}else $source=$native;
 }
 $mount=dirname(dirname(dirname($stage)));
 if($stageExplicit===''&&preg_match('~^/mnt/[A-Za-z0-9_-]+/system/(.+)$~D',$stage,$m)){
  $f=$shares.'/system.cfg';if(is_file($f)&&!is_link($f)){$s=parse_ini_file($f,false,INI_SCANNER_RAW);$pool=$s['shareCachePool']??'';if(preg_match('/^[A-Za-z0-9_-]+$/D',$pool)&&in_array($s['shareUseCache']??'', ['yes','prefer','only'],true)){$mount='/mnt/'.$pool;$stage=$mount.'/system/'.$m[1];}}
 }
 if(str_contains($source,'..')||str_contains($stage,'..'))throw new Exception('Unsafe native path');echo json_encode(['source'=>$source,'stage'=>$stage,'stageMount'=>$mount,'nativeAvailable'=>true]);
}catch(Throwable $e){echo json_encode(['error'=>$e->getMessage()]);exit(1);}
SD_APPDATA_PHP
    ) || return 1
    source=$(jq -er .source <<<"$result");stage=$(jq -er .stage <<<"$result");mount=$(jq -er .stageMount <<<"$result")
    if [[ "$source" != "$SRC_DIR" ]];then
        mountpoint -q "$(dirname "$source")" && [[ -d "$source" && ! -L "$source" ]] || return 1
    fi
    SRC_DIR=$source;STAGING_DIR=$stage
    [[ -n "${APPDATA_STAGING_EXPLICIT:-}" ]] || STAGING_MOUNT_ROOT=$mount
    SRC_NAME=$(basename "$SRC_DIR");STAGED_DIR="$STAGING_DIR/backup_${RUN_STAMP}.staged"
}
sd_native_gap() {
    timeout 8 php /dev/stdin "$1" <<'SD_NATIVE_GAP'
<?php
function sdValues($s,$lo,$hi){$out=[];foreach(explode(',',$s) as $p){if(!preg_match('~^(\*|\d+(?:-\d+)?)(?:/(\d+))?$~D',$p,$m))throw new Exception('Unsupported cron');$step=(int)($m[2]??1);if($step<1)throw new Exception('Cron step');if($m[1]==='*'){[$a,$b]=[$lo,$hi];}elseif(str_contains($m[1],'-'))[$a,$b]=array_map('intval',explode('-',$m[1]));else{$a=(int)$m[1];$b=isset($m[2])?$hi:$a;}if($a<$lo||$b>$hi||$a>$b)throw new Exception('Cron bounds');for($i=$a;$i<=$b;$i+=$step)$out[$i]=true;}return $out;}
try{$f=$argv[1];if(is_link($f)||!is_file($f)||filesize($f)>1048576)throw new Exception('Invalid schedule snapshot');$v=json_decode(file_get_contents($f),true,512,JSON_THROW_ON_ERROR);if(($v['verified']??false)!==true||!is_array($v['events']??null)||count($v['events'])>128)throw new Exception('Unverified schedule');$slots=[];$now=time();foreach($v['events'] as $e){$p=preg_split('/\s+/',trim($e['cron']));if(count($p)!==5)throw new Exception('Cron count');$sets=[];foreach([[0,59],[0,23],[1,31],[1,12],[0,7]] as $i=>[$lo,$hi])$sets[$i]=sdValues($p[$i],$lo,$hi);$zone=new DateTimeZone($e['timezone']??'Asia/Singapore');$date=(new DateTimeImmutable('@'.$now))->setTimezone($zone)->setTime(0,0)->modify('-7 days');for($d=0;$d<22;$d++){$day=$date->modify('+'.$d.' days');$dom=isset($sets[2][(int)$day->format('j')]);$dow=(int)$day->format('w');$weekday=isset($sets[4][$dow])||($dow===0&&isset($sets[4][7]));if(!isset($sets[3][(int)$day->format('n')])||!($p[2]!=='*'&&$p[4]!=='*'?($dom||$weekday):($dom&&$weekday)))continue;foreach(array_keys($sets[1]) as $h)foreach(array_keys($sets[0]) as $m)$slots[$day->setTime($h,$m)->getTimestamp()]=true;}}
 $slots=array_keys($slots);sort($slots);$max=0;$last=0;$next=0;foreach($slots as $i=>$at){if($i)$max=max($max,$at-$slots[$i-1]);if($at<=$now)$last=$at;elseif(!$next)$next=$at;}if($v['events']&&!$max)throw new Exception('No recurring slots');echo json_encode(['verified'=>true,'maxGapSeconds'=>$max,'lastAt'=>$last,'nextAt'=>$next,'disabled'=>!$v['events']]);
}catch(Throwable $e){echo json_encode(['verified'=>false,'detail'=>$e->getMessage()]);exit(1);}
SD_NATIVE_GAP
}
sd_supervise() {
    local started=$(date +%s) rc=0
    usr_ops_supervise "$@" || rc=$?
    if ((rc==0));then
        case "$OPS_SCRIPT_ID" in backup_boot_disk|backup_cache_appdata|backup_media_remote|backup_vault_remote) ;;
          *) sd_record_timing total "$(( $(date +%s)-started ))" 0 || true;;esac
    fi
    return "$rc"
}

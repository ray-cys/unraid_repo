#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="1.19.2"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'system_update_coordinator.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Discover and coordinate approved Docker and plugin updates.
# WORKFLOW: Inventory installed apps/plugins; discover producer backup roots and native
#   schedules; admit bounded work; install and verify approved candidates.
# SAFETY LIMITS: Respect windows, daily limits and active-work guards; retain recovery evidence;
#   no automatic OS install, reboot or database rollback.
# COORDINATION: Use dynamic schedules and maintenance handoffs shared with producers/watchdogs;
#   retire removed inventory after complete observations.
# REFERENCE: docs/script-reference-map.md links CLI commands, settings and workflows.
# END CURRENT OPERATIONAL PURPOSE
# BEGIN SHARED PATH DISCOVERY
pd_backup_artifact_valid() {
    local root="$1" artifact="$2" kind="$3" expected
    [[ "$root" == /*/* && "$artifact" == "$root/"* && "$artifact" != *'/../'* && "$artifact" != */.. && ! -L "$root" && ! -L "$artifact" && $(realpath -m "$root") == "$root" && $(realpath -m "$artifact") == "$artifact" ]] || return 1
    case "$root" in /mnt/user|/mnt/cache|/mnt/vault|/boot|/tmp|/mnt) return 1;;esac
    if [[ "$root" == /mnt/* ]];then
        local actual_mount
        actual_mount=$(findmnt -rn -T "$root" -o TARGET) || return 1
        [[ "$actual_mount" == /mnt/* && ( "$root" == "$actual_mount" || "$root" == "$actual_mount/"* ) ]] || return 1
    fi
    if [[ "$kind" == appdata ]];then
        [[ -f "$artifact/backup_manifest.tsv" && -f "$artifact/backup_manifest.tsv.sha256" && ! -L "$artifact/backup_manifest.tsv" && ! -L "$artifact/backup_manifest.tsv.sha256" ]] &&
        grep -Eq '^[a-fA-F0-9]{64}  backup_manifest.tsv$' "$artifact/backup_manifest.tsv.sha256" &&
        (cd "$artifact" && sha256sum -c --status backup_manifest.tsv.sha256)
    elif [[ "$kind" == boot ]];then
        [[ -f "$artifact" && -f "$artifact.sha256" && ! -L "$artifact.sha256" ]] || return 1
        expected=$(awk 'NR==1 {sub(/^[a-fA-F0-9]+  /,"");print}' "$artifact.sha256")
        [[ "$expected" == "${artifact##*/}" ]] && grep -Eq '^[a-fA-F0-9]{64}  [^/]+$' "$artifact.sha256"
    else return 1;fi
}

pd_backup_root() {
    local role="$1" override="${2:-}" file="${PATH_DISCOVERY_REGISTRY:-${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}/producer-paths.json}" record root artifact kind
    if [[ -n "$override" ]];then printf '%s\n' "$override";return 0;fi
    [[ -f "$file" && ! -L "$file" ]] || { printf 'Verified backup path registry unavailable: %s\n' "$file" >&2;return 1; }
    record=$(jq -ec --arg role "$role" 'select(.schema==1)|.producers[$role]|select(.verified==true and (.root|type)=="string" and (.artifact|type)=="string" and (.kind|IN("appdata","boot")))' "$file") || { printf '%s: producer discovery record missing or invalid\n' "$role" >&2;return 1; }
    root=$(jq -r .root <<<"$record");artifact=$(jq -r .artifact <<<"$record");kind=$(jq -r .kind <<<"$record")
    case "$role:$kind" in backup_cache_appdata:appdata|backup_boot_disk:boot) ;;*) return 1;;esac
    # Retention can remove the previously recorded generation while a newly
    # completed generation is already published in the producer request. Use
    # that exact manifest identity within the enrolled root; never scan guesses.
    if [[ "$kind" == appdata ]];then
        local request="${ISS_REQUEST_FILE:-${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}/iss-backup-request.json}" candidate digest
        if [[ -f "$request" && ! -L "$request" ]];then
            candidate=$(jq -er 'select(.schema==1 and (.completedAt|type)=="number" and .completedAt>0 and (.manifestSha256|type)=="string" and (.manifestSha256|test("^[a-f0-9]{64}$")))|.generation|select(type=="string")' "$request" 2>/dev/null) || candidate=''
            if [[ "$candidate" == "$root"/backup_* && "${candidate##*/}" =~ ^backup_[0-9]{8}_[0-9]{6}$ && $(realpath -e "$candidate" 2>/dev/null) == "$candidate" ]] &&
               pd_backup_artifact_valid "$root" "$candidate" appdata;then
                digest=$(jq -r .manifestSha256 "$request")
                [[ $(sha256sum "$candidate/backup_manifest.tsv"|awk '{print $1}') != "$digest" ]] || artifact="$candidate"
            fi
        fi
    fi
    # Only compact producer evidence is verified, never the archive payload.
    pd_backup_artifact_valid "$root" "$artifact" "$kind" || { printf '%s: recorded backup artifact unavailable or its manifest/checksum is invalid: %s\n' "$role" "$artifact" >&2;return 1; }
    printf '%s\n' "$root"
}
# END SHARED PATH DISCOVERY
# BEGIN SYSTEM DYNAMIC POLICIES
# Bounded measured timing and native role discovery; safety ceilings remain explicit.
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

sd_pressure_workers() {
    local maximum="$1" load cores available total
    cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1);read -r load _ </proc/loadavg || load=0
    read -r available total < <(awk '/^MemAvailable:/{a=$2}/^MemTotal:/{t=$2}END{print a+0,t+0}' /proc/meminfo)
    if awk -v l="$load" -v c="$cores" -v a="$available" -v t="$total" 'BEGIN{exit !(l>c*.85 || (t>0&&a/t<.15))}';then printf '%s\n' "$((maximum>1?maximum/2:1))";else printf '%s\n' "$maximum";fi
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
# END SYSTEM DYNAMIC POLICIES
# BEGIN AUTOMATION EVIDENCE
# shellcheck shell=bash
ae_document_valid() {
    local file="$1" kind="${2:-document}" size
    [[ -f "$file" && ! -L "$file" ]] || return 1
    size=$(stat -c %s "$file") || return 1
    ((size>0 && size<=67108864)) || return 1
    jq -e --arg kind "$kind" '
      type=="object" and
      all(to_entries[]|select(.key|IN("schema","version","epoch","startedAt","finishedAt","completedAt","observedAt"));
        .value==null or ((.value|type)=="number" and (.value|isfinite) and .value>=0)) and
      (if $kind=="arr-state" then all(to_entries[]|select(.key|IN("episodes","movies","seriesRetirements","movieRetirements","sidecarManifests","seriesActions","seasonActions"));(.value|type)=="object") else true end) and
      (if .deferral==null then true else .deferral.schema==1 and (.deferral.code|type)=="string" and (.deferral.eligible|type)=="boolean" end)
    ' "$file" >/dev/null 2>&1
}

ae_checkpoint_guard() {
    local temporary="$1" destination="$2" kind=document
    [[ "$destination" == *.json ]] || return 0
    [[ ! -L "$destination" && ! -L "${destination%/*}" ]] || return 1
    case "${destination##*/}" in sonarr-state.json|radarr-state.json) kind=arr-state;;esac
    ae_document_valid "$temporary" "$kind" || { printf 'State publication held: invalid staged %s; committed state retained.\n' "${destination##*/}" >&2;return 1; }
}

ae_space_receipt() {
    # A bounded explanation, never an instruction to discard protected files.
    local root="$1" need="$2" reserve="$3" destination="$4" owner="$5" available tmp
    [[ "$need" =~ ^[0-9]+$ && "$reserve" =~ ^[0-9]+$ && -d "$root" && ! -L "$destination" ]] || return 1
    available=$(df -PB1 -- "$root" | awk 'NR==2{print $4}') || return 1
    [[ "$available" =~ ^[0-9]+$ ]] || return 1
    mkdir -p "${destination%/*}" || return 1
    tmp=$(mktemp "${destination%/*}/.space.XXXXXX") || return 1
    jq -nc --arg owner "$owner" --arg path "$root" --argjson at "$(date +%s)" --argjson available "$available" --argjson need "$need" --argjson reserve "$reserve" '
      {schema:1,owner:$owner,epoch:$at,path:$path,availableBytes:$available,requiredBytes:($need+$reserve),reserveBytes:$reserve,
       shortfallBytes:([0,$need+$reserve-$available]|max),status:(if $available>=$need+$reserve then "SUFFICIENT" else "SHORTFALL" end),
       protected:"Minimum successful backup generations, pending journals and unresolved recovery evidence remain protected",
       cleanup:"Only existing producer retention, expired partials and bounded log/report policies may reclaim space; no extra deletion authorized"}' >"$tmp" &&
      chmod 600 "$tmp" && mv -f "$tmp" "$destination" || { rm -f "$tmp";return 1; }
}
# END AUTOMATION EVIDENCE
usr_scripts_schedule_evidence() {
    local role="$1" file="${USER_SCRIPTS_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}" tmp window
    tmp=$(mktemp /tmp/user-script-schedule.XXXXXX) || return 1
    if usr_scripts_catalog "$file" "${USER_SCRIPTS_PHYSICAL_ROOT:-$(dirname "$file")/scripts}" >"$tmp";then
        window=$(usr_scripts_due_window "$tmp" "$role" "$(date +%s)" 0 288000) || window='{}'
        jq -c --arg role "$role" --argjson window "$window" '[.jobs[]|select((.role==$role or .name==$role) and .present and .enabled)] |
          if length==1 then .[0]|{verified:true,cron,frequency,event,timezone:"Asia/Singapore",intervalSeconds:(if ($window.lastDue|type)=="number" and ($window.cutoff|type)=="number" then $window.lastDue-$window.cutoff else null end)} else {verified:false,reason:"Enabled schedule missing or ambiguous"} end' "$tmp"
    else printf '{"verified":false,"reason":"Native schedule inventory unavailable"}\n';fi
    rm -f -- "$tmp"
}
# BEGIN REPORT ATTACHMENTS
# Latest-report attachments use the existing mail transport, never system-file edits.
usr_report_notify() (
    local arg native=false rc=0 temp reason message_index=-1 i
    local -a command=("$@")
    for arg in "${command[@]}";do case "$arg" in /usr/local/emhttp/webGui/scripts/notify|/usr/local/emhttp/plugins/dynamix/scripts/notify) native=true;;esac;done
    if [[ "$native" != true ]];then "${command[@]}";return $?;fi
    if ! mountpoint -q /mnt/vault;then "${command[@]}";return $?;fi
    temp=$(mktemp -d /tmp/user-report-email.XXXXXX) || return 1
    trap 'rm -rf -- "$temp"' EXIT
    chmod 700 "$temp"
    printf '%s\0' "${command[@]}" >"$temp/native.args";chmod 600 "$temp/native.args"
    usr_report_program >"$temp/delivery.php" || return 1
    timeout --signal=TERM --kill-after=5 35 php "$temp/delivery.php" send "$OPS_SCRIPT_ID" "/mnt/vault/cloud/logs/script/$OPS_SCRIPT_ID" "$USR_REPORT_FILE" "$temp/native.args" "${OPS_RUN_ID:-${RUN_ID:-${RUN_STAMP:-$$}}}" "$temp/queued-id" 2>"$temp/error" || rc=$?
    if ((rc==0));then return 0;fi
    if [[ -f "$temp/queued-id" ]];then
        local queued_id root="/mnt/vault/cloud/logs/script/$OPS_SCRIPT_ID/state/notification-delivery"
        queued_id=$(cat "$temp/queued-id")
        if [[ "$queued_id" =~ ^[a-f0-9]{64}$ ]] && { [[ -f "$root/pending/$queued_id/record.json" ]] || jq -e --arg id "$queued_id" '.id==$id and .status=="email_accepted"' "$root/latest.json" >/dev/null 2>&1; };then
            printf 'Report email is owned by the durable delivery queue; no native email replay performed.\n' >&2
            return 0
        fi
    fi
    # Once a message owns a durable snapshot, the PHP helper retains retry
    # ownership. Code 72 means no attachment email was submitted: native fallback.
    if ((rc==72));then
        reason="Attachment unavailable; summary sent through Unraid. Latest local report: $USR_REPORT_FILE"
        for ((i=0;i<${#command[@]};i++));do [[ "${command[$i]}" != -m ]] || message_index=$((i+1));done
        if ((message_index>=0));then command[$message_index]+=$'\n\n'"$reason";else command+=(-m "$reason");fi
        "${command[@]}";return $?
    fi
    cat "$temp/error" >&2
    return "$rc"
)


# Publish a bounded outcome TXT and matching local detail without mail/API calls.
# Raw detail follows the existing report lifetime; preview leaves no sidecar.
usr_report_format_file() (
    local report="$1" logical="${2:-$1}" preview="${3:-false}" temp next detail_next=''
    [[ -f "$report" && ! -L "$report" ]] || return 1
    [[ "$logical" == *.txt ]] || return 1
    [[ ! -L "$logical.details.json" ]] || return 1
    temp=$(mktemp -d /tmp/user-report-format.XXXXXX) || return 1
    trap 'rm -rf -- "$temp";rm -f -- "${next:-}" "${detail_next:-}"' EXIT
    usr_report_program >"$temp/format.php" || return 1
    local location="${logical%/*}/ (matching .txt.details.json file)" detail="$temp/detail.json"
    [[ "$preview" != true ]] || { location='';detail=''; }
    timeout --kill-after=5 20 php "$temp/format.php" format "$report" "$OPS_SCRIPT_ID" "$location" "$detail" >"$temp/report.txt" || return $?
    [[ -s "$temp/report.txt" && $(stat -c %s "$temp/report.txt") -le 921600 ]] || return 1
    next=$(mktemp "${report%/*}/.outcome-report.XXXXXX") || return 1
    if [[ -f "$detail" ]];then
        detail_next=$(mktemp "${logical%/*}/.report-detail.XXXXXX") || return 1
        cat "$detail" >"$detail_next" && chmod 600 "$detail_next" && touch --reference="$report" "$detail_next" && mv -f -- "$detail_next" "$logical.details.json" || return 1
    fi
    cat "$temp/report.txt" >"$next" && chmod --reference="$report" "$next" && touch --reference="$report" "$next" && mv -f -- "$next" "$report"
)

usr_report_program() {
    cat <<'USR_REPORT_PHP'
<?php
/* Attachment transport for embedded User Scripts. No system/configuration writes. */
const UR_REPORT_SCRIPTS=['backup_health_audit','media_health_monitor','media_cleanup','media_integrity_audit','media_plex_dbrepair','media_stack_report','system_update_coordinator'];
const UR_REPORT_LIMIT=921600;
function ur_atomic($path,$data){$tmp=tempnam(dirname($path),'.delivery-');if($tmp===false)throw new RuntimeException('Delivery staging unavailable');try{if(file_put_contents($tmp,$data)===false||!chmod($tmp,0600)||!rename($tmp,$path))throw new RuntimeException('Delivery state publication failed');}finally{if(is_file($tmp))unlink($tmp);}}
function ur_json($path,$data){ur_atomic($path,json_encode($data,JSON_UNESCAPED_SLASHES|JSON_UNESCAPED_UNICODE|JSON_THROW_ON_ERROR)."\n");}
function ur_read($path){if(is_link($path)||!is_file($path))throw new RuntimeException('Delivery record unavailable');return json_decode(file_get_contents($path),true,512,JSON_THROW_ON_ERROR);}
function ur_redact($text){
 $text=preg_replace('/[\x{1F000}-\x{1FAFF}\x{2600}-\x{27BF}\x{FE0F}\x{200D}]/u','',$text);
 $text=preg_replace('/((?:X-Api-Key|X-Plex-Token|api[_ -]?key|password|auth[_ -]?token|secret)\s*[=:]\s*[\x22\x27]?)[A-Za-z0-9+\/_=-]+/i','$1[REDACTED]',$text);
 $text=preg_replace('/(Authorization:\s*(?:Bearer|Basic)\s+)\S+/i','$1[REDACTED]',$text);
 $text=preg_replace('#(https?://)[^/\s:@]+:[^/\s@]+@#i','$1[REDACTED]@',$text);
 return preg_replace('/([?&](?:token|apikey|api_key|auth|access_token|X-Plex-Token)=)[^&\s]+/i','$1[REDACTED]',$text);
}
function ur_parse($args){
 $index=false;foreach($args as $i=>$v)if(in_array($v,['/usr/local/emhttp/webGui/scripts/notify','/usr/local/emhttp/plugins/dynamix/scripts/notify'],true)){$index=$i;break;}
 if($index===false)throw new RuntimeException('Native notifier not recognised');
 $out=['index'=>$index,'event'=>'Unraid Status','subject'=>'User Scripts report','description'=>'','message'=>'','importance'=>'normal','recipients'=>'','test'=>false,'severityIndex'=>null];
 $keys=['-e'=>'event','-s'=>'subject','-d'=>'description','-m'=>'message','-i'=>'importance','-r'=>'recipients'];
 for($i=$index+1;$i<count($args);$i++){if(isset($keys[$args[$i]])){if(!isset($args[$i+1]))throw new RuntimeException('Incomplete notification options');$key=$keys[$args[$i]];$out[$key]=$args[++$i];if($key==='importance')$out['severityIndex']=$i;}elseif($args[$i]==='-t')$out['test']=true;}
 $parts=explode(' ',trim($out['importance']));$out['importance']=$parts[0];$out['override']=isset($parts[1])&&ctype_digit($parts[1])?(int)$parts[1]:null;
 if(!in_array($out['importance'],['normal','warning','alert'],true))throw new RuntimeException('Notification severity unsupported');return $out;
}
function ur_config($native){
 $source=file_get_contents($native);
 foreach(['$overrule = strtok','($entity & 2)','$notify[$importance]'] as $marker)if(strpos($source,$marker)===false)throw new RuntimeException('Native channel routing changed');
 $GLOBALS['docroot']='/usr/local/emhttp';require_once '/usr/local/emhttp/webGui/include/Wrappers.php';$cfg=parse_plugin_cfg('dynamix',true);
 if(!isset($cfg['ssmtp'],$cfg['notify']))throw new RuntimeException('Native notification settings unavailable');return $cfg;
}
function ur_addresses($value){$list=preg_split('/[\s,;]+/',trim($value),-1,PREG_SPLIT_NO_EMPTY);if(!$list)throw new RuntimeException('No email recipient configured');foreach($list as $a)if(!filter_var($a,FILTER_VALIDATE_EMAIL))throw new RuntimeException('Configured email address unsupported');return implode(', ',$list);}
function ur_header($s){if(preg_match('/[\r\n\x00]/',$s))throw new RuntimeException('Invalid email header');return $s;}
function ur_subject($s){ur_header($s);$words=[];$chunk='';foreach(preg_split('//u',$s,-1,PREG_SPLIT_NO_EMPTY) as $ch){if(strlen($chunk.$ch)>39){$words[]='=?UTF-8?B?'.base64_encode($chunk).'?=';$chunk='';}$chunk.=$ch;}if($chunk!=='')$words[]='=?UTF-8?B?'.base64_encode($chunk).'?=';return implode("\r\n ",$words);}
// Presentation is applied only to a MIME email with a validated current report.
// Original notices, reports and operational delivery IDs remain unchanged.
function ur_email_body($message){
 $lines=[];$blank=false;
 foreach(preg_split('/\r\n|\r|\n/',$message) as $line){
  $trim=trim($line);
  if($trim===''){if(!$blank&&$lines)$lines[]='';$blank=true;continue;}
  $blank=false;
  // Commands and explicit recovery instructions may require their exact path.
  $instruction=preg_match('~^(?:[-*]\s*)?(?:sudo\b|(?:/bin/)?bash\b|docker\b|ssh\b|rsync\b|\$\s|```)|(?:recovery (?:command|instructions))\s*:|(?:next step|recommended next step|required action)\s*:.*?\b(?:run|execute|restore|copy|edit)\b~i',$trim);
  if(!$instruction){
   if(preg_match('~^(?:Reference|Ack ID|Download ID|State|Log|Wrapper log|Container log|Run report|Full report|Detailed report|Details|Report|Index|Current index|Full receipt|Media path|Observed/queued|Collected(?: for delivery)?|Queued|Monitor schedule|Runtime)\s*:~i',$trim))continue;
   // Drop report-storage Browse links; retain application links and commands.
   if(preg_match('~^https?://\S*/(?:Main|Shares)/Browse\?~i',$trim)&&preg_match('~(?:logs|reports|state)(?:%2[fF]|/)~',$trim))continue;
   $line=preg_replace('~(?:file://)?/mnt/(?:vault|user)/cloud/logs/script/[^\s;,)]+~','[attached report]',$line);
   $line=preg_replace('~/(?:mnt/vault/backup|mnt/user/backup)/system_updates/[^\s;,)]+~','[recovery evidence in attached report]',$line);
   if(preg_match('~^Last checked:\s*(.+)$~',$trim,$m))$line='Last checked: '.basename($m[1]);
  }
  $line=preg_replace('~^(\s*)(?:Recommended next step|Required action):~i','$1Next step:',$line);
  $headings=['WHAT NEEDS ATTENTION'=>'Needs attention','NEEDS ATTENTION'=>'Needs attention','UPDATED SUCCESSFULLY'=>'Completed','WAITING FOR AUTOMATIC RETRY'=>'Waiting','VERIFICATION IN PROGRESS'=>'Waiting for verification','COMPLETED'=>'Completed','WAITING'=>'Waiting'];
  if(isset($headings[strtoupper(trim($line))]))$line=$headings[strtoupper(trim($line))];
  $lines[]=rtrim($line);
 }
 return rtrim(implode("\n",$lines))."\n\nDetails: see attached report.\n";
}

function ur_mime($record,$report,$cfg){
 $p=$record['notice'];$smtp=$cfg['ssmtp'];$to=ur_addresses($p['recipients']!==''?$p['recipients']:(string)($smtp['RcptTo']??''));$from=ur_addresses((string)($smtp['root']??''));
 $boundary='=_unraid_report_'.$record['id'];$body=ur_email_body($p['message']);
 if($record['attempts']>1)$body.='Delivery note: retry '.$record['attempts'].'; report captured '.date(DATE_RFC2822,$record['queuedAt']).".\n";
 if(isset($record['nativeError']))$body.='Notification channel: '.$record['nativeError'].".\n";
 $headers=['MIME-Version: 1.0','Date: '.date(DATE_RFC2822),'Message-ID: <'.$record['id'].'@unraid-user-scripts>','From: '.ur_header($from),'Reply-To: '.ur_header($from),'Content-Type: multipart/mixed; boundary="'.$boundary.'"'];
 if(in_array($p['importance'],['warning','alert'],true)&&($smtp['SetEmailPriority']??'')==='True')$headers[]='X-Priority: 1';
 $mime="--$boundary\r\nContent-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n".chunk_split(base64_encode(ur_redact($body)),76,"\r\n");
 $mime.="--$boundary\r\nContent-Type: text/plain; charset=UTF-8; name=\"{$record['attachmentName']}\"\r\nContent-Disposition: attachment; filename=\"{$record['attachmentName']}\"\r\nContent-Transfer-Encoding: base64\r\n\r\n".chunk_split(base64_encode($report),76,"\r\n")."--$boundary--\r\n";
 return [$to,ur_subject((string)($smtp['Subject']??'').$p['subject']),$mime,implode("\r\n",$headers)];
}
function ur_native_args($record,$route){$args=$record['args'];$p=$record['notice'];$value=$p['importance'].' '.($route&~2);if($p['severityIndex']!==null)$args[$p['severityIndex']]=$value;else{$args[]='-i';$args[]=$value;}return $args;}
function ur_exec($args){$p=proc_open($args,[0=>['file','/dev/null','r'],1=>['file','/dev/null','a'],2=>['file','/dev/null','a']],$pipes);return is_resource($p)?proc_close($p):1;}
function ur_directory($root){
 foreach([$root,$root.'/state'] as $p)if(!is_dir($p)||is_link($p))throw new RuntimeException('Required script storage unavailable');
 $queue=$root.'/state/notification-delivery';foreach([$queue,$queue.'/pending'] as $p){if(is_link($p))throw new RuntimeException('Unsafe delivery storage');if(!is_dir($p)&&!mkdir($p,0700))throw new RuntimeException('Delivery storage unavailable');}return $queue;
}
function ur_queue($owner,$root,$reportPath,$args,$context,$cfg,$test=false){
 if(!in_array($owner,UR_REPORT_SCRIPTS,true))throw new RuntimeException('Script attachment policy unavailable');
 if(!$test&&$root!=='/mnt/vault/cloud/logs/script/'.$owner)throw new RuntimeException('Unexpected script delivery root');
 $notice=ur_parse($args);$route=$notice['test']?2:($notice['override']??(int)($cfg['notify'][$notice['importance']]??0));
 if(($route&2)===0)return ['nativeOnly'=>true,'args'=>$args];
 if(is_link($reportPath)||!is_file($reportPath)||realpath($reportPath)!==$reportPath||strpos($reportPath,$root.'/reports/')!==0||strtolower(pathinfo($reportPath,PATHINFO_EXTENSION))!=='txt')throw new RuntimeException('Latest TXT report unavailable or outside report storage');
 $size=filesize($reportPath);if($size===false||$size===0||$size>UR_REPORT_LIMIT)throw new RuntimeException('Latest report is empty or exceeds the 900 KiB attachment limit');
 $report=file_get_contents($reportPath);if(!is_string($report)||strlen($report)===0||strlen($report)>UR_REPORT_LIMIT)throw new RuntimeException('Report changed or became unreadable during snapshot');if(!preg_match('//u',$report))throw new RuntimeException('Latest report is not readable UTF-8 text');$report=ur_redact($report);
 // Validate configured addresses before suppressing native email.
 ur_addresses($notice['recipients']!==''?$notice['recipients']:(string)($cfg['ssmtp']['RcptTo']??''));ur_addresses((string)($cfg['ssmtp']['root']??''));
 $queue=ur_directory($root);$id=hash('sha256',$owner."\0".$context."\0".json_encode($args)."\0".hash('sha256',$report));$path="$queue/pending/$id";
 if(is_link($path))throw new RuntimeException('Unsafe pending delivery');
 if(is_file($queue.'/latest.json')){$latest=ur_read($queue.'/latest.json');if(($latest['id']??'')===$id&&($latest['status']??'')==='email_accepted')return ['alreadyAccepted'=>true,'nativeOnly'=>false];}
 if(!is_dir($path)){
  $count=0;$bytes=0;foreach(glob($queue.'/pending/*/record.json') as $r){$count++;$bytes+=filesize(dirname($r).'/report.txt');}
  if($count>=20||$bytes+strlen($report)>8388608)throw new RuntimeException('Attachment queue is full; existing pending messages retained');
  $staging=$queue.'/.pending-'.bin2hex(random_bytes(8));if(!mkdir($staging,0700))throw new RuntimeException('Queue staging unavailable');
  $record=['schema'=>1,'id'=>$id,'owner'=>$owner,'queuedAt'=>time(),'lastAttemptAt'=>0,'attempts'=>0,'nativeSubmitted'=>false,'route'=>$route,'notice'=>$notice,'args'=>$args,'attachmentName'=>preg_replace('/[^A-Za-z0-9._-]/','_',basename($reportPath)),'sha256'=>hash('sha256',$report)];
  ur_atomic($staging.'/report.txt',$report);ur_json($staging.'/record.json',$record);if(!rename($staging,$path))throw new RuntimeException('Delivery queue publication failed');ur_json($queue.'/latest.json',['schema'=>1,'id'=>$id,'status'=>'email_queued','queuedAt'=>time(),'attachmentName'=>$record['attachmentName']]);
 }
 return ['path'=>$path,'queue'=>$queue,'nativeOnly'=>false];
}
function ur_attempt($path,$cfg,$native='ur_exec',$sender=null){
 $r=ur_read($path.'/record.json');$queue=dirname(dirname($path));if(($r['schema']??0)!==1||basename($path)!==($r['id']??''))throw new RuntimeException('Invalid pending email record');
 if(($r['emailPhase']??'')==='accepted'){if(is_file($path.'/report.txt'))unlink($path.'/report.txt');unlink($path.'/record.json');rmdir($path);return true;}
 if(in_array($r['emailPhase']??'',['uncertain','oversized'],true))return false;
 if(($r['emailPhase']??'')==='submitting'&&$r['lastAttemptAt']<=time()-300){$r['emailPhase']='uncertain';ur_json($path.'/record.json',$r);ur_json($queue.'/latest.json',['schema'=>1,'status'=>'email_uncertain','id'=>$r['id'],'observedAt'=>time(),'reason'=>'Interrupted SMTP submission; no blind replay']);$native([$r['args'][$r['notice']['index']],'-i','alert','-s','User Scripts report delivery','-d','Email submission outcome unverified','-m','Finding: Attachment email submission was interrupted; its acceptance is unknown. Action taken: Frozen report retained and automatic replay paused to avoid duplicates. Next step: Check the inbox and SMTP delivery evidence before retrying. Reference: '.$r['id']]);return false;}
 if(!$r['notice']['test']&&(((int)($cfg['notify'][$r['notice']['importance']]??0))&2)===0){ur_json($queue.'/latest.json',['schema'=>1,'status'=>'email_paused_by_policy','id'=>$r['id'],'observedAt'=>time()]);return false;}
 if($r['lastAttemptAt']>time()-300)return false;
 $r['lastAttemptAt']=time();$r['attempts']++;ur_json($path.'/record.json',$r);
 if(!$r['nativeSubmitted']&&!$r['notice']['test']){
  // Record native submission separately so an email retry does not repeat UI/push.
  $rc=$native(ur_native_args($r,$r['route']));if($rc!==0){$r['nativeError']='Native notification channel returned nonzero; email delivery remains independent';}else{$r['nativeSubmitted']=true;}ur_json($path.'/record.json',$r);
 }
 $report=file_get_contents($path.'/report.txt');if(hash('sha256',$report)!==$r['sha256'])throw new RuntimeException('Pending attachment checksum mismatch');
 if(strlen($report)>UR_REPORT_LIMIT){$r['emailPhase']='oversized';ur_json($path.'/record.json',$r);ur_json($queue.'/latest.json',['schema'=>1,'status'=>'email_oversized_held','id'=>$r['id'],'reason'=>'Older immutable report exceeds the current 900 KiB cap; retained for review']);return false;}
 $mail=ur_mime($r,$report,$cfg);$r['emailPhase']='submitting';ur_json($path.'/record.json',$r);$accepted=$sender?$sender(...$mail):mail(...$mail);
 if(!$accepted){$r['emailPhase']='pending';$r['lastError']='Mail transport did not accept the attachment email';if($r['attempts']>=3&&$r['queuedAt']<=time()-3600&&!($r['deliveryAlertSubmitted']??false)){$r['deliveryAlertSubmitted']=true;ur_json($path.'/record.json',$r);$native([$r['args'][$r['notice']['index']],'-i','alert','-s','User Scripts report delivery','-d','Report email delivery remains pending','-m','Finding: The mail transport has rejected a queued report for over one hour. Action taken: Report snapshot retained; bounded retries continue. Next step: Check Unraid email settings and SMTP availability. Reference: '.$r['id']]);}ur_json($path.'/record.json',$r);ur_json($queue.'/latest.json',['schema'=>1,'status'=>'email_pending','id'=>$r['id'],'observedAt'=>time(),'attempts'=>$r['attempts']]);return false;}
 $r['emailPhase']='accepted';$r['emailAcceptedAt']=time();ur_json($path.'/record.json',$r);
 ur_json($queue.'/latest.json',['schema'=>1,'status'=>'email_accepted','id'=>$r['id'],'acceptedAt'=>time(),'attempts'=>$r['attempts'],'attachmentName'=>$r['attachmentName'],'attachmentSha256'=>$r['sha256'],'attachmentBytes'=>strlen($report),'nativeSubmitted'=>$r['nativeSubmitted']]);
 unlink($path.'/report.txt');unlink($path.'/record.json');rmdir($path);return true;
}
// Reporting only: never infer import, recovery, disposal or item identity proof.
function ur_short($value,$bytes=480){
 $s=preg_replace('/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/u','',(string)$value);$s=trim(preg_replace('/\s+/u',' ',$s));if(strlen($s)<=$bytes)return $s;
 $s=substr($s,0,$bytes-38);while($s!==''&&!preg_match('//u',$s))$s=substr($s,0,-1);
 return $s.' [shortened; full detail local]';
}
function ur_report_records($text,$owner){
 $records=[];$current=null;$parent='';$section='';$prototype=null;$contexts=[];
 $finish=function()use(&$records,&$current){if($current!==null){$empty=!$current['problem']&&!$current['action']&&!$current['result']&&!$current['facts']&&!$current['next'];if(!$empty||!in_array($current['app'],['Sonarr','Radarr'],true))$records[]=$current;}$current=null;};
 $new=function($title,$app,$status='')use(&$current){if(preg_match('/^(?:CURRENT|OTHER ACTIVE|Backup evidence)/i',$status))$status='';$current=['title'=>$title,'category'=>$title,'app'=>$app,'status'=>$status,'problem'=>[],'action'=>[],'result'=>[],'next'=>[],'refs'=>[],'facts'=>[],'library'=>'','entity'=>'','scopes'=>[],'classification'=>''];};
 foreach(explode("\n",str_replace(["\r\n","\r"],"\n",$text)) as $line){
  $s=trim($line);if($s==='')continue;
  if(preg_match('/^(?:RECOVERY LOCATIONS|Technical references|TORRENT MOVEMENT|PROGRESS|CURRENT ACTIVE FINDINGS|OTHER ACTIVE FINDINGS|CURRENT DELIVERY|Backup evidence|What needs attention|Needs attention|Completed|Waiting|UPDATED SUCCESSFULLY|WAITING FOR AUTOMATIC RETRY|VERIFICATION IN PROGRESS|NEEDS ATTENTION)(?: \([^)]*\))?:?$/i',$s)){
   $finish();$prototype=null;$section=$s;
   if(preg_match('/PROGRESS|TORRENT MOVEMENT/i',$s))$contexts[]=$s;
   continue;
  }
  if(preg_match('/^(?:\d+\.\s*)?(?:- )?\[([^]]+)\]\s*(.*)$/u',$s,$m)&&!in_array(strtoupper($m[1]),['WARNING','ERROR','INFO','CRITICAL','OK','FAILED'],true)){
   $finish();$prototype=null;$new($m[2]!==''?$m[2]:$m[1],$m[1],$section);$parent=$m[2];continue;
  }
  if(preg_match('/^(S\d+E\d+) — (.+)$/u',$s,$m)&&$parent!==''){
   $app=$current['app']??($prototype['app']??'Sonarr');$finish();$new($parent,$app,$m[2]);$current['scopes'][]=$m[1];continue;
  }
  if(in_array($s,['Affected items (individual evidence):','Affected items:'],true)&&$current!==null){$prototype=$current;$current=null;continue;}
  if($prototype!==null&&str_starts_with($s,'- ')){
   $finish();$current=$prototype;$label=preg_replace('/;\s*reference=.*$/i','',substr($s,2));$current['title']=$label;$current['refs']=[];$current['entity']='';
   // A scoped child inherits its explicit parent; an episode code is not a title.
   if(in_array($current['app'],['Sonarr','Radarr'],true)&&preg_match('/^S[0-9]+E[0-9]+$/',$label)){
    $current['title']=preg_replace('/ \| (?:Needs attention|Waiting|Completed).*$/i','',$prototype['title']);$current['scopes'][]=$label;
    if(preg_match('/ \| (Needs attention|Waiting|Completed)/i',$prototype['title'],$state))$current['status']=$state[1];
   }
   continue;
  }
  if(preg_match('/^(?:RECOVERY LOCATIONS|Technical references)/i',$section))continue;
  if($owner==='system_update_coordinator'&&str_starts_with($s,'- ')){
   $finish();$new(substr($s,2),'Updates',$section);continue;
  }
  if($owner==='backup_health_audit'&&str_starts_with($s,'- ')){
   $finish();$p=explode(': ',substr($s,2),2);$new($p[0],'Backup audit',$section);
   if(strcasecmp($section,'Backup evidence')===0){$current['problem'][]='Backup protection evidence reviewed.';$current['result'][]=$p[1]??'Evidence recorded without a result.';}
   else $current['problem'][]=$p[1]??$p[0];
   continue;
  }
  if(preg_match('/^(Period|Host|Run|Coverage|Collection coverage|Verification scope|Sample coverage|Files inspected this run|Integrity sampling|Integrity coverage|Last checked|Last attempted file|Reported|Finished|Duration|Logical destination change|Completed transfers|Media root|MetaFusion actionable findings|MetaFusion native findings|Media health current issues|Media-container updates|Cleanup sampled seven-day):/i',$s)){
   $contexts[]=ur_short($s,360);if($current===null)continue;
  }
  if(preg_match('/^Needs attention:\s*([0-9]+)$/i',$s)){$contexts[]=$s;continue;}
  if($current===null&&preg_match('/^Needs attention:\s*(.+)$/i',$s,$m)){$new('Operational finding',str_replace('_',' ',$owner),'ATTENTION');$current['problem'][]=$m[1];continue;}
  if($current===null){
   if(preg_match('/partial|unverified|coverage|not.*(?:certif|prove)|no current findings|^.*(?:—|audit:) (?:OK|WARNING|FAILED)/i',$s))$contexts[]=ur_short($s,360);
   continue;
  }
  if(preg_match('/^Classification: ([^;]+); severity: (.+)$/',$s,$m)){$current['classification']=$m[1];$current['status'].=' '.$m[2];continue;}
  if(preg_match('/^(?:Library): (.*?)(?:; item: (.*))?$/u',$s,$m)){$current['library']=$m[1];if(!empty($m[2]))$current['title']=$m[2];continue;}
  if(preg_match('/^(Item): (.+)$/u',$s,$m)){$current['title']=$m[2];continue;}
  if(preg_match('/^Entity reference: (.+)$/',$s,$m)){$current['entity']=$m[1];continue;}
  if(preg_match('/^(?:Reference|Finding ID|Issue ID|Ack ID): (.+)$/',$s,$m)){$current['refs'][]=$m[1];continue;}
  if(preg_match('/^(?:Problem|Finding|Message|Reason|Condition|Arr detail|Database checks|Current findings):\s*(.*)$/u',$s,$m)){$current['problem'][]=preg_match('/^Import reasons: Status message:.*: MANUAL \[WARNING\]/',$m[1])?'Arr requires manual import review; a specific cause was not supplied in this notice.':$m[1];continue;}
  if(preg_match('/^(?:Action taken|Action|Maintenance|Actions):\s*(.*)$/u',$s,$m)){$current['action'][]=$m[1];continue;}
  if(preg_match('/^(?:Result|Current outcome|Final state|Plex status|Status):\s*(.*)$/u',$s,$m)){$current['result'][]=$m[1];$current['status'].=' '.$m[1];continue;}
  if(preg_match('/^(?:Next step|Next action|Recommended next step|Recommended action|Required action):\s*(.*)$/u',$s,$m)){$current['next'][]=$m[1];continue;}
  if(preg_match('/^(?:Quarantined|Purged|Removed|Unmonitored|Applied|Updated|Repaired|Sidecars quarantined:|Arr entries removed:|Download quarantine:|Permanent purge:|Expired backup files:)/i',$s)){$current['action'][]=$s;continue;}
  if(preg_match('/^Update verified at /i',$s))$current['action'][]='Native update and follow-up verification completed.';
  if(preg_match('/^(?:Update verified|Application version:|Image rebuild;|Image updated;|Image build:|Warning cleared|Import verified)/i',$s)){$current['result'][]=$s;continue;}
  // Diagnostic paths, IDs, timestamps, JSON and stack/codec dumps stay local.
  if(!preg_match('/^(?:Identity:|Observed:|First observed:|Last native check:|Scope:|Source:|Evidence:|DBRepair:|Deployment:|.*log:|Reference:|Started epoch:|[\[{]|\/|#|at |Traceback)/i',$s))$current['facts'][]=$s;
 }
 $finish();return [$records,array_values(array_unique($contexts))];
}
function ur_outcome_report($owner,$text,$location='', $limit=UR_REPORT_LIMIT){
 if(str_starts_with($text,"USER SCRIPT OUTCOME REPORT v1\n")&&strlen($text)<=$limit)return $text;
 [$records,$contexts]=ur_report_records($text,$owner);$items=[];$routine=0;
 foreach($records as $index=>$r){
  $titleStatus='';
  if(preg_match('/^(?:\[(?:WARNING|ERROR|CRITICAL)\] )?(RESOLVED|RECOVERED|COMPLETED|REPAIRED|HEALTHY|VERIFIED INSTALLED)(?:[ |—:]|$)/i',$r['category'],$m)&&
      (preg_match('/^[A-Z _]+$/',$r['category'])||str_contains($r['category'],' | ')))$titleStatus=$m[1];
  $status=trim($r['status'].' '.$titleStatus);
  $closed=preg_match('/\b(?:RESOLVED|RECOVERED|COMPLETED|REPAIRED|HEALTHY|VERIFIED INSTALLED|UPDATED SUCCESSFULLY)\b/i',$status)&&!preg_match('/\b(?:PENDING|PARTIAL|UNVERIFIED|FAILED|ATTENTION|BLOCKED|REVIEW REQUIRED)\b/i',$r['status']);
  // Passive native provider waits are counts, not claimed failures or fixes.
  if(strcasecmp($r['app'],'MetaFusion')===0&&preg_match('/source_missing|awaiting_provider_episode/i',$r['category'])&&!preg_match('/critical|fatal|failed/i',$r['status'])){$routine++;continue;}
  $key=$r['app']."\0".$r['library']."\0".($r['entity']!==''?$r['entity']:$r['title']);
  $priority=$closed?2:(preg_match('/CRITICAL|FATAL|FAILED|ERROR/i',$r['status'])||preg_match('/^\[(?:ERROR|CRITICAL)\]/',$r['category'])?0:1);
  $problem=$r['problem']?:array_slice($r['facts'],0,1);
  if(!$problem)$problem=[$r['classification']!==''?'Recorded classification: '.$r['classification'].'; a specific cause was not supplied.':'No separate problem was described for this recorded outcome.'];
  $result=$r['result']?:[$closed?'Completed per producer; the stated verification scope still applies.':($r['status']!==''?'Recorded state: '.$r['status']:'Outcome not established.')];
  $action=$r['action']?:[$owner==='backup_health_audit'?'Audited backup evidence; no backup or restore was started.':'No corrective action recorded.'];
  $next=$r['next']?:[$closed?'No further action stated.':'Review local detail if this remains unresolved.'];
  if(!isset($items[$key]))$items[$key]=['title'=>$r['title'],'app'=>$r['app'],'library'=>$r['library'],'priority'=>$priority,'order'=>$index,'problem'=>[],'action'=>[],'result'=>[],'next'=>[],'count'=>0,'scopes'=>[],'hasClosed'=>false];
  $items[$key]['scopes']=array_values(array_unique(array_merge($items[$key]['scopes'],$r['scopes'])));
  $oldPriority=$items[$key]['priority'];$items[$key]['hasClosed']=$items[$key]['hasClosed']||$closed;
  $items[$key]['priority']=min($items[$key]['priority'],$priority);$items[$key]['count']++;
  foreach(['problem'=>$problem,'action'=>$action,'result'=>$result,'next'=>$next] as $field=>$values)$items[$key][$field]=array_values(array_unique($priority<$oldPriority?array_merge($values,$items[$key][$field]):array_merge($items[$key][$field],$values)));
 }
 if(!$items&&$routine===0)$items['summary']=['title'=>str_replace('_',' ',$owner),'app'=>'Report','library'=>'','priority'=>1,'order'=>0,'problem'=>['No separate item-level finding was supplied.'],'action'=>['Reporting only; no corrective action is asserted.'],'result'=>[$contexts?implode(' ',array_slice($contexts,0,3)):'Outcome unverified; consult local evidence.'],'next'=>['Use the local detail for the recorded scope and any required follow-up.'],'count'=>1];
 $items=array_values($items);usort($items,fn($a,$b)=>($a['priority']<=>$b['priority'])?:($a['order']<=>$b['order']));
 usort($contexts,fn($a,$b)=>(int)!preg_match('/partial|unverified|unknown|missing/i',$a)<=>(int)!preg_match('/partial|unverified|unknown|missing/i',$b));
 $header="USER SCRIPT OUTCOME REPORT v1\n".ucwords(str_replace('_',' ',$owner))."\n";
 $header.="One entry per reported item; actions and outcomes are taken from producer evidence.\n";
 $header.="Detailed messages, paths and histories are retained locally.\n";
 foreach(array_slice($contexts,0,12) as $context)$header.=$context."\n";
 $header.="\n";$body='';$shown=0;$omitted=[0,0,0];$total=count($items);$reserve=2400;
 $field=function($values){$take=array_slice($values,0,3);$s=implode(' ',array_map(fn($v)=>ur_short($v,440),$take));if(count($values)>3)$s.=' Additional distinct details: '.(count($values)-3).'; see local detail.';return $s;};
 foreach($items as $item){
  if($item['priority']<2&&!empty($item['hasClosed'])){
   array_unshift($item['result'],'Mixed outcomes: some related findings remain unresolved.');
   $item['next']=array_values(array_filter($item['next'],fn($v)=>!preg_match('/^No (?:further|additional|intervention)/i',$v)));
   if(!$item['next'])$item['next']=['Follow the remaining unresolved workflow.'];
  }
  $entry=ur_short('['.$item['app'].'] '.$item['title'].($item['library']!==''?' | '.$item['library']:''),360)."\n";
  if(!empty($item['scopes']))$entry.='Episodes: '.implode(', ',array_slice($item['scopes'],0,8)).(count($item['scopes'])>8?' (+'.(count($item['scopes'])-8).' more; full list local)':'')."\n";
  foreach(['problem'=>'Problem','action'=>'Action','result'=>'Result','next'=>'Next step'] as $key=>$label)$entry.=$label.': '.$field($item[$key])."\n";
  $entry.="\n";
  if(strlen($header.$body.$entry)+$reserve>$limit){$omitted[$item['priority']]++;continue;}
  $body.=$entry;$shown++;
 }
 $footer="Shown: $shown of $total outcome entries. Omitted: ".($total-$shown)." (critical/error={$omitted[0]}; other unresolved={$omitted[1]}; completed={$omitted[2]}).\n";
 if($routine)$footer.="Passive provider-wait records summarized: $routine; no failure or recovery inferred.\n";
 $footer.="Full local detail: ".($location!==''?ur_short($location,650):'producer state, receipts and logs; this preview did not publish a detail file')."\n";
 $footer.="Report reference: ".substr(hash('sha256',$text),0,20)."\n";
 $footer.="TXT limit: 900 KiB. Whole entries are prioritized; no omitted entry is considered resolved.\n";
 $out=$header.$body.$footer;if(strlen($out)>$limit)throw new RuntimeException('Outcome report budget could not be satisfied');return $out;
}

function ur_main($argv){
 $mode=$argv[1]??'';
 if($mode==='format'){
  $file=$argv[2]??'';$owner=$argv[3]??'user_script';$location=$argv[4]??'';$detail=$argv[5]??'';
  if(is_link($file)||!is_file($file)||filesize($file)>16777216)throw new RuntimeException('Report formatting input unavailable or oversized');
  $raw=file_get_contents($file);if(!is_string($raw)||!preg_match('//u',$raw))throw new RuntimeException('Report formatting input is not UTF-8');$text=ur_redact($raw);
  $already=str_starts_with($text,"USER SCRIPT OUTCOME REPORT v1\n")&&strlen($text)<=UR_REPORT_LIMIT;
  $out=ur_outcome_report($owner,$text,$location);
  if(!$already&&$detail!==''){
   if(dirname($detail)!==dirname(__FILE__))throw new RuntimeException('Unexpected detail staging path');
   ur_json($detail,['schema'=>1,'reportOwner'=>$owner,'sourceSha256'=>hash('sha256',$text),'sourceObservedAt'=>filemtime($file),'text'=>$text]);
  }
  echo $out;return 0;
 }
 if($mode==='send'){
  [$owner,$root,$report,$input,$context]=array_slice($argv,2);$args=explode("\0",file_get_contents($input));if(end($args)==="")array_pop($args);$notice=ur_parse($args);$cfg=ur_config($args[$notice['index']]);
  $queue=ur_directory($root);$lock=fopen($queue.'/.lock','c');if(!$lock||!flock($lock,LOCK_EX|LOCK_NB))return 75;
  $entry=ur_queue($owner,$root,$report,$args,$context,$cfg);
  if($entry['nativeOnly'])return ur_exec($entry['args']);
  if($entry['alreadyAccepted']??false)return 0;
  if(isset($argv[7])&&dirname($argv[7])===dirname($input)){file_put_contents($argv[7],basename($entry['path']));chmod($argv[7],0600);}
  try{ur_attempt($entry['path'],$cfg);}catch(Throwable $e){fwrite(STDERR,'Attachment email remains queued; transport/state error requires retry or review.\n');}
  // Durable queue acceptance transfers retry ownership away from the producer.
  return 0;
 }
 if($mode==='retry'){
  $total=0;$native='/usr/local/emhttp/webGui/scripts/notify';$cfg=ur_config($native);
  foreach(UR_REPORT_SCRIPTS as $owner){if(!is_file("/boot/config/plugins/user.scripts/scripts/$owner/script"))continue;$queue="/mnt/vault/cloud/logs/script/$owner/state/notification-delivery";if(!is_dir($queue)||is_link($queue))continue;$lock=fopen($queue.'/.lock','c');if(!$lock||!flock($lock,LOCK_EX|LOCK_NB))continue;
   foreach(glob($queue.'/pending/*/record.json') as $file){if($total>=3)break 2;if(is_link($file)||is_link(dirname($file)))continue;$r=ur_read($file);if(in_array($r['emailPhase']??'',['uncertain','oversized'],true)||($r['lastAttemptAt']??0)>time()-300)continue;ur_attempt(dirname($file),$cfg);$total++;}flock($lock,LOCK_UN);fclose($lock);
  }return 0;
 }
 throw new RuntimeException('Unknown attachment delivery operation');
}
if(!defined('UR_REPORT_LIBRARY_ONLY')){try{exit(ur_main($argv));}catch(Throwable $e){fwrite(STDERR,'Report attachment unavailable: '.$e->getMessage()."\n");exit(72);}}
USR_REPORT_PHP
}
# END REPORT ATTACHMENTS
# CRON VERIFICATION: before new installations, normalized live launcher timing
# must match installed enabled dynamic schedules. Drift is reported; discovery
# continues, but no extra timer is created and no launcher shell text is executed.
clearLog=true
arrayStarted=true
# System Update Coordinator -- personal Hubble maintenance.
# PURPOSE: Detect Docker/plugin/Unraid OS updates; automatically install only
# explicitly approved, still-installed items during a bounded maintenance window.
# Existing producers finish; expiring requests make new conflicting work yield.
# Unrelated Docker updates share the backup gate instead of blocking Arr scans.
# Plex direct play/stream is allowed; audio/video/background transcodes defer.
# Native DockerMan/plugin installers retain their normal configuration semantics.
# No OS installation/reboot, image-channel change, forced import or DB rollback.
# SCHEDULE: */15 * * * *; registry polling has its own six-hour per-item cache.
# New installs: 13:15-15:30 and 21:15-23:00 Singapore; at most one/run, six Docker + two plugins/rolling 24h.
# Default Docker holds: stable 6h; nightly/develop/unstable 1h. Plugins 24h.
# Backup freshness follows its User Scripts cron: tolerate one missed run plus
# 12-hour completion grace. Active appdata/boot backup still blocks installs.
# Ordinary non-correcting parity checks, Mover, remote copies and read-only
# restore drills are advisory; rebuilds/correcting or unknown array work defer.
# SAB/qBittorrent downloading and queued four-hour batches do not block updates.
# Arr protects active file-changing/unknown work and imports, not queued checks.
# All observed holds and next reassessment are saved for the grouped report.
# Default allowlist seeds once, bound to exact installed repository/source URL.
# Retired items leave policy automatically after two complete inventory scans;
# stopped items stay stopped. Reinstalling a retired/changed identity needs review.
# New items default to notify-only, never inherit a broad wildcard approval.
# STATE/LOG: /mnt/vault/cloud/logs/script/system_update_coordinator; atomic JSON,
# private per-action recovery evidence, 2MiB log + two rotations, 30-day age bound.
# Reports: one grouped report at 23:15, after both maintenance windows.
# Finish-by guards reserve 20 minutes before preparation, 13 before dispatch,
# covering bounded installation/readiness plus a margin before fixed app work.
# Native schedules are read every attempt; application schedules are never edited.
# Two observed missed windows raise priority and a grouped warning, not a force update.
# Up-to-date entries and empty reports stay quiet; urgent failures bypass batching.
# Undelivered pages stay in a durable outbox.
# Recovery: journal before native recreation. Uncertain installs are inspected,
# never blindly repeated. Previous image/config archived before update; latest
# two finished recovery sets retained, plus unresolved sets (affected dependency groups remain held).
# An image archive does not reverse DB migrations. Compatible appdata restoration
# is a critical/manual recovery step; existing backup retention is independent.
# Native mutable tags can move during the installer pull; read-back detects any
# unexpected digest and holds further updates rather than claiming verification.
# Unknown OS majors/interfaces stop installation; read-only status remains usable.
# CLI: --help documents policy management without editing this standalone script.
# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="system_update_coordinator"
# shellcheck shell=bash
# Shared operational logs, notifications and execution receipts.
usr_ops_log_line() {
    local level="${1^^}" phase="$2" message="$3" line LC_ALL=C
    case "$level" in WARN) level=WARNING;; ERR|FATAL) level=ERROR;; NOTICE) level=INFO;; esac
    message=${message//$'\r'/};message=${message//$'\n'/ | }
    printf -v line '%s | %s | %s | run=%s | phase=%s | %s' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$OPS_SCRIPT_ID" "${OPS_RUN_ID:-$$}" "$phase" "$message"
    if ((${#line}>4096));then line="${line:0:4050} ... [truncated]";fi
    printf '%s\n' "$line"
}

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

usr_ops_notify() {
    local -a args=("$@")
    local i importance=normal summary='' message='' index=-1 status=UPDATE
    for ((i=0;i<${#args[@]};i++));do
        case "${args[$i]}" in
          -i) importance="${args[$((i+1))]:-normal}";;
          -d) summary="${args[$((i+1))]:-}";;
          -m) index=$((i+1));message="${args[$index]:-}";;
        esac
    done
    if usr_ops_incident_route "$importance" "$summary" "$message";then return 0;fi
    case "$importance" in alert|warning) status=ATTENTION;;esac
    if [[ "$message" != 'Status: '* ]];then
        message="Status: $status"$'\n'"Summary: $summary"$'\n\n'"Actions and findings:"$'\n'"${message:-$summary}"
        if ((index>=0));then args[$index]="$message";else args+=(-m "$message");fi
    fi
    # Every notifier has a termination escalation, including legacy callers.
    if [[ "${args[0]##*/}" == timeout ]];then
        if [[ " ${args[*]} " != *' --kill-after'* ]];then args=("${args[0]}" --kill-after=5 "${args[@]:1}");fi
    else args=(timeout --signal=TERM --kill-after=5 30 "${args[@]}");fi
    local delivery_rc=0
    if [[ -n "${USR_REPORT_FILE:-}" ]] && declare -F usr_report_notify >/dev/null;then
        usr_report_notify "${args[@]}" || delivery_rc=$?
    else
        "${args[@]}" || delivery_rc=$?
    fi
    return "$delivery_rc"
}

usr_ops_append_log() {
    local file="$1" line="$2" max="${3:-2097152}" i
    [[ -d "${file%/*}" && ! -L "$file" ]] || return 1
    for i in 1 2;do [[ ! -L "$file.$i" ]] || return 1;done
    find "${file%/*}" -maxdepth 1 -type f \( -name "${file##*/}.1" -o -name "${file##*/}.2" \) -mtime +29 -delete || return 1
    if [[ -f "$file" ]] && (( $(stat -c %s "$file")+${#line}+1>max ));then
        rm -f "$file.2";[[ ! -f "$file.1" ]] || mv "$file.1" "$file.2";mv "$file" "$file.1" || return 1
    fi
    printf '%s\n' "$line" >>"$file"
}

usr_ops_execution_record() (
    local phase="$1" started="$2" pid="$3" rc="${4:-0}" process_start root="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}" file tmp now boot old='{}' status
    local release="${SCRIPT_VERSION:-${VERSION:-unknown}}"
    [[ "${OPS_SCRIPT_ID:-}" != media_cleanup ]] || release="${MC_VERSION:-unknown}"
    [[ "${OPS_SCRIPT_ID:-}" =~ ^[a-z0-9_]+$ && ! -L "$root" ]] || return 1
    mkdir -p "$root" || return 1;file="$root/$OPS_SCRIPT_ID.json"
    [[ ! -L "$file" ]] || return 1
    if [[ -f "$file" ]];then old=$(jq -c 'select(.schema==1)' "$file") || old='{}';fi
    [[ -n "$old" ]] || old='{}'
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || printf unknown)
    process_start=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}')
    [[ "$phase" != finish ]] || process_start=$(jq -r '.processStart // ""' <<<"$old")
    status=RUNNING;[[ "$phase" != finish ]] || { status=COMPLETED;((rc==0)) || status=FAILED; }
    tmp=$(mktemp "$root/.execution.XXXXXX") || return 1;trap 'rm -f -- "$tmp"' EXIT
    jq -n --argjson old "$old" --arg processStart "$process_start" --arg name "$OPS_SCRIPT_ID" --arg version "$release" --arg boot "$boot" --arg status "$status" --argjson started "$started" --argjson at "$now" --argjson pid "$pid" --argjson rc "$rc" \
      '$old+{schema:1,name:$name,scriptVersion:$version,boot:$boot,executionStatus:$status,startedAt:$started,observedAt:$at,pid:$pid,processStart:$processStart,lastExitCode:$rc} |
       if $status!="RUNNING" then .finishedAt=$at|.durationSeconds=($at-$started)|.lastCompletedAt=$at|if $rc==0 then .lastSuccessAt=$at else . end
       else .previousRun={startedAt:$old.startedAt,finishedAt:$old.finishedAt,status:$old.executionStatus,exitCode:$old.lastExitCode,durationSeconds:$old.durationSeconds}|.finishedAt=null|.durationSeconds=null|.lastExitCode=null end' >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$file" || return 1
    local persistent="${USR_OPS_EXECUTION_PERSISTENT_ROOT:-/mnt/vault/cloud/logs/script/user_scripts_status/execution}" fd export_fd
    mountpoint -q "${USR_OPS_VAULT_MOUNT:-/mnt/vault}" || return 0
    [[ ! -L "$persistent" && $(realpath -m "$persistent") == "$persistent" ]] || return 1
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}";flock -s -n "$export_fd" || return 0
    mkdir -p "$persistent" || return 1
    tmp=$(mktemp "$persistent/.execution.XXXXXX") || return 1
    cp "$file" "$tmp" && chmod 600 "$tmp" && mv "$tmp" "$persistent/$OPS_SCRIPT_ID.json"
)

usr_ops_supervise() {
    local script="$1" started pid='' interrupted='' rc=0 receipt_fd record_owner=false
    # Repository/fixture executions must never publish production evidence.
    # Explicit test roots opt into supervision for isolated regression checks.
    case "$script" in
      /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) ;;
      *) if [[ -z "${USR_OPS_EXECUTION_ROOT:-}" ]];then USR_OPS_SUPERVISED="$OPS_SCRIPT_ID" /bin/bash "$script";return $?;fi;;
    esac
    local execution_root="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}"
    if [[ ! -L "$execution_root" ]] && mkdir -p "$execution_root";then
        exec {receipt_fd}>"$execution_root/$OPS_SCRIPT_ID.lock"
        flock -n "$receipt_fd" && record_owner=true
    fi
    # Register forwarding before launch or receipt I/O. Background Bash may
    # inherit ignored SIGINT, so interactive cancellation uses its TERM cleanup.
    trap 'interrupted=TERM;[[ -z "$pid" ]] || kill -TERM "$pid" 2>/dev/null || true' TERM HUP
    trap 'interrupted=INT;[[ -z "$pid" ]] || kill -TERM "$pid" 2>/dev/null || true' INT
    started=$(date +%s)
    USR_OPS_SUPERVISED="$OPS_SCRIPT_ID" OPS_RUN_ID="${OPS_RUN_ID:-${started}_$$}" /bin/bash "$script" &
    pid=$!
    [[ -z "$interrupted" ]] || kill -TERM "$pid" 2>/dev/null || true
    [[ "$record_owner" != true ]] || usr_ops_execution_record start "$started" "$pid" || printf 'Execution receipt unavailable for %s; workflow continues.\n' "$OPS_SCRIPT_ID" >&2
    wait "$pid" || rc=$?
    # A signal can interrupt wait while the producer is still restoring state.
    if kill -0 "$pid" 2>/dev/null;then wait "$pid" || rc=$?;fi
    if [[ "$interrupted" == INT ]];then rc=130;elif [[ "$interrupted" == TERM ]];then rc=143;fi
    [[ "$record_owner" != true ]] || usr_ops_execution_record finish "$started" "$pid" "$rc" || printf 'Completion receipt unavailable for %s (exit=%s).\n' "$OPS_SCRIPT_ID" "$rc" >&2
    trap - TERM HUP INT
    return "$rc"
}
# END EMBEDDED OPERATIONS CONTRACT
# BEGIN STORAGE LAYOUT
# LOG_DIR/STATE_DIR settings remain owner-root handles.
# Category directories only; never migrate or delete producer data at runtime.
usr_ops_storage_prepare() {
    local root="$1" part mount old resolved pool suffix
    [[ "$root" == /*/* && "$root" != /mnt && "$root" != /mnt/vault && "$root" != /mnt/user && ! -L "$root" ]] || return 1
    if [[ "$root" == /mnt/* ]];then
        resolved=$(realpath -m -- "$root") || return 1
        if [[ "$resolved" != "$root" ]];then
            # Unraid exclusive shares expose a native /mnt/user/SHARE alias
            # to the same SHARE/rest beneath a mounted pool. No guessed path.
            [[ "$root" == /mnt/user/* && "$resolved" == /mnt/* && "$resolved" != /mnt/user/* ]] || return 1
            suffix=${root#/mnt/user/};pool=${resolved#/mnt/};pool=${pool%%/*}
            [[ "$resolved" == "/mnt/$pool/$suffix" ]] || return 1
        fi
        root="$resolved"
        mount=$(findmnt -rn -T "${root%/*}" -o TARGET) || return 1
        [[ "$mount" == /mnt/* ]] && mountpoint -q "$mount" || return 1
        # Restoring an older flat layout must never create a fresh empty journal.
        # Migration is explicit and coordinated, never attempted by a running job.
        for old in state.json state.json.gz policy.json recovery.json notification-state.json weekly-report-state.json automation-actions.json pack-actions.json action-budget.json host-health.json incidents.json arr/sonarr-state.json arr/radarr-state.json sab/pending-operations.json quarantine/pending-operations.json;do
            if [[ -e "$root/$old" || -L "$root/$old" ]];then
                printf 'Storage layout migration required: %s; existing state retained, workflow not started.\n' "$root/$old" >&2
                return 1
            fi
        done
    fi
    mkdir -p -- "$root" || return 1
    for part in state receipts reports logs cache archive;do
        [[ ! -L "$root/$part" && ( ! -e "$root/$part" || -d "$root/$part" ) ]] || return 1
        mkdir -p -- "$root/$part" || return 1
    done
    if [[ "${OPS_SCRIPT_ID:-}" == media_cleanup ]];then
        for part in state/arr state/sab receipts/arr receipts/sab reports/arr reports/sab cache/arr cache/sab;do
            [[ ! -L "$root/$part" && ( ! -e "$root/$part" || -d "$root/$part" ) ]] || return 1
            mkdir -p -- "$root/$part" || return 1
        done
    fi
}
# END STORAGE LAYOUT
# BEGIN SCHEDULED EXECUTION SUPERVISOR
if [[ "${BASH_SOURCE[0]}" == "$0" && $# == 0 && "${USR_OPS_SUPERVISED:-}" != "$OPS_SCRIPT_ID" ]];then
    sd_supervise "$0";exit $?
fi
# END SCHEDULED EXECUTION SUPERVISOR
# BEGIN EMBEDDED USER SCRIPTS CATALOG
# Shared read-only installed User Scripts and native schedule catalogue.
usr_scripts_catalog() {
    local file="$1" root="${2:-$(dirname "$1")/scripts}" mode="${3:-live}" mapping='{}' native default_cron
    command -v php >/dev/null || { printf '{"schema":1,"valid":false,"detail":"Native PHP runtime unavailable"}\n';return 1; }
    if [[ "$mode" == live ]];then
        native=$(timeout --kill-after=2 8 crontab -c /etc/cron.d -l 2>/dev/null) || native=''
        default_cron=$(timeout --kill-after=2 8 crontab -l 2>/dev/null) || default_cron=''
        native+=$'\n'"$default_cron"
        mapping=$(awk 'NF>=6 && $0 !~ /^[[:space:]]*#/ && /run-parts/ {
          for(i=6;i<=NF;i++)if($i ~ /^\/etc\/cron\.(hourly|daily|weekly|monthly)$/){name=$i;sub(/^.*\./,"",name);print name "\t" $1 " " $2 " " $3 " " $4 " " $5}
        }' <<<"$native" | jq -Rsc 'split("\n")|map(select(length>0)|split("\t")|{key:.[0],value:.[1]})|from_entries') || return 1
    fi
    php /dev/stdin "$file" "$root" "$mode" "$mapping" "${USER_SCRIPTS_RUNNING_ROOT:-/tmp/user.scripts/running}" <<'US_CATALOG_PHP'
<?php
try {
    [$file,$root,$mode,$mapping,$runningRoot]=array_slice($argv,1);
    $mapping=json_decode($mapping,true,512,JSON_THROW_ON_ERROR);
    if(is_link($file)||!is_file($file)||!is_readable($file)||is_link($root)||!is_dir($root)||!is_readable($root))throw new RuntimeException('Schedule file or scripts directory unavailable');
    $raw=file_get_contents($file);$decoded=json_decode($raw,false,512,JSON_THROW_ON_ERROR);
    if(!is_object($decoded))throw new RuntimeException('Schedule root must be an object');
    $data=json_decode($raw,true,512,JSON_THROW_ON_ERROR);$sha=hash('sha256',$raw);$st=stat($root);
    $prefix='/boot/config/plugins/user.scripts/scripts/';$legacy='/usr/local/emhttp/plugins/user.scripts/scripts/';$jobs=[];$installed=[];$roles=[];
    $dir=opendir($root);if(!$dir)throw new RuntimeException('Script inventory unreadable');
    while(($name=readdir($dir))!==false){
        if($name==='.'||$name==='..')continue;$path=$root.'/'.$name.'/script';
        if(is_file($path)&&!is_link($path)&&!is_link(dirname($path))){if(!is_readable($path))throw new RuntimeException('Installed script unreadable');$installed[]=$name;$head=file_get_contents($path,false,null,0,65536);$roles[$name]=preg_match('/^OPS_SCRIPT_ID="([a-z0-9_]+)"\s*$/m',$head,$m)?$m[1]:$name;}
    }closedir($dir);sort($installed);
    $runningNames=[];$uncertainNames=[];
    if($mode==='live'&&is_dir($runningRoot))foreach(glob($runningRoot.'/*')?:[] as $marker){
        $name=basename($marker);if(!is_file($marker)||is_link($marker)||filesize($marker)>64)continue;
        $pid=trim(file_get_contents($marker));if(!ctype_digit($pid)||(int)$pid<=1||!is_dir('/proc/'.$pid))continue;
        $cmd=@file_get_contents('/proc/'.$pid.'/cmdline');if($cmd===false){$uncertainNames[]=$name;continue;}
        if(in_array('/tmp/user.scripts/tmpScripts/'.$name.'/script',explode("\0",$cmd),true)&&str_contains($cmd,'startBackground.php'))$runningNames[]=$name;
    }
    foreach($data as $key=>$entry){
        if(!is_array($entry)||!is_string($entry['frequency']??null))throw new RuntimeException('Schedule entry schema invalid');
        $path=$entry['script']??$key;if(!is_string($path))throw new RuntimeException('Script reference invalid');
        if(str_starts_with($path,$legacy))$path=$prefix.substr($path,strlen($legacy));
        if(!str_starts_with($path,$prefix)||!str_ends_with($path,'/script'))throw new RuntimeException('Script reference outside User Scripts');
        $name=substr($path,strlen($prefix),-strlen('/script'));
        if($name===''||$name==='.'||$name==='..'||preg_match('~[/\\\\\x00-\x1f]~',$name))throw new RuntimeException('Unsafe script name');
        if(str_starts_with((string)$key,$prefix)&&$key!==$path)throw new RuntimeException('Ambiguous schedule key/script identity');
        $physical=$root.'/'.$name.'/script';$present=is_file($physical)&&!is_link($physical)&&!is_link(dirname($physical));
        if((file_exists($physical)||is_link($physical))&&!$present)throw new RuntimeException('Unsupported script file type');
        if($present&&!is_readable($physical))throw new RuntimeException('Script file unreadable');
        $frequency=strtolower(trim($entry['frequency']));$enabled=!in_array($frequency,['','disabled'],true);$event=in_array($frequency,['boot','start','stop'],true);$cron=null;
        if($frequency==='custom'){
            if(!is_string($entry['custom']??null))throw new RuntimeException('Custom schedule missing');
            $value=trim($entry['custom']);$macros=['@hourly'=>'0 * * * *','@daily'=>'0 0 * * *','@midnight'=>'0 0 * * *','@weekly'=>'0 0 * * 0','@monthly'=>'0 0 1 * *','@yearly'=>'0 0 1 1 *','@annually'=>'0 0 1 1 *'];
            if($value==='')$enabled=false;elseif($value==='@reboot')$event=true;else {
                $value=$macros[$value]??$value;$fields=preg_split('/\s+/',$value);
                if(count($fields)!==5||preg_match('~[^0-9A-Za-z*,/\-\s]~',$value))throw new RuntimeException('Custom cron syntax invalid');
                $months=['jan'=>1,'feb'=>2,'mar'=>3,'apr'=>4,'may'=>5,'jun'=>6,'jul'=>7,'aug'=>8,'sep'=>9,'oct'=>10,'nov'=>11,'dec'=>12];$days=['sun'=>0,'mon'=>1,'tue'=>2,'wed'=>3,'thu'=>4,'fri'=>5,'sat'=>6];
                foreach([3=>$months,4=>$days] as $i=>$names)$fields[$i]=preg_replace_callback('/[A-Za-z]+/',function($m)use($names){$n=strtolower($m[0]);if(!isset($names[$n]))throw new RuntimeException('Unknown cron name');return (string)$names[$n];},$fields[$i]);
                foreach([[0,59],[0,23],[1,31],[1,12],[0,7]] as $i=>$limits){foreach(explode(',',$fields[$i]) as $part){if(!preg_match('~^(\\*|[0-9]+(?:-[0-9]+)?)(?:/([0-9]+))?$~D',$part,$q))throw new RuntimeException('Invalid cron field');if(isset($q[2])&&(int)$q[2]<1)throw new RuntimeException('Invalid cron step');if($q[1]!=='*'){$r=explode('-',$q[1]);if((int)$r[0]<$limits[0]||(int)end($r)>$limits[1]||(int)$r[0]>(int)end($r))throw new RuntimeException('Invalid cron range');}}}
                $cron=implode(' ',$fields);
            }
        }elseif(in_array($frequency,['hourly','daily','weekly','monthly'],true))$cron=$mapping[$frequency]??null;
        elseif($enabled&&!$event)throw new RuntimeException('Unknown native schedule frequency');
        $running=in_array($name,$runningNames,true);$unknown=in_array($name,$uncertainNames,true);
        $job=['name'=>$name,'role'=>$roles[$name]??$name,'path'=>$path,'physicalPath'=>$physical,'keys'=>[(string)$key],'present'=>$present,'enabled'=>$enabled,'frequency'=>$frequency,'cron'=>$cron,'event'=>$event,'running'=>$running,'runningUnknown'=>$unknown];
        if(isset($jobs[$path])){foreach(['frequency','cron','event'] as $field)if($jobs[$path][$field]!==$job[$field])throw new RuntimeException('Conflicting duplicate schedule references');$job['keys']=array_merge($jobs[$path]['keys'],$job['keys']);}
        $jobs[$path]=$job;
    }
    if(hash_file('sha256',$file)!==$sha)throw new RuntimeException('Schedule changed during inventory');
    echo json_encode(['schema'=>1,'valid'=>true,'source'=>$file,'sourceSha256'=>$sha,'rootIdentity'=>$st['dev'].':'.$st['ino'],'scriptsRoot'=>$root,'roles'=>(object)$roles,'runningNames'=>$runningNames,'uncertainRunningNames'=>$uncertainNames,'observedAt'=>time(),'installed'=>$installed,'jobs'=>(object)$jobs],JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR);
} catch(Throwable $e) {
    echo json_encode(['schema'=>1,'valid'=>false,'detail'=>$e->getMessage()]);exit(1);
}
US_CATALOG_PHP
}

usr_scripts_due_window() {
    php /dev/stdin "$1" "$2" "$3" "${4:-0}" "${5:-288000}" <<'US_DUE_PHP'
<?php
try {
    [$file,$role,$now,$grace,$fallback]=array_slice($argv,1);$now=(int)$now;$grace=(int)$grace;$fallback=(int)$fallback;
    $c=json_decode(file_get_contents($file),true,512,JSON_THROW_ON_ERROR);
    if(($c['valid']??false)!==true)throw new RuntimeException('Script catalogue unavailable');
    $jobs=array_values(array_filter($c['jobs'],fn($j)=>($j['role']===$role||$j['name']===$role)&&$j['present']&&$j['enabled']));
    if(count($jobs)!==1)throw new RuntimeException('Required job '.$role.' is absent, disabled or ambiguous; configure replacement protection. Existing backup data retained');
    $job=$jobs[0];if($job['event']){echo json_encode(['cutoff'=>$now-$fallback,'source'=>'Event-only job; existing freshness requirement retained']);exit;}
    if(!$job['cron'])throw new RuntimeException('Native job timing unavailable');
    $f=preg_split('/\s+/',$job['cron']);
    function dueValues($expr,$lo,$hi){$out=[];foreach(explode(',',$expr) as $part){if(!preg_match('~^(\*|[0-9]+(?:-[0-9]+)?)(?:/([0-9]+))?$~D',$part,$m))throw new RuntimeException('Invalid cron field');$step=isset($m[2])?(int)$m[2]:1;if($step<1)throw new RuntimeException('Invalid cron step');if($m[1]==='*'){$a=$lo;$b=$hi;}elseif(str_contains($m[1],'-')){[$a,$b]=array_map('intval',explode('-',$m[1]));}else{$a=(int)$m[1];$b=isset($m[2])?$hi:$a;}if($a<$lo||$b>$hi||$b<$a)throw new RuntimeException('Invalid cron range');for($v=$a;$v<=$b;$v+=$step)$out[$v]=true;}return array_keys($out);}
    $mins=dueValues($f[0],0,59);$hours=dueValues($f[1],0,23);$dom=dueValues($f[2],1,31);$months=dueValues($f[3],1,12);$dow=dueValues($f[4],0,7);if(in_array(7,$dow,true))$dow[]=0;
    rsort($mins);rsort($hours);$zone=new DateTimeZone('Asia/Singapore');$day=(new DateTimeImmutable('@'.$now))->setTimezone($zone)->setTime(0,0);$due=[];
    for($d=0;$d<800&&count($due)<2;$d++,$day=$day->modify('-1 day')){if(!in_array((int)$day->format('n'),$months,true))continue;$dm=in_array((int)$day->format('j'),$dom,true);$dw=in_array((int)$day->format('w'),$dow,true);$match=!str_starts_with($f[2],'*')&&!str_starts_with($f[4],'*')?($dm||$dw):($dm&&$dw);if(!$match)continue;foreach($hours as $h)foreach($mins as $m){$at=$day->setTime($h,$m)->getTimestamp();if($at<=$now-$grace){$due[]=$at;if(count($due)===2)break 2;}}}
    if(count($due)!==2)throw new RuntimeException('Recurring cadence could not be established');
    echo json_encode(['cutoff'=>$due[1],'lastDue'=>$due[0],'source'=>'User Scripts cron '.$job['cron'].'; one delayed run and '.($grace%3600===0?($grace/3600).'h':($grace%60===0?($grace/60).'min':$grace.'s')).' finish grace allowed']);
} catch(Throwable $e){echo json_encode(['valid'=>false,'source'=>$e->getMessage()]);exit(1);}
US_DUE_PHP
}

usr_scripts_reconcile() {
    local file="$1" root="$2" actor="$3" now="${4:-$(date +%s)}" catalog fd export_fd rc=0
    mountpoint -q "${USER_SCRIPTS_BOOT_MOUNT:-/boot}" && mountpoint -q "${USER_SCRIPTS_VAULT_MOUNT:-/mnt/vault}" || { printf '{"valid":true,"deferred":true,"detail":"Required mounts unavailable; schedule files preserved","events":[]}\n';return 0; }
    exec {fd}>"${USER_SCRIPTS_REGISTRY_LOCK:-/run/user-scripts-schedule-registry.lock}" || return 1
    if ! flock -n "$fd";then exec {fd}>&-;printf '{"valid":true,"deferred":true,"events":[]}\n';return 0;fi
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || { exec {fd}>&-;return 1; }
    if ! flock -s -n "$export_fd";then exec {fd}>&-;exec {export_fd}>&-;printf '{"valid":true,"deferred":true,"detail":"State export active; schedule files preserved","events":[]}\n';return 0;fi
    catalog=$(mktemp /tmp/user-script-catalog.XXXXXX) || { exec {fd}>&-;exec {export_fd}>&-;return 1; }
    if ! usr_scripts_catalog "$file" "$root" >"$catalog";then cat "$catalog";rm -f "$catalog";exec {fd}>&-;exec {export_fd}>&-;return 1;fi
    php /dev/stdin "$catalog" "$actor" "$now" "${USER_SCRIPTS_REGISTRY_FILE:-/run/user-scripts-schedule-registry.json}" "${USER_SCRIPTS_RUNTIME_SCHEDULE:-/tmp/user.scripts/schedule.json}" "${USER_SCRIPTS_CUSTOM_CRON:-$(dirname "$file")/customSchedule.cron}" "${USER_SCRIPTS_SCHEDULE_ROLLBACK:-/mnt/vault/backup/script_deployments/user-scripts-schedule.previous.json}" <<'US_RECONCILE_PHP'
<?php
try {
    [$catPath,$actor,$now,$statePath,$runtime,$cronPath,$rollback]=array_slice($argv,1);$now=(int)$now;
    $c=json_decode(file_get_contents($catPath),true,512,JSON_THROW_ON_ERROR);$file=$c['source'];$root=$c['scriptsRoot'];
    if($actor==='docker_service_watchdog')foreach($c['jobs'] as $job)if($job['role']==='system_update_coordinator'&&$job['present']&&$job['enabled']){echo json_encode(['valid'=>true,'delegated'=>true,'events'=>[]]);exit;}
    foreach([$file,$runtime,$cronPath,$statePath,$rollback] as $path)if(is_link($path))throw new RuntimeException('Symlink schedule/state path refused');
    $boot=file_get_contents($file);if(hash('sha256',$boot)!==$c['sourceSha256'])throw new RuntimeException('Schedule changed during observation; retry');
    $runtimeRaw=is_file($runtime)?file_get_contents($runtime):null;$cronRaw=is_file($cronPath)?file_get_contents($cronPath):null;
    $fingerprint=hash('sha256',$boot."\0".($runtimeRaw??'MISSING')."\0".($cronRaw??'MISSING')."\0".$c['rootIdentity']);
    $bootId=trim(file_get_contents('/proc/sys/kernel/random/boot_id'));
    $state=is_file($statePath)?json_decode(file_get_contents($statePath),true,512,JSON_THROW_ON_ERROR):['schema'=>1,'events'=>[]];
    if(($state['schema']??0)!==1)throw new RuntimeException('Schedule registry state invalid; original files preserved');
    if(($state['boot']??'')!==$bootId)$state=['schema'=>1,'events'=>[]];
    $same=($state['fingerprint']??'')===$fingerprint;
    $observations=$same?($state['observations']??1):1;$last=$same?($state['lastObserved']??$now):$now;
    if($same&&$now-$last>=60){$observations=min(2,$observations+1);$last=$now;}
    $state['boot']=$bootId;$state['fingerprint']=$fingerprint;$state['observations']=$observations;$state['lastObserved']=$last;
    $priorKnown=$state['knownScripts']??[];$known=$priorKnown;$retired=[];
    if($observations>=2)foreach($known as $name=>$role){if(!in_array($name,$c['installed'],true)&&!in_array($name,$c['runningNames'],true)&&!in_array($name,$c['uncertainRunningNames'],true)){$retired[]=$name;unset($known[$name]);}}
    foreach($c['roles'] as $name=>$role)$known[$name]=$role;
    $state['knownScripts']=(object)$known;
    $data=json_decode($boot,true,512,JSON_THROW_ON_ERROR);$bootObject=json_decode($boot,false,512,JSON_THROW_ON_ERROR);$removed=[];
    if($observations>=2)foreach($c['jobs'] as $job){
      if($job['present']||$job['running']||$job['runningUnknown'])continue;
      if(!preg_match('/^[A-Za-z0-9_.-]+$/D',$job['name']))continue;
      if(file_exists($job['physicalPath'])||is_link($job['physicalPath']))continue;
      foreach($job['keys'] as $key){unset($data[$key]);unset($bootObject->{$key});}$removed[]=$job['name'];
    }
    $desiredBoot=$removed?json_encode($bootObject,JSON_PRETTY_PRINT|JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR):$boot;
    $managed='';
    foreach($c['jobs'] as $job){
      if(in_array($job['name'],$removed,true)||!$job['enabled']||$job['frequency']!=='custom')continue;
      $entry=$data[$job['keys'][0]]??null;if(!$entry)continue;$custom=trim($entry['custom']);if($custom==='')continue;
      $path=$entry['script']??$job['path'];if(!preg_match('~^/[A-Za-z0-9_./-]+$~D',$path))$path=escapeshellarg($path);
      $managed.=$custom.' /usr/local/emhttp/plugins/user.scripts/startCustom.php '.$path." > /dev/null 2>&1\n";
    }
    // Preserve unrelated manual lines; rewrite only this native generated section.
    $extra='';foreach(explode("\n",$cronRaw??'') as $line){if(trim($line)===''||str_starts_with($line,'# Generated cron schedule for user.scripts'))continue;if(!str_starts_with(ltrim($line),'#')&&str_contains($line,'/usr/local/emhttp/plugins/user.scripts/startCustom.php'))continue;$extra.=$line."\n";}
    $desiredCron=$managed!==''||$extra!==''?"# Generated cron schedule for user.scripts\n".$managed.$extra."\n":null;
    $changes=[];if($desiredBoot!==$boot)$changes[$file]=$desiredBoot;if($runtimeRaw!==$desiredBoot)$changes[$runtime]=$desiredBoot;if($cronRaw!==$desiredCron)$changes[$cronPath]=$desiredCron;
    $changed=false;$cronChanged=false;
    function atomicFile($path,$content,$mode=0600){$tmp=tempnam(dirname($path),'.schedule.');if($tmp===false)throw new RuntimeException('Schedule staging failed');$h=fopen($tmp,'wb');if(!$h||fwrite($h,$content)!==strlen($content)){@unlink($tmp);throw new RuntimeException('Schedule write failed');}fflush($h);if(function_exists('fsync'))fsync($h);fclose($h);chmod($tmp,$mode);if(!rename($tmp,$path)){@unlink($tmp);throw new RuntimeException('Schedule publish failed');}}
    if(count($state['events']??[])>=200){$changes=[];$retired=[];$state['knownScripts']=(object)$priorKnown;} // Preserve pending actions; caller drains the outbox first.
    if($changes&&$observations>=2){
      if(!is_dir(dirname($runtime))||!is_dir(dirname($rollback)))throw new RuntimeException('Native runtime/rollback directory unavailable');
      if(hash_file('sha256',$file)!==$c['sourceSha256']||(is_file($runtime)?file_get_contents($runtime):null)!==$runtimeRaw||(is_file($cronPath)?file_get_contents($cronPath):null)!==$cronRaw)throw new RuntimeException('Concurrent schedule edit detected; retry without overwrite');
      foreach($removed as $name)if(file_exists($root.'/'.$name.'/script'))throw new RuntimeException('Script reappeared; retirement cancelled');
      atomicFile($rollback,json_encode(['schema'=>1,'at'=>$now,'source'=>$file,'persistent'=>base64_encode($boot),'runtime'=>$runtimeRaw===null?null:base64_encode($runtimeRaw),'customCron'=>$cronRaw===null?null:base64_encode($cronRaw),'removed'=>$removed],JSON_THROW_ON_ERROR));
      foreach($changes as $path=>$bytes){if($bytes===null){if(is_file($path)&&!unlink($path))throw new RuntimeException('Empty native cron could not be removed');}else{ $mode=is_file($path)?(fileperms($path)&0777):0644;atomicFile($path,$bytes,$mode); }if($path===$cronPath)$cronChanged=true;}
      $changed=true;$state['observations']=0;$state['cronReloadPending']=$cronChanged||($state['cronReloadPending']??false);
    }
    if($changed||$retired){
      $id=hash('sha256',$now.':'.$fingerprint.':'.$desiredBoot.':'.implode(',',$retired));
      $state['events'][]=['id'=>$id,'at'=>$now,'actor'=>$actor,'removed'=>array_values(array_unique(array_merge($removed,$retired))),'pruned'=>$removed,'runtimeSynced'=>array_key_exists($runtime,$changes),'cronUpdated'=>$cronChanged];
    }
    atomicFile($statePath,json_encode($state,JSON_THROW_ON_ERROR));
    echo json_encode(['valid'=>true,'changed'=>$changed,'events'=>$state['events']??[],'cronReloadPending'=>$state['cronReloadPending']??false]);
} catch(Throwable $e){echo json_encode(['valid'=>false,'detail'=>$e->getMessage(),'events'=>[]]);exit(1);}
US_RECONCILE_PHP
    rc=$?
    rm -f -- "$catalog"
    exec {fd}>&-;exec {export_fd}>&-
    return "$rc"
}

usr_scripts_registry_ack() {
    local ids="$1" reload="${2:-false}" fd state="${USER_SCRIPTS_REGISTRY_FILE:-/run/user-scripts-schedule-registry.json}" tmp rc=0
    exec {fd}>"${USER_SCRIPTS_REGISTRY_LOCK:-/run/user-scripts-schedule-registry.lock}" || return 1
    flock -w 5 "$fd" || { exec {fd}>&-;return 1; }
    tmp=$(mktemp "$(dirname "$state")/.schedule-registry.XXXXXX") || { exec {fd}>&-;return 1; }
    jq --argjson ids "$ids" --argjson reload "$reload" '.events|=map(select(.id as $id|($ids|index($id))==null)) | if $reload then .cronReloadPending=false else . end' "$state" >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$state" || rc=$?
    rm -f -- "$tmp";exec {fd}>&-;return "$rc"
}

usr_scripts_verify_cron() {
    php /dev/stdin "$1" "$2" "${USER_SCRIPTS_NATIVE_HOOK_ROOT:-/usr/local/emhttp/plugins/user.scripts/cron}" <<'US_CRON_VERIFY'
<?php
try {
 [$catalogFile,$cronFile,$hooks]=array_slice($argv,1);$c=json_decode(file_get_contents($catalogFile),true,512,JSON_THROW_ON_ERROR);
 if(($c['valid']??false)!==true||!is_file($cronFile)||!is_readable($cronFile))throw new RuntimeException('Live scheduling evidence unavailable');
 function pathArg($s){$out='';$quote=null;$n=strlen($s);for($i=0;$i<$n;$i++){$ch=$s[$i];if($quote==="'"){if($ch==="'")$quote=null;else $out.=$ch;}elseif($quote==='"'){if($ch==='"')$quote=null;elseif($ch==='$'||$ch==='`')throw new RuntimeException('Expansion in launcher path refused');elseif($ch==='\\'&&$i+1<$n)$out.=$s[++$i];else $out.=$ch;}else{if($ch==="'"||$ch==='"')$quote=$ch;elseif($ch==='\\'&&$i+1<$n)$out.=$s[++$i];elseif(ctype_space($ch)||str_contains('$`;|&<>',$ch))throw new RuntimeException('Unexpected launcher arguments');else $out.=$ch;}}if($quote!==null)throw new RuntimeException('Unclosed launcher quoting');return $out;}
 function cronSignature($s){$s=trim(strtolower($s));$macros=['@hourly'=>'0 * * * *','@daily'=>'0 0 * * *','@midnight'=>'0 0 * * *','@weekly'=>'0 0 * * 0','@monthly'=>'0 0 1 * *','@yearly'=>'0 0 1 1 *','@annually'=>'0 0 1 1 *'];if($s==='@reboot')return 'reboot';$s=$macros[$s]??$s;$f=preg_split('/\s+/',$s);if(count($f)!==5)throw new RuntimeException('Unexpected cron field count');$names=[3=>['jan'=>1,'feb'=>2,'mar'=>3,'apr'=>4,'may'=>5,'jun'=>6,'jul'=>7,'aug'=>8,'sep'=>9,'oct'=>10,'nov'=>11,'dec'=>12],4=>['sun'=>0,'mon'=>1,'tue'=>2,'wed'=>3,'thu'=>4,'fri'=>5,'sat'=>6]];foreach($names as $i=>$map)$f[$i]=preg_replace_callback('/[a-z]+/',fn($m)=>isset($map[$m[0]])?(string)$map[$m[0]]:throw new RuntimeException('Unknown cron name'),$f[$i]);$result=[];foreach([[0,59],[0,23],[1,31],[1,12],[0,7]] as $i=>[$lo,$hi]){$values=[];foreach(explode(',',$f[$i]) as $piece){if(!preg_match('~^(\*|[0-9]+(?:-[0-9]+)?)(?:/([0-9]+))?$~D',$piece,$m))throw new RuntimeException('Invalid cron expression');$step=(int)($m[2]??1);if($step<1)throw new RuntimeException('Invalid cron step');if($m[1]==='*'){$a=$lo;$b=$hi;}elseif(str_contains($m[1],'-'))[$a,$b]=array_map('intval',explode('-',$m[1]));else{$a=(int)$m[1];$b=isset($m[2])?$hi:$a;}if($a<$lo||$b>$hi||$a>$b)throw new RuntimeException('Cron value out of range');for($v=$a;$v<=$b;$v+=$step)$values[$i===4&&$v===7?0:$v]=true;}ksort($values);$result[]=array_keys($values);}$result[]=[str_starts_with($f[2],'*'),str_starts_with($f[4],'*')];return json_encode($result);}
 $actual=[];$issues=[];
 foreach(explode("\n",file_get_contents($cronFile)) as $line){if(trim($line)===''||preg_match('/^\s*#/',$line)||!str_contains($line,'/user.scripts/startCustom.php'))continue;
  if(!preg_match('~^\s*(.*?)\s+/usr/local/emhttp/plugins/user\.scripts/startCustom\.php\s+(.+?)\s+>\s*/dev/null\s+2>&1\s*$~D',$line,$m)){$issues[]='Unrecognized User Scripts launcher line; no shell code executed';continue;}
  try{$path=pathArg($m[2]);$path=preg_replace('~^/usr/local/emhttp/plugins/user\.scripts/scripts/~','/boot/config/plugins/user.scripts/scripts/',$path);$actual[$path][]=cronSignature($m[1]);}catch(Throwable $e){$issues[]='Invalid live launcher timing/path: '.$e->getMessage();}
 }
 $wanted=[];
 foreach($c['jobs'] as $job){if(!$job['present']||!$job['enabled'])continue;
  if($job['frequency']==='custom'){$path=$job['path'];$wanted[$path]=true;$expected=cronSignature($job['event']?'@reboot':($job['cron']??''));if(!isset($actual[$path]))$issues[]=$job['name'].': active launcher missing';elseif(count($actual[$path])!==1)$issues[]=$job['name'].': duplicate live launchers';elseif($actual[$path][0]!==$expected)$issues[]=$job['name'].': live cron timing differs from schedule.json';}
  elseif(in_array($job['frequency'],['hourly','daily','weekly','monthly'],true)){if(!$job['cron'])$issues[]=$job['name'].': native dispatcher timing unavailable';$hook=$hooks.'/user.script.start.'.$job['frequency'].'.sh';if(!is_readable($hook)||!str_contains(file_get_contents($hook),'startSchedule.php'))$issues[]=$job['name'].': native dispatcher hook unavailable';}
 }
 foreach($actual as $path=>$times)if(!isset($wanted[$path]))$issues[]='Launcher has no installed enabled schedule: '.$path;
 echo json_encode(['schema'=>1,'valid'=>!$issues,'checkedAt'=>time(),'issues'=>array_values(array_unique($issues))],JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR);
 if($issues)exit(1);
}catch(Throwable $e){echo json_encode(['schema'=>1,'valid'=>false,'issues'=>[$e->getMessage()]]);exit(1);}
US_CRON_VERIFY
}
# END EMBEDDED USER SCRIPTS CATALOG
set -uo pipefail
umask 077
# Keep configured per-item holds when approving the same installed identity.
# Daily rolling tags need a shorter hold to avoid perpetually chasing rebuilds.
readonly APPROVAL_JQ='def approval($old;$identity;$allow;$kind;$epoch):
 (if ($old.identity // "")==$identity then $old else {} end) |
 .+{identity:$identity,allow:$allow,approvedAt:$epoch} |
 if $kind=="docker" and .candidateHoldHours==null and ($identity|test(":(nightly|develop|unstable)$")) then .candidateHoldHours=1 elif $kind=="docker" and .candidateHoldHours==null then .candidateHoldHours=6 else . end;'

STATE_DIR="${STATE_DIR:-/mnt/vault/cloud/logs/script/system_update_coordinator}"
STATUS_DIR="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}"
VAULT_MOUNT="${VAULT_MOUNT:-/mnt/vault}"
STATE_EXPORT_LOCK="${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}"
LOCK_FILE="${LOCK_FILE:-/run/system_update_coordinator.lock}"
ARR_BACKUP_GATE="${ARR_BACKUP_GATE:-/run/arr-appdata-coordination.lock}"
WATCHDOG_SCRIPT="${WATCHDOG_SCRIPT:-/boot/config/plugins/user.scripts/scripts/docker_service_watchdog/script}"
NATIVE_DOCKER_UPDATE="${NATIVE_DOCKER_UPDATE:-/usr/local/emhttp/plugins/dynamix.docker.manager/scripts/update_container}"
NATIVE_PLUGIN="${NATIVE_PLUGIN:-/usr/local/emhttp/plugins/dynamix.plugin.manager/scripts/plugin}"
NATIVE_OS_CHECK="${NATIVE_OS_CHECK:-/usr/local/emhttp/plugins/dynamix.plugin.manager/scripts/unraidcheck}"
NOTIFY_BIN="${NOTIFY_BIN:-/usr/local/emhttp/webGui/scripts/notify}"
ROLLBACK_ROOT="${ROLLBACK_ROOT:-/mnt/vault/backup/system_updates}"
POLICY_FILE="$STATE_DIR/state/policy.json"
STATE_FILE="$STATE_DIR/state/state.json"
LOG_FILE="$STATE_DIR/logs/system-update-coordinator.log"
MAX_RUNTIME_SECONDS=840
MAX_CHECKS_PER_RUN=4
CHECK_INTERVAL_SECONDS=21600
BACKUP_MAX_AGE_SECONDS=$((80*3600)) # Fallback only when no User Scripts schedule exists.
BACKUP_SCHEDULE_FILE="${BACKUP_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}"
BACKUP_FINISH_GRACE_SECONDS=43200
BACKUP_REASON=''
DOCKER_MAINTENANCE_DIR="${DOCKER_MAINTENANCE_DIR:-/run/docker-service-maintenance}"
APP_UPDATE_REQUEST_DIR="${APP_UPDATE_REQUEST_DIR:-/run/docker-update-requests}"
STACK_REPORT_RENDERER_LOCK_DIR="${STACK_REPORT_RENDERER_LOCK_DIR:-/run/media-stack-report-renderers}"
COORDINATION_WAIT_SECONDS="${COORDINATION_WAIT_SECONDS:-90}"
CURRENT_REQUEST='' REQUEST_KEEP=false GUARD_GLOBAL=false
PRODUCER_FDS=()
TMP_DIR='' START_EPOCH=0 RUN_ID='' RESULT=OK SUMMARY='' RECOVERY_REASON='' INSTALL_ACTIVE=false UPDATE_FD='' EXPORT_FD='' LEASE_FILE='' OWN_GATE_FD='' MAINT_FD='' EVENTS=0
log(){ local level="$1";shift;local line;line=$(OPS_RUN_ID="${RUN_ID:-$$}" usr_ops_log_line "$level" "${PHASE:-MAIN}" "$*");printf '%s\n' "$line";[[ ! -d "$STATE_DIR" ]] || usr_ops_append_log "$LOG_FILE" "$line"; }
valid_name(){ [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; }
same_repository(){
 local a="$1" b="$2"
 [[ -n "$a" && -n "$b" && "$a" != null && "$b" != null ]] || return 1
 [[ "${a##*/}" == *:* ]] || a+=:latest
 [[ "${b##*/}" == *:* ]] || b+=:latest
 [[ "$a" == "$b" ]]
}
bounded(){ timeout --signal=TERM --kill-after=5 "$@"; }
docker_cmd(){ bounded 30 docker "$@"; }
adapter(){ bounded 100 php "$TMP_DIR/native.php" "$@"; }
export_lock(){ exec {EXPORT_FD}>"$STATE_EXPORT_LOCK" && flock -s -w 20 "$EXPORT_FD"; }
export_unlock(){ [[ -z "${EXPORT_FD:-}" ]] || exec {EXPORT_FD}>&-; }
publish() {
    local from="$1" to="$2" staged='' rc=0
    [[ "$from" != "$to" && -f "$from" && ! -L "$to" && -d "${to%/*}" ]] || return 1
    if [[ "$to" == "$STATE_FILE" ]];then
      ae_checkpoint_guard "$from" "$to" || return 1
    fi
    export_lock || { export_unlock;return 1; }
    # /tmp is RAM; the destination is normally the vault. Cross-filesystem mv
    # copies over the live file and can expose partial JSON to other scripts.
    # Complete and sync a sibling first, then rename on the same filesystem.
    if [[ "$to" == "$STATE_FILE" && -f "$to" ]] && state_valid "$to";then
      local prior="${to%/*}/previous-state.json" link="${to%/*}/.previous-state.$$"
      if [[ -L "$prior" || -e "$link" ]] || ! ln -- "$to" "$link" || ! mv -f -- "$link" "$prior";then rm -f -- "$link";export_unlock;return 1;fi
    fi
    staged=$(mktemp "${to%/*}/.update-publish.XXXXXX") || rc=1
    if ((rc==0));then
        cat -- "$from" >"$staged" && chmod 600 "$staged" && sync -f "$staged" &&
          mv -f -- "$staged" "$to" && sync -f "${to%/*}" && rm -f -- "$from" || rc=$?
    fi
    [[ -z "$staged" || ! -e "$staged" ]] || rm -f -- "$staged"
    export_unlock
    return "$rc"
}
state_valid(){ ae_document_valid "$1" && jq -e '.schema==1 and (.items|type)=="object" and (.jobs|type)=="object" and (.outbox|type)=="array" and (.normalDeliveryIds==null or ((.normalDeliveryIds|type)=="array" and all(.normalDeliveryIds[];type=="string")))' "$1" >/dev/null 2>&1; }
mutate(){ jq "$@" "$STATE_FILE" >"$TMP_DIR/state.next" && state_valid "$TMP_DIR/state.next" && publish "$TMP_DIR/state.next" "$STATE_FILE"; }
policy_valid(){ jq -e '
 .schema==1 and (.enabled|type)=="boolean" and (.docker|type)=="object" and (.plugins|type)=="object" and
 all(.docker[],.plugins[];(.allow|type)=="boolean" and (.identity|type)=="string" and (.candidateHoldHours==null or ((.candidateHoldHours|type)=="number" and .candidateHoldHours==(.candidateHoldHours|floor) and .candidateHoldHours>=1 and .candidateHoldHours<=168))) and
 (.windows==null or ((.windows|type)=="array" and (.windows|length)>=1 and (.windows|length)<=4 and
   all(.windows[];(.start|test("^([01][0-9]|2[0-3]):[0-5][0-9]$")) and (.end|test("^([01][0-9]|2[0-3]):[0-5][0-9]$")) and .start<.end) and
   (.windows==(.windows|sort_by(.start))) and ([range(1;(.windows|length)) as $i|.windows[$i-1].end<=.windows[$i].start]|all) and .window==.windows[0])) and
 (.window.start|type)=="string" and (.window.end|type)=="string" and
 (.window.start|test("^([01][0-9]|2[0-3]):[0-5][0-9]$")) and (.window.end|test("^([01][0-9]|2[0-3]):[0-5][0-9]$")) and .window.start<.window.end and
 ((.limits.dailyTotal // 8)|type)=="number" and ((.limits.dailyDocker // .limits.dailyTotal // 6)|type)=="number" and ((.limits.dailyPlugins // 2)|type)=="number" and ((.limits.candidateHoldHours // 24)|type)=="number" and
 ((.limits.dailyTotal // 8)|floor)==(.limits.dailyTotal // 8) and (.limits.dailyTotal // 8)>=1 and (.limits.dailyTotal // 8)<=16 and
 ((.limits.dailyDocker // .limits.dailyTotal // 6)|floor)==(.limits.dailyDocker // .limits.dailyTotal // 6) and (.limits.dailyDocker // .limits.dailyTotal // 6)>=1 and (.limits.dailyDocker // .limits.dailyTotal // 6)<=12 and
 (.limits.dailyDocker==null or .limits.dailyTotal==(.limits.dailyDocker+(.limits.dailyPlugins // 2))) and
 ((.limits.dailyPlugins // 2)|floor)==(.limits.dailyPlugins // 2) and (.limits.dailyPlugins // 2)>=0 and (.limits.dailyPlugins // 2)<=4 and (.limits.dailyPlugins // 2)<=(.limits.dailyTotal // 8) and
 ((.limits.candidateHoldHours // 24)|floor)==(.limits.candidateHoldHours // 24) and (.limits.candidateHoldHours // 24)>=1 and (.limits.candidateHoldHours // 24)<=168 and
 ((.reportTime // "23:15")|type)=="string" and ((.reportTime // "23:15")|test("^([01][0-9]|2[0-3]):[0-5][0-9]$")) and
 ((.limits.imageMaxBytes // 4294967296)|type)=="number" and ((.limits.imageMaxBytes // 4294967296)|floor)==(.limits.imageMaxBytes // 4294967296) and
 (.limits.imageMaxBytes // 4294967296)>=1073741824 and (.limits.imageMaxBytes // 4294967296)<=8589934592
 ' "$1" >/dev/null 2>&1; }
policy_update(){ jq "$@" "$POLICY_FILE" >"$TMP_DIR/policy.next" && policy_valid "$TMP_DIR/policy.next" && publish "$TMP_DIR/policy.next" "$POLICY_FILE"; }
event(){
 local importance="$1" subject="$2" detail="$3" key="$4" id
 id=$(printf '%s' "$key"|sha256sum|cut -d' ' -f1)
 jq -n --arg eventKey "$key" --arg detail "$detail" --arg subject "$subject" --arg id "$id" --arg importance "$importance" --argjson now "$(date +%s)" '
   def pieces: if utf8bytelength>10000 then [range(0;length;2000) as $i | .[$i:$i+2000]] else [.] end;
   ($detail|split("\n")|map(pieces)|add) as $lines |
   (reduce $lines[] as $line ([""]; if ((.[-1]+"\n"+$line)|utf8bytelength)>11000 then .+[$line] else .[-1]+=(if .[-1]=="" then "" else "\n" end)+$line end)) as $pages |
   [range(0;$pages|length) as $i|{eventKey:$eventKey,jobId:(if ($eventKey|test("^(installed|startup|attention|verified|recovered):")) then ($eventKey|sub("^[^:]+:";"")) else null end),deliverImmediately:($eventKey|startswith("recovered:")),id:($id+(if ($pages|length)>1 then ":"+($i|tostring) else "" end)),importance:$importance,subject:($subject+(if ($pages|length)>1 then " (part "+(($i+1)|tostring)+"/"+($pages|length|tostring)+")" else "" end)),detail:$pages[$i],at:$now}]' >"$TMP_DIR/events.next" || return 1
 mutate --slurpfile events "$TMP_DIR/events.next" --argjson now "$(date +%s)" '
   reduce $events[0][] as $e (.;if any(.outbox[];.id==$e.id) or (.delivered[$e.id] // 0)>$now-86400 then . else .outbox+=[$e] end)' || return 1
 EVENTS=$((EVENTS+1))
}

calendar_eval() {
    # One timezone-aware calendar serves window selection, finish-by guards and
    # reporting. External app configuration is read only by the watchdog CLI.
    local mode="$1" now="$2" reserve="${3:-0}" name="${4:-}" kind="${5:-docker}" manifest="${6:-}" catalog="" rc=0
    [[ -n "$manifest" ]] || manifest='{}'
    {
      catalog=$(mktemp "${TMP_DIR:-/tmp}/script-catalog.XXXXXX") || return 1
      if ! usr_scripts_catalog "$BACKUP_SCHEDULE_FILE" "${USER_SCRIPTS_PHYSICAL_ROOT:-$(dirname "$BACKUP_SCHEDULE_FILE")/scripts}" >"$catalog";then cat "$catalog";rm -f "$catalog";return 1;fi
    }
    php -r '
      [$mode,$now,$reserve,$name,$kind,$policyPath,$scriptPath,$catalogPath]=array_slice($argv,1);$now=(int)$now;$reserve=(int)$reserve;
      $catalog=json_decode(file_get_contents($catalogPath),true,512,JSON_THROW_ON_ERROR);if(($catalog["valid"]??false)!==true)throw new Exception("Script catalogue unavailable");$scripts=$catalog["jobs"];
      $p=json_decode(file_get_contents($policyPath),true,512,JSON_THROW_ON_ERROR);$windows=$p["windows"]??[$p["window"]];$zone=new DateTimeZone("Asia/Singapore");
      $today=(new DateTimeImmutable("@".$now))->setTimezone($zone)->setTime(0,0);$spans=[];
      for($d=0;$d<3;$d++)foreach($windows as $w){$day=$today->modify("+$d day");$a=new DateTimeImmutable($day->format("Y-m-d")." ".$w["start"],$zone);$b=new DateTimeImmutable($day->format("Y-m-d")." ".$w["end"],$zone);$spans[]=["start"=>$a->getTimestamp(),"end"=>$b->getTimestamp(),"id"=>$day->format("Y-m-d").":".$w["start"]];}
      usort($spans,fn($a,$b)=>$a["start"]<=>$b["start"]);$current=null;$next=null;
      foreach($spans as $s)if($s["start"]<=$now&&$now<$s["end"])$current=$s;
      // Next reassessment follows the current native coordinator cron, including
      // a renamed folder retaining its logical OPS_SCRIPT_ID.
      $polls=array_values(array_filter($scripts,fn($j)=>($j["role"]==="system_update_coordinator"||$j["name"]==="system_update_coordinator")&&$j["present"]&&$j["enabled"]&&$j["cron"]));
      foreach($polls as $poll){$f=preg_split("/\\s+/",$poll["cron"]);$mm=values($f[0],0,59);$hh=values($f[1],0,23);$dom=values($f[2],1,31);$months=values($f[3],1,12);$dow=values($f[4],0,7);if(in_array(7,$dow,true))$dow[]=0;
        for($d=0;$d<400;$d++){$day=$today->modify("+$d day");if(!in_array((int)$day->format("n"),$months,true))continue;$dm=in_array((int)$day->format("j"),$dom,true);$dw=in_array((int)$day->format("w"),$dow,true);$match=!str_starts_with($f[2],"*")&&!str_starts_with($f[4],"*")?($dm||$dw):($dm&&$dw);if(!$match)continue;$found=false;
          foreach($windows as $w)foreach($hh as $h)foreach($mm as $m){$clock=sprintf("%02d:%02d",$h,$m);$at=$day->setTime($h,$m)->getTimestamp();if($at>=$now&&$clock>=$w["start"]&&$clock<$w["end"]){if($next===null||$at<$next)$next=$at;$found=true;}}if($found)break;
        }
      }
      if(!$polls)$current=null;
      if($mode==="next"){echo json_encode(["at"=>$next]);exit;}
      if($mode==="window"){echo json_encode(["ready"=>$current!==null,"current"=>$current,"nextAttemptAt"=>$next]);exit;}
      $manifest=json_decode(stream_get_contents(STDIN),true,512,JSON_THROW_ON_ERROR);
      if(($manifest["verified"]??false)!==true){echo json_encode(["ready"=>false,"detail"=>$manifest["detail"]??"Native schedule evidence unavailable","retryAt"=>$next]);exit;}
      function values($expr,$lo,$hi){
        $out=[];foreach(explode(",",strtolower($expr)) as $part){
          if(!preg_match("~^(\\*|[0-9]+(?:-[0-9]+)?)(?:/([0-9]+))?$~D",$part,$m))throw new Exception("Unsupported cron syntax");
          $step=isset($m[2])?(int)$m[2]:1;if($step<1)throw new Exception("Invalid cron step");
          if($m[1]==="*"){ $a=$lo;$b=$hi; }elseif(str_contains($m[1],"-")){[$a,$b]=array_map("intval",explode("-",$m[1]));}else{$a=(int)$m[1];$b=isset($m[2])?$hi:$a;}
          if($a<$lo||$b>$hi||$a>$b)throw new Exception("Invalid cron range");for($v=$a;$v<=$b;$v+=$step)$out[$v]=true;
        }return array_keys($out);
      }
      function occurrence($event,$now){
        $z=new DateTimeZone($event["timezone"]??"Asia/Singapore");$f=preg_split("/\\s+/",trim($event["cron"]));if(count($f)!==5)throw new Exception("Invalid schedule");
        $mins=values($f[0],0,59);$hours=values($f[1],0,23);$dom=values($f[2],1,31);$months=values($f[3],1,12);$dow=values($f[4],0,7);if(in_array(7,$dow,true))$dow[]=0;
        $duration=(int)($event["durationSeconds"]??0);if($duration<0||$duration>86400)throw new Exception("Invalid interval");
        $day=(new DateTimeImmutable("@".$now))->setTimezone($z)->setTime(0,0)->modify("-1 day");$future=null;$activeUntil=0;
        for($d=0;$d<10;$d++,$day=$day->modify("+1 day")){
          if(!in_array((int)$day->format("n"),$months,true))continue;
          $dm=in_array((int)$day->format("j"),$dom,true);$dw=in_array((int)$day->format("w"),$dow,true);
          $match=!str_starts_with($f[2],"*")&&!str_starts_with($f[4],"*")?($dm||$dw):($dm&&$dw);if(!$match)continue;
          foreach($hours as $h)foreach($mins as $m){$at=$day->setTime($h,$m)->getTimestamp();if($at<=$now&&$at+$duration>$now)$activeUntil=max($activeUntil,$at+$duration);if($at>=$now&&($future===null||$at<$future))$future=$at;}
        }return [$future,$activeUntil];
      }
      $events=$manifest["events"]??[];
      $related=["backup_cache_appdata","backup_boot_disk"];
      if($kind==="plugin")$related=array_merge($related,["media_cleanup","media_torrent_management","media_plex_dbrepair","media_integrity_audit"]);
      if($kind==="docker"){
        if(preg_match("/sonarr|radarr|sabnzbd|qbittorrent/",$name))$related=array_merge($related,["media_cleanup","media_torrent_management"]);
        if(preg_match("/plex|kometa|metafusion|imagemaid/",$name))$related=array_merge($related,["media_plex_dbrepair"]);
        if($name==="bazarr")$related[]="media_integrity_audit";
      }
      foreach($scripts as $s){if(!in_array($s["role"],$related,true)&&!in_array($s["name"],$related,true))continue;if(!$s["present"]||!$s["enabled"]||$s["event"])continue;if(!$s["cron"])throw new Exception("Native User Scripts timing unavailable");$events[]=["label"=>$s["name"],"cron"=>$s["cron"],"timezone"=>"Asia/Singapore","durationSeconds"=>60];}

      $holds=[];$first=null;
      if($current===null)$holds[]=["label"=>"Outside approved update windows","at"=>($next??$now)];
      elseif($now+$reserve>$current["end"])$holds[]=["label"=>"Not enough time to finish before update window closes","at"=>$current["end"]];
      foreach($events as $event){[$at,$active]=occurrence($event,$now);if($at!==null&&($first===null||$at<$first["at"]))$first=["label"=>$event["label"],"at"=>$at];
        if($active>$now)$holds[]=["label"=>"Protected scheduled interval: ".$event["label"],"at"=>$active];
        elseif($at!==null&&$at<=$now+$reserve)$holds[]=["label"=>"Finish-by buffer before ".$event["label"],"at"=>$at];
      }
      $detail=count($holds)?implode("; ",array_map(fn($h)=>$h["label"]." (".(new DateTimeImmutable("@".$h["at"]))->setTimezone($zone)->format("Y-m-d H:i T").")",$holds)):"Quiet interval verified; update budget fits before scheduled work";
      echo json_encode(["ready"=>!count($holds),"detail"=>$detail,"holds"=>$holds,"nextEvent"=>$first,"retryAt"=>$next,"reservedSeconds"=>$reserve]);
    ' "$mode" "$now" "$reserve" "$name" "$kind" "$POLICY_FILE" "$BACKUP_SCHEDULE_FILE" "$catalog" <<<"$manifest" || rc=$?
    [[ -z "$catalog" ]] || rm -f -- "$catalog"
    return "$rc"
}
resolve_readiness_provider() {
    [[ -f "$WATCHDOG_SCRIPT" ]] && return 0
    local catalogue path
    catalogue=$(usr_scripts_catalog "$BACKUP_SCHEDULE_FILE" "${USER_SCRIPTS_PHYSICAL_ROOT:-$(dirname "$BACKUP_SCHEDULE_FILE")/scripts}") || return 1
    path=$(jq -er '.scriptsRoot as $root|[.roles|to_entries[]|select(.value=="docker_service_watchdog")|($root+"/"+.key+"/script")]|select(length==1)|.[0]' <<<"$catalogue") || { SUMMARY='Required Docker update readiness provider is absent; configure a replacement. Safety checks remain enabled';return 1; }
    WATCHDOG_SCRIPT="$path"
}
scheduled_work_guard() {
    local kind="$1" name="$2" phase="${3:-prepare}" manifest='{"verified":true,"events":[]}' reserve=1200
    [[ "$phase" != dispatch ]] || reserve=780
    if [[ "$kind" == docker ]];then
      resolve_readiness_provider || return 1
      if ! bounded 40 /bin/bash "$WATCHDOG_SCRIPT" --update-schedule "$name" >"$TMP_DIR/native-schedule.json" 2>"$TMP_DIR/native-schedule.err" || ! jq -e '.schema==1 and (.events|type)=="array"' "$TMP_DIR/native-schedule.json" >/dev/null 2>&1;then
        SUMMARY="$name native schedule could not be verified; update deferred";return 1
      fi
      manifest=$(cat "$TMP_DIR/native-schedule.json")
    fi
    calendar_eval guard "$(date +%s)" "$reserve" "$name" "$kind" "$manifest" >"$TMP_DIR/schedule-guard.json" 2>"$TMP_DIR/schedule-guard.err" || { SUMMARY="$name schedule syntax/interface unverified; no update started";return 1; }
    SUMMARY=$(jq -r .detail "$TMP_DIR/schedule-guard.json")
    jq -e '.ready==true' "$TMP_DIR/schedule-guard.json" >/dev/null
}

window_open(){ calendar_eval window "$(date +%s)" | jq -e '.ready==true' >/dev/null; }

within_budget(){ (( $(date +%s)<START_EPOCH+MAX_RUNTIME_SECONDS-${1:-0} )); }
write_adapter(){ cat >"$TMP_DIR/native.php" <<'NATIVEPHP'
<?php
// Read-only adapter. Installation remains with Unraid's native entry points.
declare(strict_types=1);
error_reporting(E_ERROR|E_PARSE);
$_SERVER['DOCUMENT_ROOT']='/usr/local/emhttp';$_SERVER['REQUEST_URI']='';$docroot='/usr/local/emhttp';
require_once "$docroot/webGui/include/Wrappers.php";
require_once "$docroot/plugins/dynamix.docker.manager/include/DockerClient.php";
function output(array $data):never {echo json_encode($data,JSON_THROW_ON_ERROR|JSON_UNESCAPED_SLASHES)."\n";exit;}
function pluginRecord(string $path):array {
 $xml=@simplexml_load_file($path,'SimpleXMLElement',LIBXML_NONET);if(!$xml)throw new RuntimeException('Invalid plugin XML');
 $a=$xml->attributes();return ['version'=>(string)$a['version'],'url'=>(string)$a['pluginURL'],'min'=>(string)$a['min'],'max'=>(string)$a['max'],'sha256'=>hash_file('sha256',$path)];
}
try {
 $mode=$argv[1]??'';$client=new DockerClient();$templates=new DockerTemplates();
 if($mode==='inventory'){
  $docker=[];foreach($client->getDockerContainers() as $row){$name=$row['Name'];$inspect=$client->getContainerDetails($name);$template=$templates->getUserTemplate($name);$repo='';
   if($template && is_file($template)&&!is_link($template)){$x=@simplexml_load_file($template,'SimpleXMLElement',LIBXML_NONET);$repo=$x?(string)$x->Repository:'';}
   $docker[$name]=['name'=>$name,'id'=>$inspect['Id']??'','imageId'=>$inspect['Image']??'','runtimeImage'=>$inspect['Config']['Image']??'','repository'=>$repo,'running'=>(bool)($inspect['State']['Running']??false),'health'=>$inspect['State']['Health']['Status']??'none','template'=>$template?:'','templateHash'=>$template?hash_file('sha256',$template):'','managed'=>$inspect['Config']['Labels']['net.unraid.docker.managed']??''];
  }
  $plugins=[];foreach(glob('/var/log/plugins/*.plg') as $path){$name=basename($path);$plugins[$name]=['name'=>$name,'installed'=>pluginRecord($path)];}
  output(['schema'=>1,'docker'=>$docker?:new stdClass(),'plugins'=>$plugins?:new stdClass(),'complete'=>true]);
 }
 if($mode==='docker-check'||$mode==='docker-local'){
  $repo=$argv[2]??'';if(!$repo||strlen($repo)>512)throw new RuntimeException('Invalid repository');$u=new DockerUpdate();
  $name=$argv[3]??'';$reference=$repo;
  if($name!=='') {if(!preg_match('/^[A-Za-z0-9][A-Za-z0-9_.-]*$/D',$name))throw new RuntimeException('Invalid container');$d=$client->getContainerDetails($name);$reference=$d['Image']??'';if(!$reference)throw new RuntimeException('Container image unavailable');}
  // The installed container, not a shared mutable tag, owns this evidence.
  // A Plex pull must not make a second, older Plex container look current.
  $inspect=$client->getDockerJSON('/images/'.$reference.'/json');$local=null;
  $normalize=static function(string $v):string {$v=preg_replace('/:[^\/]+$/','',explode('@',$v)[0]);$v=preg_replace('#^(docker.io|index.docker.io|registry-1.docker.io)/#','',$v);if(!str_contains($v,'/'))$v='library/'.$v;return $v;};
  foreach($inspect['RepoDigests']??[] as $digest){$parts=explode('@',$digest,2);if(count($parts)===2&&$normalize($parts[0])===$normalize($repo))$local=$parts[1];}
  $provenance='docker-image-metadata';$cachePath=$argv[4]??'';
  // Native image cleanup can remove RepoDigests from an image still used by
  // the other Plex container. Reuse only evidence bound to this exact image,
  // container and repository; a newly recreated container cannot inherit it.
  if(!$local&&$name!==''&&$cachePath!==''&&is_file($cachePath)&&!is_link($cachePath)&&filesize($cachePath)<8388608){
   $cache=json_decode(file_get_contents($cachePath),true);$old=$cache['items']['docker:'.$name]['evidence']??[];
   if(($old['imageId']??'')===$reference&&($old['containerId']??'')===($d['Id']??null)&&($old['identity']??'')===$repo&&in_array($old['installedDigestSource']??'',['docker-image-metadata','verified-image-cache'],true)){$local=$old['local']??null;$provenance='verified-image-cache';}
  }
  if(!is_string($local)||!preg_match('/^sha256:[a-f0-9]{64}$/D',$local))throw new RuntimeException('Installed digest unavailable');if($mode==='docker-local')output(['schema'=>1,'local'=>$local,'imageId'=>$reference,'containerId'=>$d['Id']??null,'identity'=>$repo,'installedDigestSource'=>$provenance]);$remote=$u->getRemoteVersionV2($repo);
  if(!is_string($remote)||!preg_match('/^sha256:[a-f0-9]{64}$/D',$remote))throw new RuntimeException('Registry digest unavailable');
  output(['schema'=>1,'remote'=>$remote,'local'=>$local,'available'=>$local!==$remote,'imageId'=>$reference,'containerId'=>$d['Id']??null,'identity'=>$repo,'installedDigestSource'=>$provenance]);
 }
 if($mode==='plugin-check'){
  $name=$argv[2]??'';if(!preg_match('/^[a-zA-Z0-9_.-]+\.plg$/D',$name))throw new RuntimeException('Invalid plugin name');
  $installed=pluginRecord('/var/log/plugins/'.$name);$candidate=pluginRecord('/tmp/plugins/'.$name);
  require_once "$docroot/plugins/dynamix.plugin.manager/include/PluginHelpers.php";
  $busy=plugin_task_busy($name);
  $version=parse_ini_file('/etc/unraid-version')['version']??'';
  $compatible=(!$candidate['min']||version_compare($version,$candidate['min'],'>='))&&(!$candidate['max']||version_compare($version,$candidate['max'],'<='));
  output(['schema'=>1,'installed'=>$installed,'candidate'=>$candidate,'busy'=>$busy,'compatible'=>$compatible,'available'=>version_compare($candidate['version'],$installed['version'],'>')]);
 }
 if($mode==='definition'){
  $name=$argv[2]??'';$d=$client->getContainerDetails($name);$path=$templates->getUserTemplate($name);if(!$d||!$path)throw new RuntimeException('Container/template unavailable');
  $x=@simplexml_load_file($path,'SimpleXMLElement',LIBXML_NONET);if(!$x)throw new RuntimeException('Template XML invalid');$env=[];
  $all=[];foreach($d['Config']['Env']??[] as $item){[$key,$val]=array_pad(explode('=',$item,2),2,'');$all[$key]=$val;}
  foreach($x->Config as $c){if(strtolower((string)$c['Type'])==='variable'){$key=(string)$c['Target'];$env[$key]=$all[$key]??null;}}
  $host=[];foreach(['Binds','PortBindings','NetworkMode','Privileged','CapAdd','CapDrop','Devices','DeviceRequests','SecurityOpt','ReadonlyRootfs','RestartPolicy','Memory','NanoCpus','CpusetCpus','ExtraHosts','Dns','DnsSearch','GroupAdd','Ulimits','LogConfig','ShmSize'] as $key)$host[$key]=$d['HostConfig'][$key]??null;
  $net=[];foreach($d['NetworkSettings']['Networks']??[] as $network=>$details)$net[$network]=$details['IPAMConfig']??null;ksort($net);ksort($env);
  $labels=[];foreach(['net.unraid.docker.managed'] as $key)$labels[$key]=$d['Config']['Labels'][$key]??null;
  output(['schema'=>1,'name'=>$name,'id'=>$d['Id'],'imageId'=>$d['Image'],'runtimeImage'=>$d['Config']['Image'],'running'=>$d['State']['Running'],'health'=>$d['State']['Health']['Status']??'none','template'=>$path,'templateHash'=>hash_file('sha256',$path),'definition'=>['host'=>$host,'networks'=>$net,'userEnv'=>$env,'labels'=>$labels,'user'=>$d['Config']['User']??'','workingDir'=>$d['Config']['WorkingDir']??'']]);
 }
 throw new RuntimeException('Unknown adapter mode');
}catch(Throwable $e){fwrite(STDERR,"Native update evidence unavailable; no installer action performed by adapter.\n");exit(1);}
NATIVEPHP
}

initialize() {
    mountpoint -q "$VAULT_MOUNT" || { printf 'Required vault unavailable; no update started.\n' >&2;return 1; }
    [[ ! -L "$STATE_DIR" && ! -L "$STATUS_DIR" ]] || return 1
    usr_ops_storage_prepare "$STATE_DIR" || return 1
    mkdir -p "$STATE_DIR" "$STATUS_DIR" || return 1
    for file in "$STATE_FILE" "$POLICY_FILE" "$LOG_FILE";do [[ ! -L "$file" ]] || return 1;done
    TMP_DIR=$(mktemp -d /tmp/system-update-coordinator.XXXXXX) || return 1
    write_adapter
    if [[ ! -f "$STATE_FILE" ]];then jq -n --argjson now "$(date +%s)" '{schema:1,items:{},jobs:{},outbox:[],delivered:{},checks:{},retired:{},installedAt:$now}' >"$TMP_DIR/initial";publish "$TMP_DIR/initial" "$STATE_FILE" || return 1;fi
    state_valid "$STATE_FILE" || { log ERROR 'State invalid; preserved; updates prohibited';return 1; }
    if [[ ! -f "$POLICY_FILE" ]];then
      adapter inventory >"$TMP_DIR/initial-inventory" || return 1
      jq "$APPROVAL_JQ"' (now|floor) as $epoch |
        {schema:1,enabled:true,window:{start:"13:15",end:"15:30"},windows:[{start:"13:15",end:"15:30"},{start:"21:15",end:"23:00"}],reportTime:"23:15",limits:{dailyTotal:8,dailyDocker:6,dailyPlugins:2,candidateHoldHours:24,imageMaxBytes:4294967296},
         docker:(.docker|with_entries(.value=approval({};.value.repository;(.value.repository|length>0);"docker";$epoch))),
         plugins:(.plugins|with_entries(.value=approval({};.value.installed.url;(.key!="unRAIDServer.plg" and (.value.installed.url|startswith("https://")));"plugin";$epoch)))}' "$TMP_DIR/initial-inventory" >"$TMP_DIR/policy.initial" || return 1
      policy_valid "$TMP_DIR/policy.initial" && publish "$TMP_DIR/policy.initial" "$POLICY_FILE" || return 1
    fi
    policy_valid "$POLICY_FILE" || { log ERROR 'Policy invalid; preserved; updates prohibited';return 1; }
    # Preserve retry eligibility when upgrading an already queued daily report.
    if jq -e '.normalDeliveryIds==null and any(.outbox[];.importance=="normal" and (.subject|startswith("Daily update summary")))' "$STATE_FILE" >/dev/null;then
      mutate '.normalDeliveryIds=[.outbox[]|select(.importance=="normal")|.id]' || return 1
    fi
}

reconcile_script_schedules() {
    local result="$TMP_DIR/script-reconcile.json" row id ids='[]' reload=false
    if ! usr_scripts_reconcile "$BACKUP_SCHEDULE_FILE" "${USER_SCRIPTS_PHYSICAL_ROOT:-$(dirname "$BACKUP_SCHEDULE_FILE")/scripts}" system_update_coordinator >"$result";then
      SUMMARY=$(jq -r '.detail // "User Scripts schedule catalogue unavailable"' "$result" 2>/dev/null);return 1
    fi
    if [[ $(jq -r '.cronReloadPending // false' "$result") == true ]];then
      bounded 12 update_cron || { SUMMARY='Native User Scripts cron reload pending; source metadata retained';return 1; };reload=true
    fi
    while IFS= read -r row;do
      id=$(jq -r .id <<<"$row")
      event normal 'User Scripts schedule inventory reconciled' "$(jq -r '"Retired scripts/references: "+(if (.removed|length)>0 then (.removed|join(", ")) else "none" end)+". Runtime schedule synchronized: "+(.runtimeSynced|tostring)+". Native custom cron updated: "+(.cronUpdated|tostring)+". Two stable observations confirmed the source; active jobs and held locks were preserved. Remaining script settings/descriptions and historical logs were retained. No script payload or held lock was deleted."' <<<"$row")" "script-schedule:$id" || return 1
      ids=$(jq -nc --argjson ids "$ids" --arg id "$id" '$ids+[$id]')
    done < <(jq -c '.events[]?' "$result")
    if [[ "$ids" != '[]' || "$reload" == true ]];then usr_scripts_registry_ack "$ids" "$reload" || return 1;fi
}
verify_live_schedule_timing() {
    local catalog="$TMP_DIR/cron-catalog.json" cron="$TMP_DIR/live.cron" result="$TMP_DIR/cron-verification.json" old issue signature
    old=$(jq -r 'if .scheduleVerification.valid==false then false else true end' "$STATE_FILE")
    usr_scripts_catalog "$BACKUP_SCHEDULE_FILE" "${USER_SCRIPTS_PHYSICAL_ROOT:-$(dirname "$BACKUP_SCHEDULE_FILE")/scripts}" >"$catalog" || return 1
    bounded 8 crontab -c /etc/cron.d -l >"$cron" || return 1
    usr_scripts_verify_cron "$catalog" "$cron" >"$result" || true
    jq -e '.schema==1 and (.valid|type)=="boolean" and (.issues|type)=="array"' "$result" >/dev/null || return 1
    mutate --slurpfile result "$result" '.scheduleVerification=$result[0]' || return 1
    if ! jq -e .valid "$result" >/dev/null;then
        RESULT=ATTENTION
        issue=$(jq -r '.issues|join("; ")' "$result");signature=$(jq -c .issues "$result"|sha256sum|cut -d ' ' -f1)
        event warning 'User Scripts scheduling requires attention' "$issue. Update discovery continues; new installations wait until live timing matches the dynamic schedule. No application configuration was changed." "cron-drift:$signature" || return 1
    elif [[ "$old" == false ]];then event normal 'User Scripts scheduling restored' 'Live launchers and normalized timing now match installed enabled schedules; normal installation eligibility can resume.' cron-restored || return 1;fi
}

report_retired_updates() {
    local row key name id
    while IFS= read -r row;do
      key=$(jq -r .key <<<"$row");name=$(jq -r .value.name <<<"$row");id=$(jq -r .value.retiredAt <<<"$row")
      event normal 'Removed application/plugin retired from updates' "$name: absent from two complete inventories. Update approval, future scheduling checks and active update tracking were retired. Historical recovery evidence and logs were retained; no application was recreated or started." "retired-update:$key:$id" || return 1
      mutate --arg key "$key" --argjson now "$(date +%s)" '.retired[$key].reportedAt=$now' || return 1
    done < <(jq -c '.retired|to_entries[]|select(.value.reportedAt==null)' "$STATE_FILE")
    prune_update_requests
}

collect_inventory() {
    docker_cmd info >/dev/null || return 1
    adapter inventory >"$TMP_DIR/inventory.json" || return 1
    docker_cmd container ls -a --format '{{.Names}}' | jq -Rsc 'split("\n")|map(select(length>0))|sort' >"$TMP_DIR/docker-names.json" || return 1
    jq -e --slurpfile names "$TMP_DIR/docker-names.json" '(.docker|keys|sort)==$names[0]' "$TMP_DIR/inventory.json" >/dev/null || return 1
    jq -e '.schema==1 and .complete==true and (.docker|type)=="object" and (.plugins|type)=="object"' "$TMP_DIR/inventory.json" >/dev/null || return 1
    # A failed/partial inventory never retires anything. Two full observations
    # retire old identities; a stopped, installed container remains present.
    mutate --slurpfile inv "$TMP_DIR/inventory.json" --argjson now "$(date +%s)" '
      .inventory=$inv[0] |
      .items |= with_entries(.value as $old |
        (if $old.kind=="docker" then $inv[0].docker[$old.name] else $inv[0].plugins[$old.name] end) as $live |
        if $live==null then .value.missingScans=((.value.missingScans // 0)+1) else .value.missingScans=0 end) |
      reduce (.items|to_entries[]|select(.value.missingScans>=2)) as $r (.;.retired[$r.key]=($r.value+{retiredAt:$now})|del(.items[$r.key])) |
      .retired |= with_entries(select(.value.retiredAt>=$now-90*86400))' || return 1
    # Forget deleted approvals automatically; never grant approval again merely
    # because a different installation later reuses the name.
    policy_update --slurpfile state "$STATE_FILE" '
      .docker |= with_entries(select($state[0].retired["docker:"+.key]==null)) |
      .plugins |= with_entries(select($state[0].retired["plugin:"+.key]==null))' || return 1
    mutate --slurpfile inv "$TMP_DIR/inventory.json" --argjson now "$(date +%s)" '
      [($inv[0].docker|to_entries[]|{kind:"docker",name:.key,identity:.value.repository}),
       ($inv[0].plugins|to_entries[]|{kind:"plugin",name:.key,identity:.value.installed.url})] as $live |
      reduce $live[] as $v (.;($v.kind+":"+$v.name) as $key |
        .items[$key]=((.items[$key] // ($v+{firstSeen:$now,checkedAt:0,missingScans:0})) |
          if .identity!=$v.identity then $v+{firstSeen:$now,checkedAt:0,missingScans:0,identityChanged:true} else . end) |
        del(.retired[$key]))'

}

adapter_compatible() {
    local os;os=$(sed -n 's/^version="\([^"]*\)"/\1/p' /etc/unraid-version)
    [[ "$os" == 7.* ]] || return 1
    php -r 'exit(PHP_VERSION_ID>=80100?0:1);' || return 1
    [[ -x "$NATIVE_DOCKER_UPDATE" && -x "$NATIVE_PLUGIN" ]] || return 1
    grep -Fq 'getUserTemplate($value)' "$NATIVE_DOCKER_UPDATE" &&
      grep -Fq 'pullImage_nchan($Name, $Repository)' "$NATIVE_DOCKER_UPDATE" &&
      grep -Fq 'connectExtraNetworks(' "$NATIVE_DOCKER_UPDATE" &&
      grep -Fq 'Usage: plugin update PLUGIN' "$NATIVE_PLUGIN"
}

check_updates() {
    local key kind name identity now count=0 candidate available check_rc data previous_failures
    PHASE=check;now=$(date +%s)
    while IFS=$'\t' read -r key kind name identity;do
      ((count<MAX_CHECKS_PER_RUN)) && within_budget 180 || break
      count=$((count+1));check_rc=0
      previous_failures=$(jq -r --arg key "$key" '.items[$key].checkFailures // 0' "$STATE_FILE")
      if [[ "$kind" == docker ]];then
        if [[ -z "$identity" || "$identity" == *@* ]];then
          mutate --arg key "$key" --argjson now "$now" '.items[$key].checkedAt=$now | .items[$key].available=false | .items[$key].checkStatus="PINNED_OR_UNMANAGED"' || return 1
          continue
        fi
        adapter docker-check "$identity" "$name" "$STATE_FILE" >"$TMP_DIR/check.json" 2>"$TMP_DIR/check.err" || check_rc=$?
      elif [[ "$name" == unRAIDServer.plg ]];then
        bounded 100 env QUERY_STRING=json=true "$NATIVE_OS_CHECK" >"$TMP_DIR/os-check.json" 2>"$TMP_DIR/os-check.err" || check_rc=$?
        # The native OS result is retained as evidence; never route OS through a plugin installer.
        if ((check_rc==0)) && jq -e '(.version|type)=="string" and (.isNewer|type)=="boolean"' "$TMP_DIR/os-check.json" >/dev/null;then
          jq -n --slurpfile result "$TMP_DIR/os-check.json" '{schema:1,available:$result[0].isNewer,osEvidence:$result[0],candidate:{version:$result[0].version}}' >"$TMP_DIR/check.json"
        else check_rc=1;fi
      else
        bounded 120 "$NATIVE_PLUGIN" check "$name" >"$TMP_DIR/plugin-check.log" 2>&1 && adapter plugin-check "$name" >"$TMP_DIR/check.json" 2>"$TMP_DIR/check.err" || check_rc=$?
      fi
      if ((check_rc!=0)) || ! jq -e '.schema==1 and (.available|type)=="boolean"' "$TMP_DIR/check.json" >/dev/null 2>&1;then
        mutate --arg key "$key" --argjson now "$now" '.items[$key].checkedAt=$now | .items[$key].checkFailures=((.items[$key].checkFailures // 0)+1) | .items[$key].checkStatus="UNVERIFIED"' || return 1
        if ((previous_failures>=2));then
          event warning 'Update check remains unavailable' "$kind/$name: repeated native/registry checks failed. Installed application unchanged; automatic installation prohibited until fresh evidence is available. Bounded retry backoff continues." "check-unavailable:$key:$((now/(7*86400)))" || return 1
        fi
        log WARNING "$kind/$name: update evidence unavailable; installed application unchanged; retry uses bounded backoff"
        continue
      fi
      if [[ "$kind" == docker ]];then candidate=$(jq -r .remote "$TMP_DIR/check.json");else candidate=$(jq -r '.candidate.version' "$TMP_DIR/check.json");fi
      available=$(jq -r .available "$TMP_DIR/check.json")
      local fingerprint="$candidate"
      [[ "$kind" != plugin || "$name" == unRAIDServer.plg ]] || fingerprint="$candidate:$(jq -r .candidate.sha256 "$TMP_DIR/check.json")"
      mutate --arg fingerprint "$fingerprint" --arg key "$key" --arg candidate "$candidate" --argjson available "$available" --argjson now "$now" --slurpfile data "$TMP_DIR/check.json" '
        .items[$key] |= (.candidateSeenAt=(if .candidateFingerprint==$fingerprint then (.candidateSeenAt // $now) else $now end) |
          .candidateFingerprint=$fingerprint | .candidate=$candidate | .available=$available | .checkedAt=$now | .checkFailures=0 | .checkStatus="VERIFIED" | .candidateStatus=(if $available then "CANDIDATE" else "UP_TO_DATE" end) | .refreshAfterInstall=false | .evidence=$data[0])' || return 1
      if ((previous_failures>=3));then event normal 'Update checks restored' "$kind/$name: fresh native update evidence obtained after repeated check failures; normal approval and installation guards remain in force." "check-restored:$key:$((now/(7*86400)))" || return 1;fi
      log INFO "$kind/$name: update check completed; available=$available; no installation performed by check"
    done < <(jq -r --argjson now "$now" --argjson interval "$CHECK_INTERVAL_SECONDS" '.items|to_entries|sort_by(if .value.refreshAfterInstall==true then 0 else (.value.checkedAt // 0) end)|.[]|
      select(.value.missingScans==0 and ((.value.refreshAfterInstall==true and (.value.checkFailures // 0)==0) or $now-(.value.checkedAt // 0)>=(if (.value.checkFailures // 0)>0 then ([1800 * pow(2;([.value.checkFailures,3]|min)),21600]|min) else $interval end)))|
      [.key,.value.kind,.value.name,.value.identity]|@tsv' "$STATE_FILE")
}

backup_schedule_window() {
    # Two due occurrences means one missed run is tolerated. A 12-hour finish
    # grace is applied before a scheduled start becomes due. No cron changes.
    local kind="$1" now="$2" name=backup_cache_appdata catalog rc=0
    [[ "$kind" != plugin ]] || name=backup_boot_disk
    catalog=$(mktemp "${TMP_DIR:-/tmp}/backup-catalog.XXXXXX") || return 1
    if ! usr_scripts_catalog "$BACKUP_SCHEDULE_FILE" "${USER_SCRIPTS_PHYSICAL_ROOT:-$(dirname "$BACKUP_SCHEDULE_FILE")/scripts}" >"$catalog";then cat "$catalog";rm -f "$catalog";return 1;fi
    local measured;measured=$(sd_allowance total "$BACKUP_FINISH_GRACE_SECONDS" 900 "$BACKUP_FINISH_GRACE_SECONDS" "$name")
    usr_scripts_due_window "$catalog" "$name" "$now" "$measured" "$BACKUP_MAX_AGE_SECONDS" || rc=$?
    rm -f -- "$catalog";return "$rc"
}

backup_evidence() {
    local kind="$1" source manifest hash now window cutoff root
    now=$(date +%s);BACKUP_REASON='Verified backup evidence unavailable'
    window=$(backup_schedule_window "$kind" "$now") || { BACKUP_REASON=$(jq -r '.source // .detail // "Required backup schedule unavailable; protection is not disabled"' <<<"$window" 2>/dev/null) || BACKUP_REASON="Required backup schedule unavailable; protection is not disabled";return 1; }
    cutoff=$(jq -r .cutoff <<<"$window")
    BACKUP_REASON="Verified backup required since $(TZ=Asia/Singapore date -d "@$cutoff" '+%Y-%m-%d %H:%M SGT'); $(jq -r .source <<<"$window")"
    if [[ "$kind" == docker ]];then
      root=$(pd_backup_root backup_cache_appdata "") || { BACKUP_REASON="Appdata producer path unverified; update held";return 1; }
      source="$STATUS_DIR/iss-backup-request.json"
      jq -e --argjson cutoff "$cutoff" --arg root "$root" '.schema==1 and .completedAt>=$cutoff and (.generation|startswith($root+"/backup_")) and (.manifestSha256|test("^[a-f0-9]{64}$"))' "$source" >/dev/null || return 1
      manifest=$(jq -r .generation "$source")/backup_manifest.tsv
      [[ -f "$manifest" && ! -L "$manifest" ]] || return 1
      hash=$(sha256sum "$manifest"|cut -d' ' -f1)
      [[ "$hash" == "$(jq -r .manifestSha256 "$source")" ]] || return 1
      cp "$source" "$TMP_DIR/backup-evidence.json"
    else
      root=$(pd_backup_root backup_boot_disk "") || { BACKUP_REASON="Boot producer path unverified; update held";return 1; }
      source="$root/.backup_boot_disk_state.json"
      jq -e --argjson cutoff "$cutoff" '.successfulAt>=$cutoff and (.archiveSha256|test("^[a-f0-9]{64}$"))' "$source" >/dev/null || return 1
      [[ -f "$(jq -r .backupFile "$source")" ]] || return 1
      cp "$source" "$TMP_DIR/backup-evidence.json"
    fi
}

release_operation_locks() {
    local fd
    [[ -z "${OWN_GATE_FD:-}" ]] || exec {OWN_GATE_FD}>&-
    OWN_GATE_FD=''
    for fd in "${PRODUCER_FDS[@]}";do exec {fd}>&-;done
    PRODUCER_FDS=()
}
clear_update_request() {
    local file="${1:-${CURRENT_REQUEST:-}}"
    [[ -n "$file" && -f "$file" && ! -L "$file" ]] || return 0
    jq -e '.schema==1 and .owner=="system_update_coordinator"' "$file" >/dev/null 2>&1 || return 1
    rm -f -- "$file"
}
request_update_handoff() {
    local name="$1" scopes="$2" temp now file
    CURRENT_REQUEST='';REQUEST_KEEP=false
    [[ "$scopes" != '[]' ]] || return 0
    valid_name "$name" || return 1
    [[ ! -L "$APP_UPDATE_REQUEST_DIR" ]] || return 1
    mkdir -p "$APP_UPDATE_REQUEST_DIR" || return 1
    file="$APP_UPDATE_REQUEST_DIR/$name.json";now=$(date +%s)
    if [[ -e "$file" ]];then
      [[ ! -L "$file" ]] && jq -e --arg name "$name" '.owner=="system_update_coordinator" and .target==$name' "$file" >/dev/null 2>&1 || { SUMMARY="Update handoff for $name cannot be owned safely; existing request preserved";return 1; }
    fi
    temp=$(mktemp "$APP_UPDATE_REQUEST_DIR/.request.XXXXXX") || return 1
    jq -n --arg name "$name" --arg run "$RUN_ID" --arg boot "$(cat /proc/sys/kernel/random/boot_id)" --argjson now "$now" --argjson scopes "$scopes" \
      '{schema:1,owner:"system_update_coordinator",target:$name,runId:$run,boot:$boot,issuedAt:$now,expires:($now+1200),scopes:$scopes,phase:"waiting",reason:"Approved update handoff; existing producer may finish; new conflicting work yields"}' >"$temp" && mv "$temp" "$file" || return 1
    CURRENT_REQUEST="$file"
}
prune_update_requests() {
    local file now boot
    [[ ! -L "$APP_UPDATE_REQUEST_DIR" ]] || return 1
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id)
    for file in "$APP_UPDATE_REQUEST_DIR/"*.json;do
      [[ -f "$file" && ! -L "$file" ]] || continue
      local target
      target=$(jq -r '.target // ""' "$file" 2>/dev/null) || continue
      if valid_name "$target" && jq -e --arg key "docker:$target" '.retired[$key]!=null' "$STATE_FILE" >/dev/null 2>&1;then
        if [[ ! -e "$DOCKER_MAINTENANCE_DIR/$target.lock" ]] || flock -s -n "$DOCKER_MAINTENANCE_DIR/$target.lock" -c true;then clear_update_request "$file" || return 1;continue;fi
      fi
      if jq -e --arg boot "$boot" --argjson now "$now" '.owner=="system_update_coordinator" and (.boot!=$boot or ((.expires|type)=="number" and .expires<=$now))' "$file" >/dev/null 2>&1;then rm -f -- "$file";fi
    done
}
native_installer_idle() {
    ! pgrep -f '(^|/)(update_container|installpkg|upgradepkg|removepkg)([[:space:]]|$)|/scripts/plugin (install|update|remove)([[:space:]]|$)' >/dev/null
}
application_group() {
    local family="${1,,} ${2,,}"
    case "$family" in
      *sonarr*|*radarr*|*sabnzbd*|*prowlarr*|*qbittorrent*|*recyclarr*|*bazarr*) printf media_pipeline;;
      *plex*|*kometa*|*metafusion*|*imagemaid*) printf plex_metadata;;
      *) printf '%s' "$1";;
    esac
}
pending_update_guard() {
    local kind="$1" name="$2" identity="${3:-}" row group other
    group=$(application_group "$name" "$identity")
    while IFS= read -r row;do
      if [[ $(jq -r '.kind' <<<"$row") == plugin || $(jq -r '.installerFinishedVerified // false' <<<"$row") != true ]];then
        SUMMARY="All updates wait: $(jq -r .name <<<"$row") installer completion/host outcome unverified";return 1
      fi
      other=$(application_group "$(jq -r .name <<<"$row")" "$(jq -r '.identity // ""' <<<"$row")")
      if [[ "$kind" == plugin || "$other" == "$group" ]];then
        if [[ "$name" == $(jq -r .name <<<"$row") ]];then
          SUMMARY="$name: installed update verification pending ($(jq -r .status <<<"$row")); no reinstall while outcome is unresolved"
        else
          SUMMARY="$name waits for $(jq -r .name <<<"$row") update verification ($(jq -r .status <<<"$row")); dependency group=$other; independent Docker groups remain eligible"
        fi
        return 1
      fi
    done < <(jq -c '.jobs[]|select(.status=="INTENT" or .status=="VERIFYING" or .status=="ATTENTION")' "$STATE_FILE")
}
array_update_guard() {
    local values active action correct
    values=$(bounded 5 /usr/local/sbin/mdcmd status) || { SUMMARY='Array activity could not be verified';return 1; }
    grep -q '^mdState=STARTED$' <<<"$values" || { SUMMARY='Array is not started';return 1; }
    active=$(awk -F= '$1=="mdResync"{print $2}' <<<"$values")
    [[ "$active" =~ ^[0-9]+$ ]] || { SUMMARY='Array operation flag unavailable';return 1; }
    [[ "$active" != 0 ]] || return 0
    action=$(awk -F= '$1=="mdResyncAction"{print $2}' <<<"$values")
    correct=$(awk -F= '$1=="mdResyncCorr"{print $2}' <<<"$values")
    if [[ "$action" =~ ^check([[:space:]]|$) && "$correct" == 0 ]];then return 0;fi
    SUMMARY="Array rebuild, parity sync/correction or unverified operation active: $action; updates wait";return 1
}

target_coordination() {
    local kind="$1" family="${2,,} ${3,,}"
    COORD_SCOPES='[]';COORD_EXCLUSIVE=false;COORD_LOCKS=()
    if [[ "$kind" == plugin || "$family" =~ sonarr|radarr|sabnzbd|prowlarr ]];then
      COORD_EXCLUSIVE=true;COORD_SCOPES='["arr","torrent","metadata","integrity"]'
      [[ "$kind" != plugin ]] || COORD_LOCKS+=(/run/media_plex_dbrepair.lock)
    elif [[ "$family" == *qbittorrent* ]];then
      COORD_SCOPES='["torrent"]';COORD_LOCKS+=(/tmp/media_torrent_management.lock)
    elif [[ "$family" =~ plex|kometa|metafusion|imagemaid ]];then
      # Reporting is not a metadata writer or a protected future schedule.
      # Coordinate only with the actual Python renderer during this update.
      if [[ "$family" =~ kometa|imagemaid ]];then
        COORD_SCOPES=$(jq -nc --arg scope "report-renderer:$2" '[$scope]') || return 1
        COORD_LOCKS+=("$STACK_REPORT_RENDERER_LOCK_DIR/$2.lock")
      fi
      [[ "$family" != *plex* ]] || COORD_LOCKS+=(/run/media_plex_dbrepair.lock)
    elif [[ "$family" == *bazarr* ]];then
      COORD_SCOPES='["integrity"]';COORD_LOCKS+=(/run/media_integrity_audit.lock)
    fi
}

maintenance_guard() {
    local kind="${1:-plugin}" name="${2:-plugin}" identity="${3:-}" lock values fd scopes='[]' exclusive=false family="${2:-plugin} ${3:-}"
    [[ "$COORDINATION_WAIT_SECONDS" =~ ^[0-9]+$ ]] && ((COORDINATION_WAIT_SECONDS<=120)) || { SUMMARY="Invalid coordination wait limit";return 1; }
    local deadline=$(( $(date +%s)+COORDINATION_WAIT_SECONDS ))
    family=${family,,}
    release_operation_locks
    [[ "${REQUEST_KEEP:-false}" == true ]] || clear_update_request || return 1
    CURRENT_REQUEST='';REQUEST_KEEP=false;GUARD_GLOBAL=true
    for lock in /tmp/backup_cache_appdata.lock /tmp/backup_boot_disk.lock;do
      if [[ -e "$lock" ]];then flock -s -n "$lock" -c true || { SUMMARY="Maintenance deferred: ${lock##*/} active";return 1; };fi
    done
    native_installer_idle || { SUMMARY='Maintenance deferred: native installer/package operation active';return 1; }
    # Mover and unrelated remote copies/read-only drills are I/O advisories.
    # Shared/exclusive application gates still protect actual data mutation.
    array_update_guard || return 1
    GUARD_GLOBAL=false
    target_coordination "$kind" "$name" "$identity" || return 1
    exclusive=$COORD_EXCLUSIVE;scopes=$COORD_SCOPES
    local -a producer_locks=("${COORD_LOCKS[@]}")
    request_update_handoff "$name" "$scopes" || return 1
    # Wait only for existing consumers, never remove their lock. The expiring
    # request survives a busy attempt so the next scheduled run can resume.
    for lock in "${producer_locks[@]}";do
      if [[ "$lock" == "$STACK_REPORT_RENDERER_LOCK_DIR/"* ]];then
        [[ ! -L "$STACK_REPORT_RENDERER_LOCK_DIR" && $(realpath -m "$STACK_REPORT_RENDERER_LOCK_DIR") == "$STACK_REPORT_RENDERER_LOCK_DIR" && ! -L "$lock" ]] || return 1
        mkdir -p "$STACK_REPORT_RENDERER_LOCK_DIR" || return 1
      else [[ -e "$lock" ]] || continue;fi
      exec {fd}>"$lock" || return 1
      if ! flock -s -w "$((deadline>$(date +%s) ? deadline-$(date +%s) : 0))" "$fd";then
        exec {fd}>&-;REQUEST_KEEP=true;SUMMARY="$name update waiting for ${lock##*/} to finish; bounded handoff remains queued; no app stopped";return 1
      fi
      PRODUCER_FDS+=("$fd")
    done
    exec {OWN_GATE_FD}>"$ARR_BACKUP_GATE" || return 1
    local mode=-s;[[ "$exclusive" != true ]] || mode=-x
    if ! flock "$mode" -w "$((deadline>$(date +%s) ? deadline-$(date +%s) : 0))" "$OWN_GATE_FD";then
      REQUEST_KEEP=true;SUMMARY="$name update waiting for existing application/backup operation to finish; next eligible run resumes after verification; no lock bypassed";return 1
    fi
    # Recyclarr has its own native scheduler, outside the shared script gate.
    if [[ "$kind" == docker && "$family" =~ sonarr|radarr ]] && jq -e '.docker.recyclarr.running==true' "$TMP_DIR/inventory.json" >/dev/null 2>&1;then
      readiness recyclarr || { REQUEST_KEEP=true;SUMMARY="$name update waiting for native Recyclarr sync/idle verification; no app stopped";return 1; }
    fi
    SUMMARY="$name maintenance handoff acquired; existing conflicting operations completed"
}


readiness() {
    local name="$1"
    resolve_readiness_provider || return 1
    bounded 50 /bin/bash "$WATCHDOG_SCRIPT" "${2:---update-readiness}" "$name" >"$TMP_DIR/readiness.json" 2>"$TMP_DIR/readiness.err" || return 1
    jq -e '.schema==1 and .ready==true' "$TMP_DIR/readiness.json" >/dev/null
}

# Native plugin versions are not enough for host-network/GPU dependencies.
plugin_service_guard() {
    local name="$1" mode="${2:-before}" service
    docker_cmd info >/dev/null 2>&1 || return 1
    case "$name" in
      tailscale.plg)
        bounded 12 tailscale status --json | jq -e '.BackendState=="Running" and .Self.Online==true' >/dev/null || return 1;;
      gpustat.plg|intel-gpu-top.plg)
        for service in plex-media plex-media-server;do
          jq -e --arg n "$service" '.inventory.docker[$n].running==true' "$STATE_FILE" >/dev/null || continue
          if [[ "$mode" == before ]];then readiness "$service" || return 1
          else readiness "$service" --readiness || return 1;fi
        done;;
    esac
}

start_container_lease() {
    local name="$1" old_id="$2" temp
    mkdir -p "$DOCKER_MAINTENANCE_DIR" || return 1
    exec {MAINT_FD}>"$DOCKER_MAINTENANCE_DIR/$name.lock";flock -x -n "$MAINT_FD" || return 1
    # Never replace or bypass another producer's maintenance lease.
    local file now;now=$(date +%s)
    for file in "$DOCKER_MAINTENANCE_DIR/$name"*.json;do
      [[ ! -e "$file" ]] || jq -e --argjson now "$now" '(.expires|type)=="number" and .expires<=$now' "$file" >/dev/null || return 1
    done
    LEASE_FILE="$DOCKER_MAINTENANCE_DIR/$name.update.json"
    [[ ! -L "$LEASE_FILE" ]] || return 1
    temp=$(mktemp "$DOCKER_MAINTENANCE_DIR/.update.XXXXXX") || return 1
    jq -n --arg owner system_update_coordinator --arg id "$RUN_ID" --arg containerId "$old_id" --arg boot "$(cat /proc/sys/kernel/random/boot_id)" --argjson expires "$((now+1200))" \
      '{owner:$owner,runId:$id,containerId:$containerId,boot:$boot,pid:0,expires:$expires,reason:"Approved automatic update; verification pending"}' >"$temp" && mv "$temp" "$LEASE_FILE"
}

job_update() { local id="$1" expression="$2";shift 2;mutate --arg id "$id" "$@" "$expression"; }

capture_plugin_cache() {
    local installed="$1" target="$2" list="$TMP_DIR/plugin-cache.paths" source total=0 count=0 size before after rows="$TMP_DIR/plugin-cache.jsonl"
    php -r '$x=simplexml_load_file($argv[1],"SimpleXMLElement",LIBXML_NONET);if(!$x)exit(1);foreach($x->FILE as $f){$n=(string)$f["Name"];if(str_starts_with($n,"/boot/config/plugins/")&&preg_match("/\\.(txz|tgz|tbz2|zip|tar\\.(xz|gz|bz2))$/D",$n))echo $n,"\0";}' "$installed" >"$list" || return 1
    : >"$rows";: >"$TMP_DIR/plugin-cache.include"
    while IFS= read -r -d '' source;do
      [[ -f "$source" && ! -L "$source" && $(realpath -e "$source") == "$source" ]] || continue
      size=$(stat -c %s "$source") || return 1;total=$((total+size));count=$((count+1))
      ((total<=268435456 && count<=64)) || { RECOVERY_REASON='Available plugin cache exceeds 256 MiB/64-file recovery budget';return 1; }
      before=$(sha256sum "$source"|cut -d ' ' -f1)
      jq -nc --arg path "$source" --arg hash "$before" --argjson bytes "$size" '{path:$path,sha256:$hash,bytes:$bytes}' >>"$rows" || return 1
      printf '%s\0' "${source#/}" >>"$TMP_DIR/plugin-cache.include"
    done <"$list"
    if ((count>0));then
      bounded 90 tar -czf "$target/plugin-packages.tar.gz" -C / --null --verbatim-files-from -T "$TMP_DIR/plugin-cache.include" || return 1
      bounded 30 gzip -t "$target/plugin-packages.tar.gz" || return 1
      sha256sum "$target/plugin-packages.tar.gz" >"$target/plugin-packages.sha256" || return 1
      while IFS= read -r source;do
        after=$(sha256sum "$(jq -r .path <<<"$source")"|cut -d ' ' -f1)
        [[ "$after" == $(jq -r .sha256 <<<"$source") ]] || return 1
      done <"$rows"
    fi
    jq -s --argjson bytes "$total" '{schema:1,files:.,bytes:$bytes,scope:"Available installed-definition package cache only; vendor downloads, runtime files and database rollback are not guaranteed"}' "$rows" >"$target/plugin-cache.json"
}

prepare_recovery_set() {
    local kind="$1" name="$2" id="$3" old_image="${4:-}" old_size free target max_bytes
    RECOVERY_REASON="Previous-image export, configuration copy or archive validation did not complete"
    max_bytes=$(jq -r '.limits.imageMaxBytes // 4294967296' "$POLICY_FILE")
    [[ "$ROLLBACK_ROOT" == "$VAULT_MOUNT"/backup/system_updates && ! -L "$ROLLBACK_ROOT" ]] || return 1
    if [[ -e "$ROLLBACK_ROOT" ]];then [[ -f "$ROLLBACK_ROOT/.owner" && $(cat "$ROLLBACK_ROOT/.owner") == system_update_coordinator ]] || return 1
    else mkdir -m 700 "$ROLLBACK_ROOT" && printf 'system_update_coordinator\n' >"$ROLLBACK_ROOT/.owner" || return 1;fi
    target="$ROLLBACK_ROOT/$id";mkdir -m 700 "$target" || return 1
    printf '%s\n' "$id" >"$target/.owner" || return 1
    cp "$TMP_DIR/backup-evidence.json" "$target/backup-evidence.json" || return 1
    if [[ "$kind" == docker ]];then
      old_size=$(docker_cmd image inspect "$old_image" --format '{{.Size}}') || return 1
      [[ "$old_size" =~ ^[0-9]+$ ]] || return 1
      ((old_size<=max_bytes)) || { RECOVERY_REASON="Image size $old_size bytes exceeds recovery archive limit $max_bytes bytes";return 1; }
      ae_space_receipt "$ROLLBACK_ROOT" "$old_size" 10737418240 "$STATE_DIR/receipts/space-headroom.json" system_update_coordinator || log WARNING 'Space evidence unavailable; existing recovery-space check remains authoritative'
      free=$(df -PB1 "$ROLLBACK_ROOT"|awk 'NR==2{print $4}');((free>=old_size+10*1024*1024*1024)) || { RECOVERY_REASON="Vault free $free bytes does not cover previous image $old_size bytes plus 10 GiB reserve";return 1; }
      cp "$TMP_DIR/definition-before.json" "$target/definition-before.json"
      cp "$(jq -r .template "$TMP_DIR/definition-before.json")" "$target/template.xml" || return 1
      # Native DockerMan can force-remove the previous image. Archive it before
      # invoking that installer; never assume a temporary tag protects it.
      bounded 180 /bin/bash -c 'set -o pipefail;set +o posix;ulimit -f "$3";docker image save "$1" | gzip -1 >"$2"' _ "$old_image" "$target/image.tar.gz.partial" "$((max_bytes/1024))" || return 1
      bounded 90 gzip -t "$target/image.tar.gz.partial" || return 1
      mv "$target/image.tar.gz.partial" "$target/image.tar.gz"
      sha256sum "$target/image.tar.gz" >"$target/image.sha256";sync -f "$target/image.tar.gz" || return 1
    else
      cp "/var/log/plugins/$name" "$target/installed.plg" && cp "/tmp/plugins/$name" "$target/candidate.plg" || return 1
      capture_plugin_cache "$target/installed.plg" "$target" || return 1
    fi
    printf '%s\n' "$target" >"$TMP_DIR/recovery-path"
}

# Raw snapshots are retained. Bind-array ordering is not configuration drift;
# compare exact mapping strings as a multiset, retaining options/duplicates.
update_definition_preserved() {
    jq -e --slurpfile old "$1" '
      def canonical: if (.host.Binds|type)=="array" then .host.Binds|=sort else . end;
      (.definition|type)=="object" and ($old[0].definition|type)=="object" and
      (.definition|canonical)==($old[0].definition|canonical)' "$2" >/dev/null
}
# BEGIN UPDATE VERSION REPORTING
# Read-only, best-effort version metadata. Installation proof remains the digest,
# retained settings and readiness checks. No candidate container is started.
update_version_exec(){ bounded 5 docker exec "$@"; }
update_native_version() {
    local name="$1" raw config port base key scheme url
    case "$name" in
      sonarr|radarr)
        raw=$(update_version_exec "$name" cat /config/config.xml 2>/dev/null) || return 1
        ((${#raw}<=65536)) || return 1
        config=$(printf '%s' "$raw" | php -r '$x=@simplexml_load_string(stream_get_contents(STDIN),"SimpleXMLElement",LIBXML_NONET);if(!$x)exit(1);$ssl=strtolower((string)$x->EnableSsl)==="true";echo json_encode(["port"=>(string)($ssl?$x->SslPort:$x->Port),"base"=>(string)$x->UrlBase,"key"=>(string)$x->ApiKey,"scheme"=>$ssl?"https":"http"]);' 2>/dev/null) || return 1
        port=$(jq -r .port <<<"$config");base=$(jq -r .base <<<"$config");key=$(jq -r .key <<<"$config");scheme=$(jq -r .scheme <<<"$config")
        [[ "$port" =~ ^[0-9]{1,5}$ && "$base" =~ ^/[A-Za-z0-9/_-]*$|^$ && "$key" =~ ^[A-Fa-f0-9]{32}$ ]] && ((10#$port>0&&10#$port<=65535)) || return 1
        url="$scheme://127.0.0.1:$port${base%/}/api/v3/system/status"
        raw=$(printf 'url="%s"\nheader="X-Api-Key: %s"\n' "$url" "$key" | update_version_exec -i "$name" curl --noproxy '*' --silent --fail --connect-timeout 1 --max-time 3 --max-filesize 65536 --config - 2>/dev/null) || return 1
        jq -er '.version|select(type=="string")' <<<"$raw" 2>/dev/null;;
      plex-media|plex-media-server)
        raw=$(update_version_exec "$name" curl --noproxy '*' --silent --fail --connect-timeout 1 --max-time 3 --max-filesize 65536 http://127.0.0.1:32400/identity 2>/dev/null) || return 1
        printf '%s' "$raw" | php -r '$x=@simplexml_load_string(stream_get_contents(STDIN),"SimpleXMLElement",LIBXML_NONET);if(!$x||$x->getName()!=="MediaContainer"||!isset($x["version"]))exit(1);echo (string)$x["version"];' 2>/dev/null;;
      qbittorrent)
        raw=$(update_version_exec "$name" cat /config/qBittorrent/qBittorrent.conf 2>/dev/null) || return 1
        ((${#raw}<=65536)) || return 1
        port=$(printf '%s\n' "$raw"|awk -F= '$1=="WebUI\\Port" {gsub(/\r/,"",$2);print $2;exit}')
        [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port>0&&10#$port<=65535)) || return 1
        update_version_exec "$name" curl --noproxy '*' --silent --fail --connect-timeout 1 --max-time 3 --max-filesize 65536 "http://127.0.0.1:$port/api/v2/app/version" 2>/dev/null;;
      *) return 1;;
    esac
}
update_capture_version() {
    local name="$1" container="$2" image="$3" inspected labels='{}' native=''
    # Bind labels to the immutable image captured by the installation journal.
    if inspected=$(docker_cmd image inspect "$image" 2>/dev/null) && jq -e --arg image "$image" 'length==1 and .[0].Id==$image' <<<"$inspected" >/dev/null 2>&1;then
        labels=$(jq -c '.[0].Config.Labels | if type=="object" then . else {} end' <<<"$inspected") || labels='{}'
    fi
    # Do not query a superseding container for an earlier update's version.
    if inspected=$(docker_cmd inspect "$name" 2>/dev/null) && jq -e --arg container "$container" --arg image "$image" 'length==1 and .[0].Id==$container and .[0].Image==$image and .[0].State.Running==true' <<<"$inspected" >/dev/null 2>&1;then
        native=$(update_native_version "$name" 2>/dev/null) || native=''
    fi
    [[ "$native" =~ ^[A-Za-z0-9][A-Za-z0-9._+~-]{0,127}$ ]] || native=''
    jq -nc --argjson labels "$labels" --arg native "$native" --arg container "$container" --arg image "$image" --argjson at "$(date +%s)" '
      def version: if type=="string" and test("^[A-Za-z0-9][A-Za-z0-9._+~-]{0,127}$") then . else null end;
      ($labels["org.opencontainers.image.version"]|version) as $label |
      ($labels["org.opencontainers.image.revision"] // "" | if type=="string" and test("^[a-fA-F0-9]{7,64}$") then . else null end) as $revision |
      # Provider-specific build suffixes are evidence only when the image identifies
      # LinuxServer. Never strip arbitrary suffixes from other publishers.
      (($labels.build_version // "" | if type=="string" then . else "" end | test("linuxserver\\.io";"i")) or
       ($labels["org.opencontainers.image.vendor"] // "" | if type=="string" then . else "" end | test("^linuxserver(?:\\.io)?$";"i"))) as $ls |
      (if $ls and $label!=null then ([try ($label|capture("^v?(?<app>[0-9]+(?:\\.[0-9]+){1,3}[A-Za-z0-9._+~-]*)-ls[0-9]+$").app) catch null]|.[0] // null) else null end) as $upstream |
      {schema:2,applicationVersion:(if $native!="" then ($native|sub("^v(?=[0-9])";"")) else $upstream end),
       applicationVersionSource:(if $native!="" then "native-api" elif $upstream!=null then "linuxserver-image-label" else "unavailable" end),containerId:$container,imageId:$image,capturedAt:$at,
       version:(if $native!="" then $native else $label end),
       versionSource:(if $native!="" then "native-api" elif $label!=null then "image-label" else "unavailable" end),
       imageVersion:$label,revision:$revision}'
}
# Version reporting is optional. Empty, multi-document or malformed metadata
# cannot prevent durable update intent or post-install verification publication.
update_capture_version_safe() {
    local evidence
    if evidence=$(update_capture_version "$@" 2>/dev/null) &&
       evidence=$(jq -ces 'if length==1 and (.[0]|type)=="object" and .[0].schema==2 then .[0] else error("Invalid version evidence") end' <<<"$evidence" 2>/dev/null);then
        printf '%s\n' "$evidence"
    else
        log WARNING "$1: optional version metadata unavailable; digest, retained settings and readiness verification remain required" >&2
        printf 'null\n'
    fi
}
update_version_format_jq(){ cat <<'VERSION_FORMAT_JQ'
def application_version($e):
  $e.applicationVersion // (if $e.versionSource=="native-api" then ($e.version|sub("^v(?=[0-9])";"")) else null end);
def update_classification($j):
  application_version($j.versionBefore) as $a | application_version($j.versionAfter) as $b |
  if $j.kind=="plugin" then "plugin_update"
  elif $a!=null and $b!=null and $a!=$b then "application_version_changed"
  elif $a!=null and $b!=null and $j.previous!=$j.candidate then "image_rebuild"
  else "image_update_version_unavailable" end;
def version_transition($j):
  application_version($j.versionBefore) as $a | application_version($j.versionAfter) as $b |
  if $j.kind=="plugin" then "Version: "+($j.previous // "unknown")+" -> "+($j.candidate // "unknown")
  else (update_classification($j) as $kind |
    if $kind=="application_version_changed" then "Application version: "+$a+" -> "+$b
    elif $kind=="image_rebuild" then "Image rebuild; application version unchanged: "+$b
    else "Image updated; application version comparison unavailable." end)+
    (if ($j.versionBefore.imageVersion // $j.versionAfter.imageVersion // null)!=null then
      "\nImage build: "+($j.versionBefore.imageVersion // "unavailable")+" -> "+($j.versionAfter.imageVersion // "unavailable") else "" end)+
    (if $j.versionBefore.applicationVersionSource=="linuxserver-image-label" or $j.versionAfter.applicationVersionSource=="linuxserver-image-label" then
      "\nApplication version source includes publisher image labels." else "" end)
  end;

VERSION_FORMAT_JQ
}
# END UPDATE VERSION REPORTING
verification_failed() { VERIFY_REASON="$1";VERIFY_DETAIL="$2";return 1; }
record_job_verification() {
    local version=null name container image
    if [[ "${VERIFY_REASON:-}" == verified ]] && [[ $(jq -r --arg id "$1" '.jobs[$id].kind' "$STATE_FILE") == docker ]];then
        name=$(jq -r --arg id "$1" '.jobs[$id].name' "$STATE_FILE")
        container=$(jq -r '.id // ""' "$TMP_DIR/definition-after.json");image=$(jq -r '.imageId // ""' "$TMP_DIR/definition-after.json")
        version=$(update_capture_version_safe "$name" "$container" "$image") || version=null
    fi
    job_update "$1" '.jobs[$id].lastVerification={at:$now,gate:$gate,detail:$detail} |
      if $version!=null then .jobs[$id].versionAfter=$version else . end |
      if $gate=="verified" then del(.jobs[$id].reason) else .jobs[$id].reason=$detail end' \
      --argjson version "$version" --argjson now "$(date +%s)" --arg gate "${VERIFY_REASON:-unverified}" --arg detail "${VERIFY_DETAIL:-Read-back evidence incomplete}"
}
job_verified() {
    local id="$1" kind name expected identity current before
    VERIFY_REASON=unverified;VERIFY_DETAIL='Read-back evidence incomplete'
    kind=$(jq -r --arg id "$id" '.jobs[$id].kind' "$STATE_FILE");name=$(jq -r --arg id "$id" '.jobs[$id].name' "$STATE_FILE");expected=$(jq -r --arg id "$id" '.jobs[$id].candidate' "$STATE_FILE")
    if [[ "$kind" == docker ]];then
      adapter definition "$name" >"$TMP_DIR/definition-after.json" || { verification_failed definition 'Native container/template read-back failed';return 1; }
      identity=$(jq -r --arg id "$id" '.jobs[$id].identity' "$STATE_FILE")
      same_repository "$(jq -r .runtimeImage "$TMP_DIR/definition-after.json")" "$identity" || { verification_failed repository 'Running image repository differs from the approved identity';return 1; }
      current=$(adapter docker-local "$identity" "$name" "$STATE_FILE") || { verification_failed digest_readback 'Installed image digest could not be read';return 1; }
      if [[ $(jq -r .local <<<"$current") != "$expected" ]];then
        if jq -e --arg id "$id" --arg local "$(jq -r .local <<<"$current")" --slurpfile after "$TMP_DIR/definition-after.json" '
          .jobs[$id] as $j|$local==$j.previous and $after[0].id==$j.oldId and $after[0].imageId==$j.oldImage' "$STATE_FILE" >/dev/null;then
          verification_failed image_not_applied "Update not applied; the previous container and image remain in place. Native installer exit=$(jq -r --arg id "$id" '.jobs[$id].nativeExit // "unrecorded"' "$STATE_FILE"); no successful installation is inferred."
        else verification_failed digest_mismatch "Unexpected installed image; approved digest=$expected; observed=$(jq -r .local <<<"$current"). Identity verification is held for review.";fi
        return 1
      fi
      [[ $(jq -r .id "$TMP_DIR/definition-after.json") != "$(jq -r --arg id "$id" '.jobs[$id].oldId' "$STATE_FILE")" ]] || { verification_failed recreation 'Container recreation could not be confirmed';return 1; }
      before="$(jq -r --arg id "$id" '.jobs[$id].recoveryPath' "$STATE_FILE")/definition-before.json"
      [[ -f "$before" && ! -L "$before" ]] || { verification_failed recovery_definition 'Pre-update configuration evidence missing or unsafe';return 1; }
      jq -e --slurpfile old "$before" '.templateHash==$old[0].templateHash' "$TMP_DIR/definition-after.json" >/dev/null || { verification_failed template 'Unraid template checksum changed; review explicit user settings';return 1; }
      update_definition_preserved "$before" "$TMP_DIR/definition-after.json" || { verification_failed configuration 'Effective container settings changed; bind-list ordering alone is ignored, exact mappings/options and all other saved fields remain required';return 1; }
      jq -e '.running==true' "$TMP_DIR/definition-after.json" >/dev/null || { verification_failed container_state 'Updated container is not running';return 1; }
      if ! readiness "$name" --readiness;then
        verification_failed readiness "Application readiness not yet confirmed: $(jq -r '.detail // "native readiness probe unavailable"' "$TMP_DIR/readiness.json" 2>/dev/null || printf 'probe unavailable')";return 1
      fi
    else
      adapter plugin-check "$name" >"$TMP_DIR/plugin-after.json" || { verification_failed plugin_readback 'Native installed plugin definition could not be checked';return 1; }
      jq -e '.busy==false' "$TMP_DIR/plugin-after.json" >/dev/null || { verification_failed installer_busy 'Native plugin task is still active';return 1; }
      enforce_single_installer && plugin_service_guard "$name" after || { verification_failed plugin_dependency 'Native installer completion or affected host service readiness remains unverified';return 1; }
      adapter inventory >"$TMP_DIR/recheck-inventory.json" || { verification_failed inventory 'Complete installed inventory could not be read';return 1; }
      identity=$(jq -r --arg id "$id" '.jobs[$id].identity' "$STATE_FILE")
      jq -e --arg name "$name" --arg version "$expected" --arg identity "$identity" --arg hash "$(jq -r --arg id "$id" '.jobs[$id].candidateHash' "$STATE_FILE")" '.complete==true and .plugins[$name].installed.version==$version and .plugins[$name].installed.url==$identity and .plugins[$name].installed.sha256==$hash' "$TMP_DIR/recheck-inventory.json" >/dev/null || { verification_failed plugin_identity 'Installed plugin version/source/manifest differs from approved candidate';return 1; }
    fi
    VERIFY_REASON=verified;VERIFY_DETAIL='Approved installed identity, retained configuration and application readiness verified';return 0
}

recover_preparation() {
    local id
    while read -r id;do
      cleanup_unissued_set "$id" || true
      job_update "$id" '.jobs[$id].status="DEFERRED" | .jobs[$id].reason="Interrupted preparation reconciled; no native installer was dispatched" | .jobs[$id].retryAt=($now+300)' --argjson now "$(date +%s)" || return 1
      event normal 'Interrupted preparation reconciled' "$id: preparation reconciled; known owned partial files cleaned where safe and unexpected entries preserved; no native installer had been dispatched and the application was not changed. Normal backoff and safety checks remain in force." "preparation-recovered:$id" || return 1
    done < <(jq -r '.jobs|to_entries[]|select(.value.status=="PREPARING" and (.value.dispatchedAt // 0)==0)|.key' "$STATE_FILE")
}

defer_prepared() {
    job_update "$1" '.jobs[$id].status="DEFERRED" | .jobs[$id].reason=$reason | .jobs[$id].retryAt=$retry' --argjson retry "$(( $(date +%s)+300 ))" --arg reason "$2" || return 1
    cleanup_unissued_set "$1" || true
}

release_pre_dispatch() {
    # Called only while the durable journal proves the installer was not called.
    # Never remove another producer lease or any uncertain installation guard.
    if [[ -n "$LEASE_FILE" && -f "$LEASE_FILE" && ! -L "$LEASE_FILE" ]];then
      if jq -e --arg run "$RUN_ID" '.owner=="system_update_coordinator" and .runId==$run' "$LEASE_FILE" >/dev/null 2>&1;then rm -f -- "$LEASE_FILE";fi
    fi
    LEASE_FILE=''
    [[ -z "${MAINT_FD:-}" ]] || exec {MAINT_FD}>&-
    MAINT_FD=''
    [[ "$REQUEST_KEEP" == true ]] || clear_update_request || true
    CURRENT_REQUEST='';REQUEST_KEEP=false
    release_operation_locks
}

# A verified installation retires only its own observed candidate, never a
# newer registry candidate seen while startup verification was in progress.
record_verified_installation() {
    job_update "$1" '.jobs[$id] as $job |
      (if $job.retryOf!=null then .jobs[$job.retryOf]+={status:"CLOSED_BY_OPERATOR",closedAt:$job.verifiedAt,resolutionNote:("Original no-op retained; explicit controlled retry verified: "+$id)} else . end) |
      if .items[$job.item]!=null and .items[$job.item].identity==$job.identity then
        .items[$job.item].lastVerifiedInstall={jobId:$id,candidate:$job.candidate,at:$job.verifiedAt} |
        .items[$job.item].refreshAfterInstall=true |
        if .items[$job.item].candidate==$job.candidate then
          .items[$job.item].available=false | .items[$job.item].candidateStatus="UP_TO_DATE" |
          del(.items[$job.item].holds,.items[$job.item].decision,.items[$job.item].scheduling)
        else . end
      else . end'
}

# A timed-out native process is not successful. Two separated, identical live
# observations may establish that it ended without changing this container.
# This releases only the global uncertainty gate; the affected job stays held
# until an explicit one-shot retry or a separately verified installation.
verify_unapplied_installer_completion() {
    local id="$1" name before proof prior_at prior_proof now
    jq -e --arg id "$id" '.jobs[$id] as $j|$j.kind=="docker" and ($j.nativeExit|IN(0,124,137,143)) and $j.installerFinishedVerified!=true and ($j.nativeFinishedAt // 0)>0' "$STATE_FILE" >/dev/null || return 1
    native_installer_idle || return 1
    [[ "${VERIFY_REASON:-}" == image_not_applied ]] || return 1
    name=$(jq -r --arg id "$id" '.jobs[$id].name' "$STATE_FILE")
    before="$(jq -r --arg id "$id" '.jobs[$id].recoveryPath' "$STATE_FILE")/definition-before.json"
    [[ -f "$before" && ! -L "$before" ]] || return 1
    jq -e --slurpfile old "$before" '.running==true and .id==$old[0].id and .imageId==$old[0].imageId and .templateHash==$old[0].templateHash' "$TMP_DIR/definition-after.json" >/dev/null || return 1
    update_definition_preserved "$before" "$TMP_DIR/definition-after.json" || return 1
    readiness "$name" --readiness || return 1
    proof=$(jq -Sc . "$TMP_DIR/definition-after.json" | sha256sum | cut -d ' ' -f1) || return 1
    prior_at=$(jq -r --arg id "$id" '.jobs[$id].installerNoOpObservation.at // 0' "$STATE_FILE")
    prior_proof=$(jq -r --arg id "$id" '.jobs[$id].installerNoOpObservation.sha256 // ""' "$STATE_FILE")
    now=$(date +%s)
    if [[ "$prior_proof" == "$proof" ]] && ((prior_at>0 && now-prior_at>=60));then
        job_update "$id" '.jobs[$id].installerFinishedVerified=true | .jobs[$id].installerNoOpVerifiedAt=$now' --argjson now "$now"
    elif [[ "$prior_proof" != "$proof" || "$prior_at" == 0 ]];then
        job_update "$id" '.jobs[$id].installerNoOpObservation={at:$now,sha256:$proof}' --argjson now "$now" --arg proof "$proof" || return 1
        return 1
    else return 1;fi
}

reconcile_jobs() {
    local id name count prior_status
    while read -r id;do
      within_budget 60 || return 1
      name=$(jq -r --arg id "$id" '.jobs[$id].name' "$STATE_FILE")
      if jq -e --arg id "$id" '.jobs[$id].item as $item | .retired[$item]!=null' "$STATE_FILE" >/dev/null;then
        job_update "$id" '.jobs[$id].status="RETIRED" | .jobs[$id].closedAt=$now' --argjson now "$(date +%s)" || return 1
        event normal 'Removed application retired' "$name: removed on two complete inventory observations; update follow-up retired without claiming successful recovery or recreating the application." "retired:$id" || return 1
        continue
      fi
      prior_status=$(jq -r --arg id "$id" '.jobs[$id].status' "$STATE_FILE")
      if job_verified "$id";then
        record_job_verification "$id" || return 1
        clear_update_request "$APP_UPDATE_REQUEST_DIR/$name.json" || return 1
        if native_installer_idle;then job_update "$id" '.jobs[$id].installerFinishedVerified=true' || return 1;fi
        count=$(jq -r --arg id "$id" '.jobs[$id].verifiedScans // 0' "$STATE_FILE");count=$((count+1))
        job_update "$id" '.jobs[$id].verifiedScans=$count' --argjson count "$count" || return 1
        if ((count>=2));then
          local evidence='Expected image digest, retained configuration and application readiness verified on two observations'
          [[ $(jq -r --arg id "$id" '.jobs[$id].kind' "$STATE_FILE") != plugin ]] || evidence='Exact installed plugin version/source/manifest and finished native plugin task verified on two observations; plugin feature behavior was not independently certified'
          job_update "$id" '.jobs[$id].status="COMPLETED" | .jobs[$id].verifiedAt=$now' --argjson now "$(date +%s)" || return 1
          record_verified_installation "$id" || return 1
          local subject='Update verified' event_key="verified:$id" recovery_note=''
          if [[ "$prior_status" == ATTENTION ]];then subject='Update verification recovered';event_key="recovered:$id";recovery_note='Earlier verification warning is now resolved by fresh read-back; no reinstall, configuration change or rollback was performed. ';fi
          event normal "$subject" "$name: $recovery_note$evidence. Recovery evidence retained at $(jq -r --arg id "$id" '.jobs[$id].recoveryPath' "$STATE_FILE"); no automatic restore or database rollback was performed." "$event_key" || return 1
        fi
      else
        if [[ "${VERIFY_REASON:-}" == image_not_applied ]];then verify_unapplied_installer_completion "$id" || true;fi
        record_job_verification "$id" || return 1
        if [[ "${VERIFY_REASON:-}" == readiness ]] && (( $(date +%s)-$(jq -r --arg id "$id" '.jobs[$id].dispatchedAt // 0' "$STATE_FILE")<1200 ));then
          job_update "$id" '.jobs[$id].verifiedScans=0 | .jobs[$id].status="VERIFYING"' || return 1
          log INFO "$name: expected image/config verified; application startup readiness pending within 20-minute grace"
          continue
        fi
        job_update "$id" '.jobs[$id].verifiedScans=0 | .jobs[$id].status="ATTENTION"' || return 1
        event warning 'Update requires review' "$name: verification gate=${VERIFY_REASON:-unverified}; ${VERIFY_DETAIL:-read-back evidence incomplete}. Affected application/dependency updates remain held; independent Docker apps may continue only after installer completion is verified. Existing recovery evidence retained; no blind installer replay or database rollback was attempted. Recovery set: $(jq -r --arg id "$id" '.jobs[$id].recoveryPath' "$STATE_FILE")" "attention:$id" || return 1
      fi
    done < <(jq -r '.jobs|to_entries[]|select(.value.status=="INTENT" or .value.status=="VERIFYING" or .value.status=="ATTENTION")|.key' "$STATE_FILE")
}

cleanup_unissued_set() {
    local id="$1" path="$ROLLBACK_ROOT/$1"
    valid_name "$id" || return 1
    if [[ ! -e "$path" && ! -L "$path" ]];then
      job_update "$id" '.jobs[$id].recoveryPrunedAt=$now' --argjson now "$(date +%s)";return $?
    fi
    [[ -d "$path" && ! -L "$path" && $(cat "$path/.owner" 2>/dev/null) == "$id" ]] || return 1
    [[ -z $(find "$path" -mindepth 1 ! -type f -print -quit) ]] || return 1
    rm -f -- "$path/backup-evidence.json" "$path/definition-before.json" "$path/template.xml" "$path/image.tar.gz" "$path/image.tar.gz.partial" "$path/image.sha256" "$path/plugin-packages.tar.gz" "$path/plugin-packages.sha256" "$path/plugin-cache.json" "$path/installed.plg" "$path/candidate.plg" "$path/native-install.log" "$path/native-diagnostics.json" "$path/.owner"
    rmdir "$path" && job_update "$id" '.jobs[$id].recoveryPrunedAt=$now' --argjson now "$(date +%s)"
}

clean_recovery_sets() {
    local path id keep=0
    [[ -d "$ROLLBACK_ROOT" && ! -L "$ROLLBACK_ROOT" && $(cat "$ROLLBACK_ROOT/.owner" 2>/dev/null) == system_update_coordinator ]] || return 0
    while read -r id;do
      keep=$((keep+1));((keep>2)) || continue
      path=$(jq -r --arg id "$id" '.jobs[$id].recoveryPath // ""' "$STATE_FILE")
      [[ "$path" == "$ROLLBACK_ROOT/$id" && -d "$path" && ! -L "$path" && -f "$path/.owner" && $(cat "$path/.owner") == "$id" ]] || continue
      [[ -z $(find "$path" -mindepth 1 ! -type f -print -quit) ]] || continue
      # Only a known completed job's small fixed recovery set; no appdata paths.
      rm -f -- "$path/backup-evidence.json" "$path/definition-before.json" "$path/template.xml" "$path/image.tar.gz" "$path/image.sha256" "$path/plugin-packages.tar.gz" "$path/plugin-packages.sha256" "$path/plugin-cache.json" "$path/installed.plg" "$path/candidate.plg" "$path/native-install.log" "$path/native-diagnostics.json" "$path/.owner"
      rmdir "$path" || continue
      job_update "$id" '.jobs[$id].recoveryPrunedAt=$now' --argjson now "$(date +%s)" || return 1
    done < <(jq -r '.jobs|to_entries|sort_by(-(.value.verifiedAt // .value.closedAt // 0))|.[]|select(.value.status=="COMPLETED" or .value.status=="RETIRED" or .value.status=="CLOSED_BY_OPERATOR")|.key' "$STATE_FILE")
}

# Independent Docker/plugin budgets; an exhausted Docker budget must not
# prevent eligible plugins from using their own allowance, or vice versa.
quota_available() {
    local kind="$1" count limit
    case "$kind" in docker) limit=$(jq -r '.limits.dailyDocker // .limits.dailyTotal // 6' "$POLICY_FILE");;plugin) limit=$(jq -r '.limits.dailyPlugins // 2' "$POLICY_FILE");;*) return 1;;esac
    count=$(jq --arg kind "$kind" --argjson cutoff "$(( $(date +%s)-86400 ))" '[.jobs[]|select(.kind==$kind and (.dispatchedAt // 0)>=$cutoff)]|length' "$STATE_FILE") || return 1
    ((count<limit))
}

# BEGIN NATIVE UPDATE DIAGNOSTICS
prepare_native_update_diagnostics() {
    bounded 10 php -d auto_prepend_file= -d auto_append_file= /dev/stdin "$NATIVE_DOCKER_UPDATE" "$TMP_DIR/native-capture/update_container" "$TMP_DIR/native-capture/proof.json" <<'NATIVE_CAPTURE_PHP'
<?php
// Instrument only the UI message writer in a private RAM copy. The installed
// Unraid helper, its publisher and all container/template operations are retained.
declare(strict_types=1);
try {
 [$script,$source,$target,$evidence]=$argv;
 if(!is_file($source)||is_link($source)||filesize($source)>262144||$source===$target)throw new RuntimeException('Unsafe native source');
 $raw=file_get_contents($source);
 if(preg_match('/__FILE__|__DIR__|\bchdir\s*\(/',$raw))throw new RuntimeException('Relative-path native helper unsupported');
 $pattern='/function\s+write\s*\(\.\.\.\$messages\)\s*\{/';
 if(preg_match_all($pattern,$raw)!==1)throw new RuntimeException('Native message writer unsupported');
 $injection= <<<'CAPTURE'

  // Coordinator diagnostics only; normal UI publication below is unchanged.
  static $sucCapturedBytes=0;
  foreach ($messages as $sucMessage) {
    if(!is_string($sucMessage)||!str_starts_with($sucMessage,"addLog\0"))continue;
    if(preg_match('/<legend>[^<]*Command execution/i',$sucMessage))continue;
    $sucError=(bool)preg_match('/class=["\x27]error["\x27]/i',$sucMessage);
    $sucText=html_entity_decode(strip_tags(substr($sucMessage,7)),ENT_QUOTES|ENT_HTML5,'UTF-8');
    $sucText=trim(preg_replace('/[\x00-\x20]+/',' ',$sucText));
    if(!$sucError&&!preg_match('/^(Error:|Configuration not found|Status:|Digest:|Successfully |TOTAL DATA PULLED:|The command (failed|finished)|Pulling image:|Stopping container:|Removing container:)/i',$sucText))continue;
    if(preg_match('/(?:--env\b|-e\s|--password\b)/i',$sucText))continue;
    $sucText=preg_replace('~(https?://)[^\s/@]+:[^\s/@]+@~i','$1[REDACTED]@',$sucText);
    $sucText=preg_replace('~(https?://[^\s?#]+)[?#][^\s]+~i','$1?[REDACTED]',$sucText);
    $sucText=preg_replace('/Bearer\s+[A-Za-z0-9._~+\/-]+/i','Bearer [REDACTED]',$sucText);
    $sucText=preg_replace('/((?:[A-Za-z0-9_]*)(?:key|token|password|secret|authorization)[A-Za-z0-9_]*\s*[=:]\s*)(["\x27]).*?\2/i','$1[REDACTED]',$sucText);
    $sucText=preg_replace('/((?:[A-Za-z0-9_]*)(?:key|token|password|secret|authorization)[A-Za-z0-9_]*\s*[=:]\s*)[^\s,;]+/i','$1[REDACTED]',$sucText);
    if($sucCapturedBytes>=16384)continue;
    $sucLine='Native UI: '.substr($sucText,0,1800)."\n";
    $sucLine=substr($sucLine,0,16384-$sucCapturedBytes);
    fwrite(STDERR,$sucLine);$sucCapturedBytes+=strlen($sucLine);
  }
CAPTURE;
 $result=preg_replace_callback($pattern,fn($m)=>$m[0].$injection,$raw,1);
 $dir=dirname($target);
 if(is_link($dir)||(!is_dir($dir)&&!mkdir($dir,0700,true))||is_link($target)||is_link($evidence))throw new RuntimeException('Unsafe capture destination');
 if(file_put_contents($target,$result)===false||!chmod($target,0700))throw new RuntimeException('Capture copy unavailable');
 $proof=['schema'=>1,'sourceSha256'=>hash('sha256',$raw),'capturedSha256'=>hash('sha256',$result),'scope'=>'UI message writer only; bounded/redacted diagnostics; native update operations unchanged'];
 if(file_put_contents($evidence,json_encode($proof,JSON_THROW_ON_ERROR)."\n")===false)throw new RuntimeException('Capture proof unavailable');
 chmod($evidence,0600);
}catch(Throwable $e){fwrite(STDERR,"Native diagnostic adapter unavailable; no update dispatched.\n");exit(1);}
NATIVE_CAPTURE_PHP
    local capture_rc=$?
    ((capture_rc==0)) || return "$capture_rc"
    bounded 8 php -l "$TMP_DIR/native-capture/update_container" >/dev/null 2>&1
}
# END NATIVE UPDATE DIAGNOSTICS

# Explicit one-shot approval after a proven no-op. It queues normal guarded work;
# it never dispatches an installer, bypasses a window or marks the old job verified.
request_unapplied_retry() {
    local id="$1" name identity candidate before current proof
    if jq -e --arg id "$id" '.jobs[$id].kind=="docker" and .jobs[$id].status=="COMPLETED"' "$STATE_FILE" >/dev/null;then
        SUMMARY='Original update already verified; no retry queued';log INFO "$SUMMARY";return 0
    fi
    jq -e --arg id "$id" '.jobs[$id] as $j|$j.kind=="docker" and $j.status=="ATTENTION" and ($j.nativeExit==0 or (($j.nativeExit|IN(124,137,143)) and ($j.installerNoOpVerifiedAt // 0)>0)) and $j.installerFinishedVerified==true and ($j.retryOf // "")=="" and ($j.noOpRetryApprovedAt // 0)==0' "$STATE_FILE" >/dev/null || return 1
    native_installer_idle || return 1
    if job_verified "$id";then
        SUMMARY='Approved image is already installed and ready; no retry queued; normal follow-up verification continues'
        log INFO "$SUMMARY";return 0
    fi
    [[ "$VERIFY_REASON" == image_not_applied ]] || return 1
    name=$(jq -r --arg id "$id" '.jobs[$id].name' "$STATE_FILE")
    identity=$(jq -r --arg id "$id" '.jobs[$id].identity' "$STATE_FILE")
    candidate=$(jq -r --arg id "$id" '.jobs[$id].candidate' "$STATE_FILE")
    before=$(jq -r --arg id "$id" '.jobs[$id].recoveryPath' "$STATE_FILE")/definition-before.json
    [[ -f "$before" && ! -L "$before" ]] || return 1
    jq -e --slurpfile old "$before" '.running==true and .templateHash==$old[0].templateHash' "$TMP_DIR/definition-after.json" >/dev/null || return 1
    update_definition_preserved "$before" "$TMP_DIR/definition-after.json" || return 1
    readiness "$name" --readiness || return 1
    current=$(adapter docker-check "$identity" "$name" "$STATE_FILE") || return 1
    jq -e --arg candidate "$candidate" '.available==true and .remote==$candidate' <<<"$current" >/dev/null || return 1
    proof=$(jq -c '{id,imageId,templateHash,running}' "$TMP_DIR/definition-after.json") || return 1
    record_job_verification "$id" || return 1
    job_update "$id" '.jobs[$id]+={status:"DEFERRED",retryAt:$now,noOpRetryApprovedAt:$now,noOpProof:$proof,reason:"Previous container/image/settings unchanged; one explicit retry queued. Original native attempt and recovery evidence retained."}' --argjson now "$(date +%s)" --argjson proof "$proof" || return 1
    event normal 'Controlled update retry queued' "$name: previous image and settings verified unchanged; native installer completion and application readiness checked. One retry is queued for the next eligible maintenance slot with normal backups, schedules, quotas and identity checks. No update success is claimed." "retry-approved:$id"
}


install_one() {
    local key kind name identity candidate approved now count job_id old_id='' old_image='' recovery_path native_rc=0 post_guard_failed=false fresh version_before=null retry_parent=''
    [[ $(jq -r .enabled "$POLICY_FILE") == true ]] && window_open && within_budget 30 || return 0
    # Uncertain/running installers remain global; completed Docker installers
    # hold only the affected dependency group while reconciliation continues.
    now=$(date +%s)
    count=$(jq --argjson cutoff "$((now-86400))" '[.jobs[]|select((.dispatchedAt // 0)>=$cutoff)]|length' "$STATE_FILE")
    ((count<$(jq -r '.limits.dailyTotal // 8' "$POLICY_FILE"))) || return 0
    adapter_compatible || { RESULT=DEFERRED;SUMMARY='Native update adapter unverified on this OS/interface; no automatic install';event warning 'Automatic installation deferred' "$SUMMARY; read-only evidence and existing intents retained. Validate native interfaces before enabling a new OS adapter." adapter-unverified;return 0; }
    while IFS=$'\t' read -r key kind name identity candidate;do
      [[ "$name" != unRAIDServer.plg ]] || continue
      local estimate
      estimate=$(jq -r --arg name "$name" --arg kind "$kind" '[.jobs[]|select(.name==$name and .kind==$kind and .installerFinishedVerified==true and (.nativeFinishedAt|type)=="number" and (.dispatchedAt|type)=="number" and .nativeFinishedAt>.dispatchedAt)|.nativeFinishedAt-.dispatchedAt]|if length>=3 then ((max*1.3+30|ceil)|[.,120]|max|[.,630]|min) else 630 end' "$STATE_FILE") || estimate=630
      if ! within_budget "$estimate";then decision "$key" "Estimated installer work does not fit remaining run budget; next eligible pass retries";continue;fi
      approved=$(jq -r --arg kind "$kind" --arg name "$name" --arg identity "$identity" '(if $kind=="docker" then .docker[$name] else .plugins[$name] end) as $p | ($p.allow==true and $p.identity==$identity)' "$POLICY_FILE")
      [[ "$approved" == true ]] || continue
      pending_update_guard "$kind" "$name" "$identity" || { decision "$key" "$SUMMARY";continue; }
      scheduled_work_guard "$kind" "$name" prepare || { decision "$key" "$SUMMARY";continue; }
      # Failed/unexpected outcomes stay held. An unchanged-image no-op can be
      # deferred only by explicit one-shot approval; all dispatch guards remain.
      jq -e --arg key "$key" --arg candidate "$candidate" --argjson cutoff "$((now-6*3600))" --argjson now "$now" 'all(.jobs[];.item!=$key or .candidate!=$candidate or (.status=="DEFERRED" and (.retryAt // (.startedAt+21600))<=$now))' "$STATE_FILE" >/dev/null || continue
      retry_parent=$(jq -r --arg key "$key" --arg candidate "$candidate" '[.jobs|to_entries[]|select(.value.item==$key and .value.candidate==$candidate and (.value.noOpRetryApprovedAt // 0)>0 and (.value.noOpRetryDispatchedAt // 0)==0)]|sort_by(.value.noOpRetryApprovedAt)|last|.key // ""' "$STATE_FILE") || return 1
      quota_available "$kind" || { decision "$key" "Rolling 24-hour $kind update limit reached";continue; }
      backup_evidence "$kind" || { decision "$key" "${BACKUP_REASON:-Recent verified backup evidence unavailable}";log INFO "$name: DEFERRED; ${BACKUP_REASON:-recent verified backup evidence unavailable}";continue; }
      if [[ "$kind" == docker ]];then
        jq -e --arg name "$name" '.docker[$name].running==true and .docker[$name].managed=="dockerman"' "$TMP_DIR/inventory.json" >/dev/null || { decision "$key" "Container stopped or not managed by DockerMan";continue; }
        # Require readiness before taking down an already unhealthy application.
        readiness "$name" || { decision "$key" "$(jq -r '.detail // "Strong application readiness not established"' "$TMP_DIR/readiness.json" 2>/dev/null)";log INFO "$name: DEFERRED; busy or application readiness unverified";continue; }
        adapter docker-check "$identity" "$name" "$STATE_FILE" >"$TMP_DIR/fresh.json" || { decision "$key" "Fresh registry/container digest could not be verified";continue; }
        [[ $(jq -r .remote "$TMP_DIR/fresh.json") == "$candidate" ]] || { decision "$key" "Registry candidate changed; stability hold restarts on the next check";continue; }
        adapter definition "$name" >"$TMP_DIR/definition-before.json" || { decision "$key" "Current container/template definition unavailable";continue; }
        [[ $(jq -r .templateHash "$TMP_DIR/definition-before.json") == "$(jq -r --arg name "$name" '.docker[$name].templateHash' "$TMP_DIR/inventory.json")" ]] || { decision "$key" "Template changed during preflight; current settings preserved";continue; }
        same_repository "$(jq -r .runtimeImage "$TMP_DIR/definition-before.json")" "$identity" || { decision "$key" "Running image channel differs from saved template";log WARNING "$name: DEFERRED; running image channel differs from saved template; no update started";continue; }
        old_id=$(jq -r .id "$TMP_DIR/definition-before.json");old_image=$(jq -r .imageId "$TMP_DIR/definition-before.json")
        if [[ -n "$retry_parent" ]];then
          local original_definition
          original_definition=$(jq -r --arg id "$retry_parent" '.jobs[$id].recoveryPath' "$STATE_FILE")/definition-before.json
          if ! jq -e --arg id "$retry_parent" --slurpfile fresh "$TMP_DIR/definition-before.json" '.jobs[$id].noOpProof as $p|$p.id==$fresh[0].id and $p.imageId==$fresh[0].imageId and $p.templateHash==$fresh[0].templateHash' "$STATE_FILE" >/dev/null ||
             ! update_definition_preserved "$original_definition" "$TMP_DIR/definition-before.json";then
            decision "$key" 'Controlled retry deferred: container/image/settings changed after approval; review current identity';continue
          fi
        fi
      else
        bounded 120 "$NATIVE_PLUGIN" check "$name" >"$TMP_DIR/plugin-final-check.log" 2>&1 && adapter plugin-check "$name" >"$TMP_DIR/fresh.json" || { decision "$key" "Fresh plugin evidence unavailable";continue; }
        jq -e --arg version "$candidate" --arg identity "$identity" '.available==true and .compatible==true and .busy==false and .candidate.version==$version and .candidate.url==$identity' "$TMP_DIR/fresh.json" >/dev/null || { decision "$key" "Plugin candidate incompatible, busy, changed or no longer available";continue; }
        [[ $(jq -r .candidate.sha256 "$TMP_DIR/fresh.json") == "$(jq -r --arg key "$key" '.items[$key].evidence.candidate.sha256' "$STATE_FILE")" ]] || { decision "$key" "Plugin manifest changed; waiting for fresh stable candidate evidence";continue; }
        bounded 30 "$NATIVE_PLUGIN" validate "/tmp/plugins/$name" >"$TMP_DIR/plugin-validate.log" 2>&1 || { decision "$key" "Native plugin package/hash validation failed";continue; }
      fi
      if [[ "$kind" == plugin ]];then plugin_service_guard "$name" || { decision "$key" "Host network or Plex/GPU dependency is active/unverified; plugin update deferred";continue; };fi
      if ! maintenance_guard "$kind" "$name" "$identity";then
        decision "$key" "${SUMMARY:-Maintenance guard unavailable}";log INFO "${SUMMARY:-Maintenance conditions unavailable; installation deferred}"
        release_operation_locks
        [[ "$GUARD_GLOBAL" != true ]] || return 0
        continue
      fi
      # The producer finished while we waited; prove current readiness again.
      if [[ "$kind" == docker ]] && ! readiness "$name";then
        decision "$key" "$(jq -r '.detail // "Application busy after handoff; update deferred"' "$TMP_DIR/readiness.json" 2>/dev/null)"
        clear_update_request;CURRENT_REQUEST='';REQUEST_KEEP=false;release_operation_locks;continue
      fi
      decision "$key" "Recovery preparation started"
      PHASE=install;job_id="$(date +%Y%m%d_%H%M%S)_${kind}_${name}_$$"
      recovery_path="$ROLLBACK_ROOT/$job_id"
      version_before=null
      if [[ "$kind" == docker ]];then version_before=$(update_capture_version_safe "$name" "$old_id" "$old_image") || version_before=null;fi
      mutate --argjson versionBefore "$version_before" --arg id "$job_id" --arg item "$key" --arg kind "$kind" --arg name "$name" --arg identity "$identity" --arg candidate "$candidate" \
        --arg previous "$(jq -r '.local // .installed.version // "unknown"' "$TMP_DIR/fresh.json")" --arg oldId "$old_id" --arg oldImage "$old_image" --arg path "$recovery_path" --argjson now "$now" \
        --arg retryParent "$retry_parent" \
        '.jobs[$id]={versionBefore:$versionBefore,previous:$previous,item:$item,kind:$kind,name:$name,identity:$identity,candidate:$candidate,status:"PREPARING",startedAt:$now,oldId:$oldId,oldImage:$oldImage,recoveryPath:$path,verifiedScans:0,retryOf:(if $retryParent=="" then null else $retryParent end)}' || {
          SUMMARY="$name update preparation failed: durable update journal could not be created; native installer was not called; application unchanged"
          log ERROR "$SUMMARY";return 1
        }
      if ! prepare_recovery_set "$kind" "$name" "$job_id" "$old_image";then
        defer_prepared "$job_id" "Recovery evidence preparation failed; native installer not called: ${RECOVERY_REASON:-archive preparation unavailable}" || return 1
        event warning 'Update deferred before installation' "$name: recovery evidence could not be prepared; native installer was not called and the current application was retained. Reason: ${RECOVERY_REASON:-Recovery preparation did not complete}." "prepare:$key:$candidate" || return 1
        release_pre_dispatch;continue
      fi
      if [[ "$kind" == docker ]] && ! prepare_native_update_diagnostics;then
        defer_prepared "$job_id" 'Native diagnostic interface unsupported; no update dispatched' || return 1;release_pre_dispatch;continue
      fi
      if [[ "$kind" == docker ]];then start_container_lease "$name" "$old_id" || { defer_prepared "$job_id" 'Existing maintenance lease; native installer not called' || return 1;release_pre_dispatch;continue; };fi
      # Recheck backup/interface/window and unchanged installed identity at the
      # final boundary. A late hold is known non-dispatch, not an uncertain POST.
      if ! window_open || ! within_budget "$estimate" || ! adapter_compatible;then defer_prepared "$job_id" 'Final window/runtime/interface guard deferred before native installer';return 0;fi
      if [[ "$kind" == docker ]];then
        fresh=$(docker_cmd inspect "$name" --format '{{.Id}}') || return 1
        readiness "$name" || { decision "$key" "$(jq -r '.detail // "Application busy or readiness unverified"' "$TMP_DIR/readiness.json" 2>/dev/null)";defer_prepared "$job_id" 'Final application readiness/busy guard deferred before dispatch' || return 1;release_pre_dispatch;continue; }
        [[ "$fresh" == "$old_id" ]] || { defer_prepared "$job_id" 'Installed identity changed; native installer not called' || return 1;release_pre_dispatch;continue; }
      fi
      if ! scheduled_work_guard "$kind" "$name" dispatch;then
        decision "$key" "$SUMMARY";defer_prepared "$job_id" "$SUMMARY" || return 1;release_pre_dispatch;continue
      fi
      job_update "$job_id" '.jobs[$id].status="INTENT" | .jobs[$id].dispatchedAt=$now | .jobs[$id].candidateHash=$hash | (if .jobs[$id].retryOf!=null then .jobs[.jobs[$id].retryOf].noOpRetryDispatchedAt=$now | .jobs[.jobs[$id].retryOf].noOpRetryChild=$id else . end) | .items[.jobs[$id].item].missedUpdateWindows=0 | .items[.jobs[$id].item].updateWaitWindows={}' --arg hash "$( [[ "$kind" != plugin ]] || jq -r .candidate.sha256 "$TMP_DIR/fresh.json" )" --argjson now "$(date +%s)" || return 1
      INSTALL_ACTIVE=true
      if [[ "$kind" == docker ]];then bounded 420 "$TMP_DIR/native-capture/update_container" "$name" >"$TMP_DIR/native-install.log" 2>&1 || native_rc=$?
      else bounded 300 "$NATIVE_PLUGIN" update "$name" >"$TMP_DIR/native-install.log" 2>&1 || native_rc=$?;fi
      INSTALL_ACTIVE=false
      local finished_verified=false
      if ((native_rc!=124 && native_rc!=137 && native_rc!=143)) && native_installer_idle;then finished_verified=true;fi
      job_update "$job_id" '.jobs[$id].nativeFinishedAt=$now | .jobs[$id].installerFinishedVerified=$finished' --argjson now "$(date +%s)" --argjson finished "$finished_verified" || return 1
      if [[ "$kind" == plugin ]];then
        enforce_single_installer || post_guard_failed=true
      fi
      tail -c 16384 "$TMP_DIR/native-install.log" >"$recovery_path/native-install.log" || true
      if [[ "$kind" == docker ]];then
        cp "$TMP_DIR/native-capture/proof.json" "$recovery_path/native-diagnostics.json" || return 1
        local diagnostic_line
        diagnostic_line=$(grep -E '^Native UI: (Error:|Configuration not found)' "$recovery_path/native-install.log" | tail -1 || true)
        [[ -n "$diagnostic_line" ]] || diagnostic_line=$(grep '^Native UI:' "$recovery_path/native-install.log" | tail -1 || true)
        job_update "$job_id" '.jobs[$id].nativeDiagnostic=$detail' --arg detail "${diagnostic_line:-No recognized native UI status/error message was captured; installation still requires exact read-back verification.}" || return 1
      fi
      # Native helpers can return zero despite a failed recreation. Read-back,
      # not the exit code or an HTML completion banner, establishes completion.
      job_update "$job_id" '.jobs[$id].status="VERIFYING" | .jobs[$id].nativeExit=$exit | .jobs[$id].postInstallGuardFailed=$guard' --argjson guard "$post_guard_failed" --argjson exit "$native_rc" || return 1
      if job_verified "$job_id";then
        record_job_verification "$job_id" || return 1
        job_update "$job_id" '.jobs[$id].verifiedScans=1' || return 1
        local first_evidence='expected image digest, retained settings and initial readiness verified'
        [[ "$kind" != plugin ]] || first_evidence='expected plugin version/source/manifest and completed native task verified'
        event normal 'Update installed; follow-up verification pending' "$name: native installer completed; $first_evidence. A second scheduled observation will confirm stability. Recovery set: $recovery_path. No image channel or application settings were changed by this coordinator." "installed:$job_id" || return 1
      elif [[ "${VERIFY_REASON:-}" == readiness ]];then
        record_job_verification "$job_id" || return 1
        REQUEST_KEEP=true
        if [[ -n "$CURRENT_REQUEST" && -f "$CURRENT_REQUEST" ]];then
          jq --argjson expires "$(( $(date +%s)+1200 ))" '.expires=$expires | .phase="startup_grace"' "$CURRENT_REQUEST" >"$TMP_DIR/request-startup" && mv "$TMP_DIR/request-startup" "$CURRENT_REQUEST" || return 1
        fi
        event normal 'Update installed; startup verification pending' "$name: expected image digest and retained configuration verified; application readiness is still pending within the 20-minute startup grace. Affected dependency installations and watchdog restarts remain held while scheduled reconciliation checks readiness; independent Docker apps may continue only after installer completion is verified. Recovery set: $recovery_path." "startup:$job_id" || return 1
      else
        record_job_verification "$job_id" || return 1
        RESULT=ATTENTION
        job_update "$job_id" '.jobs[$id].status="ATTENTION"' || return 1
        event alert 'Update outcome requires attention' "$name: native installer exit=$native_rc; verification gate=${VERIFY_REASON:-unverified}; ${VERIFY_DETAIL:-read-back evidence incomplete}. Affected application/dependency updates are held; uncertain installer completion or plugin outcomes still hold all updates. Previous-image/configuration or plugin-definition recovery evidence and the backup reference are retained at $recovery_path. No blind replay or database rollback was attempted." "attention:$job_id" || return 1
      fi
      return 0
    done < <(jq -r --slurpfile policy "$POLICY_FILE" --argjson now "$now" '
      .items|to_entries|sort_by([-(.value.missedUpdateWindows // 0),(.value.candidateSeenAt // 0)])|.[]|.value as $i|
      (if $i.kind=="docker" then $policy[0].docker[$i.name] else $policy[0].plugins[$i.name] end) as $p|
      (($p.candidateHoldHours // $policy[0].limits.candidateHoldHours // 24)*3600) as $hold|
      select($i.missingScans==0 and $i.available==true and $i.checkStatus=="VERIFIED" and $i.candidateSeenAt<=$now-$hold)|
      [.key,$i.kind,$i.name,$i.identity,$i.candidate]|@tsv' "$STATE_FILE")
}

# One explicit decision per candidate; daily reporting retains the actual guard.
decision() {
    mutate --arg key "$1" --arg reason "${2:-Update deferred by safety guard}" --argjson now "$(date +%s)" '
      .items[$key].decision={at:$now,candidate:.items[$key].candidate,reason:($reason[0:1200])}'
}

# CA may regenerate its cron files during a plugin upgrade. Keep a single
# automatic installer and verify User Scripts did not lose the coordinator job.
enforce_single_installer() {
    local ca="${CA_SETTINGS_ROOT:-/boot/config/plugins/ca.update.applications}" root="${USER_SCRIPTS_ROOT:-/boot/config/plugins/user.scripts}" file temp cron changed=false launcher="${USER_SCRIPTS_LAUNCHER:-/usr/local/emhttp/plugins/user.scripts/startCustom.php}"
    if [[ -d "$ca" ]];then
      for file in DockerUpdateSettings.json AutoUpdateSettings.json;do
        if [[ ! -e "$ca/$file" && ! -e /var/log/plugins/ca.update.applications.plg ]];then continue;fi
        [[ -f "$ca/$file" && ! -L "$ca/$file" ]] && jq -e 'type=="object" and (.cron|type)=="object"' "$ca/$file" >/dev/null || return 1
        if [[ "$file" == DockerUpdateSettings.json ]];then
          jq -e '.cron.dockerCronFrequency=="disabled" and .global.dockerUpdateAll=="no"' "$ca/$file" >/dev/null && continue
        else jq -e '.cron.pluginCronFrequency=="disabled" and .Global=="false"' "$ca/$file" >/dev/null && continue;fi
        temp=$(mktemp "$ca/.coordinator.XXXXXX") || return 1
        if [[ "$file" == DockerUpdateSettings.json ]];then
          jq '.cron.dockerCronFrequency="disabled" | .global.dockerUpdateAll="no"' "$ca/$file" >"$temp" || return 1
        else jq '.cron.pluginCronFrequency="disabled" | .Global="false"' "$ca/$file" >"$temp" || return 1;fi
        if cmp -s "$temp" "$ca/$file";then rm -f "$temp";else mv "$temp" "$ca/$file" || return 1;changed=true;fi
      done
      for file in docker_update.cron plugin_update.cron;do
        [[ ! -L "$ca/$file" ]] || return 1
        if [[ ! -f "$ca/$file" ]] || grep -Eq '^[[:space:]]*[^#[:space:]]' "$ca/$file";then printf '# Automatic installations delegated to system_update_coordinator\n' >"$ca/$file" || return 1;changed=true;fi
      done
    fi
    [[ -r "$launcher" && ! -L "$launcher" ]] || return 1
    local catalogue active_path
    catalogue=$(usr_scripts_catalog "$root/schedule.json" "$root/scripts") || return 1
    active_path=$(jq -er '[.jobs[]|select((.role=="system_update_coordinator" or .name=="system_update_coordinator") and .present and .enabled and .frequency=="custom")][0].path' <<<"$catalogue") || return 1
    bounded 8 php -l "$launcher" >/dev/null 2>&1 || return 1

    [[ "$changed" != true ]] || update_cron || return 1
    cron=$(bounded 8 crontab -c /etc/cron.d -l) || return 1
    if ! grep -Fq "$active_path" <<<"$cron";then update_cron || return 1;cron=$(bounded 8 crontab -c /etc/cron.d -l) || return 1;grep -Fq "$active_path" <<<"$cron" || return 1;fi
    ! grep -Eq 'ca.update.applications/.+(updateDocker|updatePlugins)' <<<"$cron"
}

next_update_attempt() { calendar_eval next "${1:-$(date +%s)}" | jq -er .at; }

add_hold() {
    jq -nc --arg code "$1" --arg reason "$2" '{code:$code,reason:$reason}' >>"$TMP_DIR/holds.ndjson"
}
track_update_windows() {
    # Count only windows where this coordinator actually observed an approved,
    # mature candidate. No retrospective guesses after downtime or installation.
    local now="${1:-$(date +%s)}" current
    current=$(calendar_eval window "$now") || return 1
    mutate --argjson now "$now" --argjson current "$current" --slurpfile policy "$POLICY_FILE" '
      .jobs as $jobs | $policy[0] as $p |
      .items |= with_entries(.key as $key | .value |= (
        reduce ((.updateWaitWindows // {})|to_entries[]|select(.value.status=="OPEN" and .value.end<=$now)) as $w (. ;
          if $p.enabled!=true then .updateWaitWindows[$w.key].status="SKIPPED"
          elif any($jobs[];.item==$key and (.dispatchedAt // 0)>=$w.value.start and (.dispatchedAt // 0)<$w.value.end) then
            .updateWaitWindows[$w.key].status="UPDATED" | .missedUpdateWindows=0
          else .updateWaitWindows[$w.key].status="MISSED" | .missedUpdateWindows=((.missedUpdateWindows // 0)+1) end) |
        . as $i | (if .kind=="docker" then $p.docker[.name] else $p.plugins[.name] end) as $a |
        if .available!=true then .missedUpdateWindows=0 | .updateWaitWindows={} else . end |
        if $p.enabled==true and $current.current!=null and .name!="unRAIDServer.plg" and .available==true and .checkStatus=="VERIFIED" and (.missingScans // 0)==0 and
           $a.allow==true and $a.identity==.identity and (.candidateSeenAt // $now)+(($a.candidateHoldHours // $p.limits.candidateHoldHours // 24)*3600)<=$now and
           (any($jobs[];.item==$key and .candidate==$i.candidate and .status!="DEFERRED")|not) then
          .updateWaitWindows[$current.current.id]=((.updateWaitWindows[$current.current.id] // $current.current)+{status:"OPEN"})
        else . end |
        .updateWaitWindows=((.updateWaitWindows // {})|to_entries|sort_by(.value.start)|.[-16:]|from_entries)
      ))' || return 1
}
warn_starved_updates() {
    local row name count detail day
    [[ $(jq -r .enabled "$POLICY_FILE") == true ]] || return 0
    day=$(TZ=Asia/Singapore date +%F)
    while IFS= read -r row;do
      name=$(jq -r .name <<<"$row");count=$(jq -r .missedUpdateWindows <<<"$row")
      detail=$(jq -r '[.holds.reasons[]?.reason]|join("; ")' <<<"$row")
      event normal 'Repeated update deferral; queue priority increased' "[WARNING] $name missed $count observed eligible update windows. Action: raised queue priority; all activity, backup and schedule guards remain enforced. Current observations: ${detail:-Final checks pending}. Delivery remains in the single grouped daily report; no app was stopped to force an update." "starved:$name:$day" || return 1
    done < <(jq -c --slurpfile policy "$POLICY_FILE" '.items[]|. as $i|select(.available==true and (.missingScans // 0)==0 and (.missedUpdateWindows // 0)>=2)| (if .kind=="docker" then $policy[0].docker[.name] else $policy[0].plugins[.name] end) as $a|select($a.allow==true and $a.identity==$i.identity)' "$STATE_FILE")
}

# SECTION: Update admission
# Explain current maintenance, scheduling and application-specific holds.
collect_update_holds() {
    # Read-only assessment after installation work, so reporting cannot consume
    # its preparation budget. Cache expensive readiness for at most 30 minutes.
    local key kind name identity row now age hours retry candidate family lock mode cached checks=0 array_reason='' backup_docker='' backup_plugin=''
    local interface_bad=false saved_summary="$SUMMARY"
    now=$(date +%s)
    adapter_compatible || interface_bad=true
    array_update_guard || array_reason="$SUMMARY"
    backup_evidence docker || backup_docker="${BACKUP_REASON:-Verified appdata backup unavailable}"
    backup_evidence plugin || backup_plugin="${BACKUP_REASON:-Verified boot backup unavailable}"
    while IFS=$'\t' read -r key kind name identity candidate;do
      within_budget 30 || break
      : >"$TMP_DIR/holds.ndjson"
      jq -e '.scheduleVerification.valid!=false' "$STATE_FILE" >/dev/null || add_hold cron-timing "Live cron timing differs from the dynamic schedule; installation waits for reconciliation"
      row=$(jq -c --arg key "$key" '.items[$key]' "$STATE_FILE")
      hours=$(jq -r --arg kind "$kind" --arg name "$name" '(if $kind=="docker" then .docker[$name] else .plugins[$name] end).candidateHoldHours // .limits.candidateHoldHours // 24' "$POLICY_FILE")
      age=$(( $(jq -r '.candidateSeenAt // 0' <<<"$row")+hours*3600 ));retry=$((now+1));((age<=retry)) || retry=$age
      [[ "$name" != unRAIDServer.plg ]] || add_hold manual-os 'Unraid OS updates remain manual'
      [[ $(jq -r .enabled "$POLICY_FILE") == true ]] || add_hold paused 'Automatic updates paused'
      window_open || add_hold window 'Outside the approved installation window'
      ((age<=now)) || add_hold candidate-age "Candidate observation hold: $hours hour(s); new digests restart this timer"
      jq -e --arg kind "$kind" --arg name "$name" --arg identity "$identity" '(if $kind=="docker" then .docker[$name] else .plugins[$name] end)|.allow==true and .identity==$identity' "$POLICY_FILE" >/dev/null || add_hold approval 'Installed repository/source identity is not approved'
      [[ $(jq -r .checkStatus <<<"$row") == VERIFIED ]] || add_hold registry 'Fresh registry/native evidence unavailable'
      [[ $(jq -r '.missingScans // 0' <<<"$row") == 0 ]] || add_hold presence 'Presence needs complete inventory confirmation'
      [[ "$interface_bad" != true ]] || add_hold native-interface 'Native Unraid updater interface/OS compatibility could not be verified'
      [[ -z "$array_reason" ]] || add_hold array "$array_reason"
      native_installer_idle || add_hold installer 'Native installer/package operation still active; all updates wait'
      pending_update_guard "$kind" "$name" "$identity" || add_hold pending "$SUMMARY"
      if window_open;then
        if within_budget 75;then scheduled_work_guard "$kind" "$name" prepare || add_hold scheduled-work "$SUMMARY";else add_hold schedule-pending 'Finish-by schedule evidence requires refresh before installation';fi
      fi
      # Previous image archive limits are independent of application activity.
      if [[ "$kind" == docker ]];then
        local image size free maximum
        image=$(jq -r --arg name "$name" '.inventory.docker[$name].imageId // ""' "$STATE_FILE")
        if [[ -n "$image" ]];then
          size=$(docker_cmd image inspect "$image" --format '{{.Size}}' 2>/dev/null) || size=''
          maximum=$(jq -r '.limits.imageMaxBytes // 4294967296' "$POLICY_FILE")
          if [[ "$size" =~ ^[0-9]+$ ]];then
            ((size<=maximum)) || add_hold image-size "Previous image is larger than the configured $maximum byte recovery limit"
            free=$(df -PB1 "$VAULT_MOUNT"|awk 'NR==2{print $4}')
            [[ "$free" =~ ^[0-9]+$ ]] && ((free>=size+10737418240)) || add_hold recovery-space 'Vault space must cover the previous image plus 10 GiB reserve'
          else add_hold image-evidence 'Previous image size could not be verified for recovery preparation';fi
        fi
      fi
      if [[ "$kind" == docker ]];then
        [[ -z "$backup_docker" ]] || add_hold backup "$backup_docker"
        jq -e --arg name "$name" '.inventory.docker[$name].running==true and .inventory.docker[$name].managed=="dockerman"' "$STATE_FILE" >/dev/null || add_hold stopped 'Container stopped or not managed by DockerMan; no automatic start'
      else [[ -z "$backup_plugin" ]] || add_hold backup "$backup_plugin";fi
      quota_available "$kind" || add_hold quota "Rolling 24-hour $kind installation limit reached"
      local total
      total=$(jq --argjson since "$((now-86400))" '[.jobs[]|select((.dispatchedAt // 0)>=$since)]|length' "$STATE_FILE")
      ((total<$(jq -r '.limits.dailyTotal // 8' "$POLICY_FILE"))) || add_hold total-quota 'Combined rolling 24-hour installation limit reached'
      for lock in /tmp/backup_cache_appdata.lock /tmp/backup_boot_disk.lock;do
        [[ ! -e "$lock" ]] || flock -s -n "$lock" -c true || add_hold backup-active "Protected ${lock##*/} operation active"
      done
      target_coordination "$kind" "$name" "$identity"
      mode=-s;[[ "$COORD_EXCLUSIVE" != true ]] || mode=-x
      if window_open;then
        [[ ! -e "$ARR_BACKUP_GATE" ]] || flock "$mode" -n "$ARR_BACKUP_GATE" -c true || add_hold coordination 'Short application operation active; dispatch waits for its verified completion and retries within the window'
        for lock in "${COORD_LOCKS[@]}";do
          [[ ! -e "$lock" ]] || flock -s -n "$lock" -c true || add_hold producer "Existing ${lock##*/} producer must finish"
        done
      fi
      # Keep same-candidate suppression visible alongside other independent holds.
      jq -e --arg key "$key" --arg c "$candidate" --argjson now "$now" 'any(.jobs[];.item==$key and .candidate==$c and (.status!="DEFERRED" or (.retryAt // (.startedAt+21600))>$now))' "$STATE_FILE" >/dev/null && add_hold journal 'Candidate already handled or unresolved; no blind reinstall'
      cached=$(jq -c '.readinessAssessment // {}' <<<"$row")
      if [[ "$kind" == docker ]] && ((now-$(jq -r '.at // 0' <<<"$cached")>=1800 && checks<4)) && within_budget 75;then
        checks=$((checks+1))
        readiness "$name" || true
        if jq -e '(.ready|type)=="boolean"' "$TMP_DIR/readiness.json" >/dev/null 2>&1;then
          cached=$(jq --argjson at "$now" '{at:$at,ready,detail}' "$TMP_DIR/readiness.json")
          mutate --arg key "$key" --argjson evidence "$cached" '.items[$key].readinessAssessment=$evidence' || return 1
        fi
      fi
      if [[ "$kind" == docker && "$name" =~ ^(sonarr|radarr)$ ]] && jq -e '.inventory.docker.recyclarr.running==true' "$STATE_FILE" >/dev/null;then
        if within_budget 75;then readiness recyclarr || add_hold dependency "$(jq -r '.detail // "Recyclarr activity unavailable"' "$TMP_DIR/readiness.json" 2>/dev/null)";else add_hold dependency-pending 'Recyclarr sync readiness requires refresh before installation';fi
      fi
      if [[ "$kind" == plugin ]];then
        if within_budget 75;then plugin_service_guard "$name" || add_hold plugin-dependency 'Host network/Plex GPU dependency readiness is busy or unverified';else add_hold dependency-pending 'Plugin dependency readiness requires refresh before installation';fi
      fi
      if [[ "$kind" == docker ]];then
        if ((now-$(jq -r '.at // 0' <<<"$cached")>=1800));then add_hold readiness-pending 'Application activity evidence needs refresh before installation'
        elif [[ $(jq -r '.ready // false' <<<"$cached") != true ]];then add_hold application "$(jq -r '.detail // "Application activity/readiness unavailable"' <<<"$cached"); evidence checked $(TZ=Asia/Singapore date -d "@$(jq -r .at <<<"$cached")" '+%Y-%m-%d %H:%M SGT')";fi
      fi
      retry=$(next_update_attempt "$retry") || return 1
      jq -s 'unique_by(.code,.reason)' "$TMP_DIR/holds.ndjson" >"$TMP_DIR/holds.json" || return 1
      mutate --arg key "$key" --arg c "$candidate" --argjson now "$now" --argjson retry "$retry" --slurpfile holds "$TMP_DIR/holds.json" '.items[$key].holds={at:$now,candidate:$c,nextAttemptAt:$retry,reasons:$holds[0]} | .items[$key].candidateStatus="CANDIDATE" | .items[$key].scheduling={state:(if any($holds[0][];.code!="window") then "WAITING_CHECKS" elif any($holds[0][];.code=="window") then "WAITING_WINDOW" else "READY_FOR_SLOT" end),nextAttemptAt:$retry,assessedAt:$now}' || return 1
    done < <(jq -r '.items|to_entries|sort_by(.value.readinessAssessment.at // 0)|.[]|select(.value.available==true)|[.key,.value.kind,.value.name,.value.identity,.value.candidate]|@tsv' "$STATE_FILE")
    SUMMARY="$saved_summary"
}

# The final line describes the complete queue, not the last candidate visited.
update_queue_summary() {
    jq -r '
      def names: if length==0 then "none" else sort|join(", ") end;
      ([.jobs[]|select(.status=="INTENT" or .status=="VERIFYING" or .status=="ATTENTION")]) as $pending |
      ([.items[]|select((.missingScans // 0)==0 and .available==true)|. as $i|select(all($pending[];.item!=($i.kind+":"+$i.name)))|.name]) as $available |
      "Available update candidates: "+($available|names)+"; verification pending: "+([$pending[].name]|unique|names)+
      "; unverified checks: "+([.items[]|select((.missingScans // 0)==0 and .checkStatus=="UNVERIFIED")]|length|tostring)+
      ". Per-item holds are retained in --candidates and the grouped report"' "$STATE_FILE"
}
log_update_queue_changes() {
    local row key signature previous reason
    while IFS= read -r row;do
      key=$(jq -r .key <<<"$row")
      signature=$(jq -Sc '{candidate,status,reason}' <<<"$row"|sha256sum|cut -d ' ' -f1)
      previous=$(jq -r --arg key "$key" '.items[$key].lastQueueLoggedSignature // ""' "$STATE_FILE")
      [[ "$signature" != "$previous" ]] || continue
      reason=$(jq -r '.reason' <<<"$row")
      log INFO "Update queue $key: $(jq -r .status <<<"$row"); $reason"
      mutate --arg key "$key" --arg signature "$signature" '.items[$key].lastQueueLoggedSignature=$signature' || return 1
    done < <(jq -c '. as $s|.items|to_entries[]|select(.value.available==true)|.key as $key|.value as $i|
      ([$s.jobs[]|select(.item==$key and (.status=="INTENT" or .status=="VERIFYING" or .status=="ATTENTION"))]|sort_by(.startedAt)|last) as $j|
      {key:$key,candidate:$i.candidate,status:(if $j!=null then "VERIFICATION_PENDING" elif $i.checkStatus!="VERIFIED" then "EVIDENCE_UNVERIFIED" else ($i.scheduling.state // "CANDIDATE") end),
       reason:(if $j!=null then ($j.reason // "Installed update outcome awaits native image/settings/readiness verification") else ([($i.holds.reasons // [])[]|.reason]|if length>0 then join("; ") else "Queued for the next eligible maintenance slot" end) end)}' "$STATE_FILE")
}

update_report_model() {
    local mode="$1" events="${2:-}" input rc=0
    input=$(mktemp "${TMP_DIR:-/tmp}/update-report-input.XXXXXX") || return 1
    [[ -n "$events" ]] || { events=$(mktemp "${TMP_DIR:-/tmp}/update-report-events.XXXXXX") || { rm -f "$input";return 1; };printf '[]' >"$events";local owned_events="$events"; }
    if ! jq -n --slurpfile state "$STATE_FILE" --slurpfile policy "$POLICY_FILE" --slurpfile events "$events" --argjson now "$(date +%s)" "$(update_version_format_jq)"'
      {state:($state[0]|.jobs|=with_entries(.value += {versionText:version_transition(.value)})),policy:$policy[0],events:$events[0],now:$now}' >"$input";then
        rm -f "$input" "${owned_events:-}";return 1
    fi
    php -d auto_prepend_file= -d auto_append_file= /dev/stdin "$input" "$mode" <<'UPDATE_REPORT_PHP'
<?php
// Presentation only. Original event IDs remain the delivery acknowledgements.
declare(strict_types=1);
date_default_timezone_set('Asia/Singapore');
function text($v,int $limit=800):string {
 $s=is_scalar($v)?(string)$v:'';$s=preg_replace('/[\x00-\x08\x0b-\x1f\x7f]/','',$s);
 $s=preg_replace('/(https?:\/\/[^\s?#]+)[?#][^\s]+/i','$1?[REDACTED]',$s);
 $s=preg_replace('/(api[_-]?key|token|password|secret|authorization)\s*[=:]\s*[^\s,;]+/i','$1=[REDACTED]',$s);
 if(strlen($s)<=$limit)return $s;$short=substr($s,0,$limit);while($short!==''&&!preg_match('//u',$short))$short=substr($short,0,-1);return $short.' [details retained]';
}
function when($at):string {return is_numeric($at)&&(int)$at>0?date('d M H:i',(int)$at).' SGT':'not scheduled';}
// Classification is presentation only; image digest/configuration/readiness
// remain mandatory installation proof. Old journals without evidence stay unknown.
function applicationVersion(array $e):?string {
 $v=$e['applicationVersion']??(($e['versionSource']??'')==='native-api'?($e['version']??null):null);
 return is_string($v)&&preg_match('/^[A-Za-z0-9][A-Za-z0-9._+~-]{0,127}$/',$v)?preg_replace('/^v(?=[0-9])/','',$v):null;
}
function updateVersionLines(array $j):array {
 if(($j['kind']??'')==='plugin')return ['Version: '.text($j['previous']??'unknown',150).' -> '.text($j['candidate']??'unknown',150)];
 $before=$j['versionBefore']??[];$after=$j['versionAfter']??[];$a=applicationVersion($before);$b=applicationVersion($after);
 if($a!==null&&$b!==null&&$a!==$b)$lines=['Application version: '.$a.' -> '.$b];
 elseif($a!==null&&$b!==null&&isset($j['previous'],$j['candidate'])&&$j['previous']!==$j['candidate'])$lines=['Image rebuild; application version unchanged: '.$b];
 else $lines=['Image updated; application version comparison unavailable.'];
 if(isset($before['imageVersion'])||isset($after['imageVersion']))$lines[]='Image build: '.text($before['imageVersion']??'unavailable',150).' -> '.text($after['imageVersion']??'unavailable',150);
 if(($before['applicationVersionSource']??'')==='linuxserver-image-label'||($after['applicationVersionSource']??'')==='linuxserver-image-label')$lines[]='Application version source includes publisher image labels.';
 return $lines;
}
try {
 $input=json_decode(file_get_contents($argv[1]),true,512,JSON_THROW_ON_ERROR);
 $state=$input['state'];$policy=$input['policy'];$now=(int)$input['now'];$start=strtotime(date('Y-m-d 00:00:00',$now));
 $events=$input['events']??[];$mode=$argv[2];$items=$state['items']??[];$jobs=$state['jobs']??[];$retired=$state['retired']??[];
 $byItem=[];foreach($jobs as $id=>$job){$job['id']=$id;$key=$job['item']??(($job['kind']??'docker').':'.($job['name']??''));$byItem[$key][]=$job;}
 foreach($byItem as &$list)usort($list,fn($a,$b)=>($b['startedAt']??0)<=>($a['startedAt']??0));unset($list);
 $linked=[];$extra=[];
 foreach($events as $event){
  $key=$event['entityKey']??null;$job=$jobs[$event['jobId']??'']??null;
  if($key===null&&$job!==null)$key=$job['item']??($job['kind'].':'.$job['name']);
  if($key===null)foreach(array_unique(array_merge(array_keys($items),array_keys($byItem),array_keys($retired))) as $candidate){
   [$kind,$name]=array_pad(explode(':',$candidate,2),2,'');$detail=$event['detail']??'';
   if($name!==''&&(str_starts_with($detail,$name.':')||str_starts_with($detail,$kind.'/'.$name.':')||($event['eventKey']??'')==='retired-update:'.$candidate)){$key=$candidate;break;}
  }
  if($key!==null)$linked[$key][]=$event;else $extra[]=$event;
 }
 $keys=array_keys($linked);
 if($mode==='daily'||$mode==='preview'){
  foreach($items as $key=>$i)if(($i['available']??false)||($i['checkStatus']??'')!=='VERIFIED'||($i['missingScans']??0)>0)$keys[]=$key;
  foreach($byItem as $key=>$list)foreach($list as $job)if(in_array($job['status'],['INTENT','VERIFYING','ATTENTION'],true)||($job['status']==='COMPLETED'&&($job['verifiedAt']??0)>=$start)){$keys[]=$key;break;}
 }
 $groups=[];
 foreach(array_unique($keys) as $key){
  [$kind,$name]=array_pad(explode(':',$key,2),2,'');$i=$items[$key]??null;$list=$byItem[$key]??[];$source=$linked[$key]??[];
  $active=array_values(array_filter($list,fn($j)=>in_array($j['status'],['ATTENTION','INTENT','VERIFYING'],true)));
  usort($active,fn($a,$b)=>(($a['status']==='ATTENTION'?0:1)<=>($b['status']==='ATTENTION'?0:1))?:($b['startedAt']??0)<=>($a['startedAt']??0));
  $done=null;foreach($list as $j)if($j['status']==='COMPLETED'){$done=$j;break;}
  $category='other';$lines=[];$next=null;$importance='normal';$linkedJob=false;
  foreach($source as $e)if(isset($e['jobId'])&&isset($jobs[$e['jobId']]))$linkedJob=true;
  if($active){
   $j=$active[0];
   if($j['status']==='ATTENTION'){
    $category='attention';$gate=$j['lastVerification']['gate']??'';
    if($gate==='image_not_applied'){
     $lines[]='Update not applied; previous container and image remain in place.';
     if(isset($j['versionBefore']['version']))$lines[]='Retained version: '.text($j['versionBefore']['version'],150).'.';
     if(!empty($j['nativeDiagnostic']))$lines[]='Native updater: '.text($j['nativeDiagnostic'],600);
     $lines[]='Next step: Review native update evidence; one controlled retry can be approved only after unchanged image/settings and completed-installer checks.';
    }else{
     $detail=$j['reason']??$j['lastVerification']['detail']??'Installation or verification could not be confirmed.';
     if($gate==='digest_mismatch')$detail='Installed image does not match the approved update; detailed digests are retained in the update evidence.';
     $lines[]='Update outcome needs review: '.text($detail);
     $lines[]='Next step: Review the failed check; automatic replay remains blocked.';
    }
    $importance='warning';
   }
   else{$category='verifying';$lines[]=$j['status']==='INTENT'?'Installation outcome has not yet been confirmed.':(($j['verifiedScans']??0)>0?'Update applied; waiting for the second successful verification check.':'Startup/image/configuration verification is still in progress.');$lines[]='Next step: Automatic verification will continue; no action currently required.';}
   if(count($active)>1)$lines[]='Additional unresolved update jobs: '.(count($active)-1).'; details retained in the journal.';
  }elseif($i!==null&&(($i['available']??false)||($i['checkStatus']??'')!=='VERIFIED'||($i['missingScans']??0)>0)){
   // A new candidate can coexist with an earlier verified update of this app.
   $category='waiting';$reasons=[];
   if(($i['missingScans']??0)>0)$reasons[]='Waiting for complete inventory confirmation.';
   elseif(($i['checkStatus']??'')!=='VERIFIED'){
    $reasons[]=$i['checkStatus']==='PINNED_OR_UNMANAGED'?'Image is pinned/unmanaged; automatic updates are unavailable.':'Update check unavailable; scheduled retries continue.';
    if(($i['checkFailures']??0)>=3){$category='attention';$importance='warning';}
   }elseif($name==='unRAIDServer.plg'){$reasons[]='Unraid OS update is available; installation requires your decision.';$category='attention';$importance='warning';}
   else{
    $approval=($kind==='docker'?($policy['docker'][$name]??[]):($policy['plugins'][$name]??[]));
    if(($approval['allow']??false)!==true||($approval['identity']??null)!==($i['identity']??null)){$reasons[]='Update approval is required for this installed identity.';$category='attention';$importance='warning';}
    elseif(($policy['enabled']??false)!==true)$reasons[]='Automatic installation is paused.';
    if(($i['holds']['candidate']??null)===($i['candidate']??null)){
     $holds=$i['holds']['reasons']??[];
     // Keep the actionable hold; the shared next-check time explains the window.
     $specific=array_values(array_filter($holds,fn($r)=>($r['code']??'')!=='window'));
     foreach($specific?:$holds as $hold){
      $reason=preg_replace('/; evidence checked.*$/','',text($hold['reason']??'',600));
      if(($hold['code']??'')==='window')$reason='Outside the installation window.';
      elseif(($hold['code']??'')==='candidate-age')$reason='Candidate stability hold; earliest eligibility: '.when(($i['candidateSeenAt']??$now)+3600*($approval['candidateHoldHours']??$policy['limits']['candidateHoldHours']??24)).'.';
      elseif(preg_match('/^(\d+) transcoding session/',$reason,$m))$reason='Active transcoding ('.$m[1].' session'.($m[1]==='1'?'':'s').').';
      if($reason!=='')$reasons[]=$reason;
     }
     $next=$i['holds']['nextAttemptAt']??null;
    }
    if(!$reasons){
     $hours=$approval['candidateHoldHours']??$policy['limits']['candidateHoldHours']??24;$seen=$i['candidateSeenAt']??$now;
     if($now-$seen<$hours*3600)$reasons[]='Candidate stability hold: '.max(0,(int)floor(($now-$seen)/3600)).'/'.$hours.'h.';
     elseif(isset($i['decision']['reason']))$reasons[]=text($i['decision']['reason'],600);
     else $reasons[]='Queued for the next eligible installation slot.';
    }
   }
   foreach(array_unique($reasons) as $reason)$lines[]=$reason;
   if($done&&($done['verifiedAt']??0)>=$start)$lines[]='Earlier update verified at '.when($done['verifiedAt']).'; another candidate remains waiting.';
   $lines[]=$category==='attention'?'Next step: Review the stated check or OS update; scheduled checks continue.':'Next step: Automatic retry; no action currently required.';
  }elseif($done&&(($done['verifiedAt']??0)>=$start||$linkedJob)){
   $category='updated';$lines[]='Update verified at '.when($done['verifiedAt']).'.';
   foreach(updateVersionLines($done+['kind'=>$kind]) as $line)$lines[]=$line;
   if(array_filter($source,fn($e)=>($e['importance']??'normal')!=='normal'||str_starts_with($e['eventKey']??'','recovered:')))$lines[]='The earlier verification warning is resolved.';
  }elseif(isset($retired[$key])||array_filter($source,fn($e)=>str_starts_with($e['eventKey']??'','retired-update:'))){$category='inventory';$lines[]='Removed from update tracking after confirmed removal.';}
  else{
   // Unknown administrative events retain all paginated detail, not a guessed outcome.
   foreach($source as $e)$extra[]=$e;continue;
  }
  // A verified job cannot resolve an unrelated configuration/check warning.
  $unboundAlerts=array_values(array_filter($source,fn($e)=>($e['importance']??'normal')!=='normal'&&!isset($jobs[$e['jobId']??''])));
  if($unboundAlerts&&$category!=='inventory'){
   $category='attention';$importance='warning';$notices=[];
   foreach($unboundAlerts as $e)$notices[text($e['subject']??'Recorded warning',150).' — '.text($e['detail']??'',600)]=true;
   foreach(array_slice(array_keys($notices),0,4) as $notice)$lines[]='Recorded warning: '.$notice;
   if(count($notices)>4)$lines[]=(count($notices)-4).' additional warning(s) retained in the technical report.';
   $lines[]='Next step: Review these recorded warnings; a completed update does not resolve an unrelated finding.';
  }
  if($category==='attention'&&array_filter($source,fn($e)=>($e['importance']??'')==='alert'))$importance='alert';
  $groups[]=['key'=>$key,'name'=>$name,'kind'=>$kind,'category'=>$category,'lines'=>$lines,'next'=>$next,'importance'=>$importance,'ids'=>array_column($source,'id')];
 }
 foreach($extra as $e)$groups[]=['key'=>'event:'.$e['id'],'name'=>text($e['subject']??'Coordinator notice',250),'kind'=>'notice','category'=>($e['importance']??'normal')==='normal'?'other':'attention','lines'=>explode("\n",text($e['detail']??'',1000000)),'next'=>null,'importance'=>$e['importance']??'normal','ids'=>[$e['id']]];
 $rank=['attention'=>0,'verifying'=>1,'updated'=>2,'waiting'=>3,'inventory'=>4,'other'=>5];
 usort($groups,fn($a,$b)=>($rank[$a['category']]<=>$rank[$b['category']])?:strcmp($a['key'],$b['key']));
 if($mode==='daily'){echo json_encode($groups,JSON_THROW_ON_ERROR|JSON_UNESCAPED_SLASHES);exit;}
 $selected=[];$used=2000;
 foreach($groups as $g){$bytes=strlen($g['name'].implode("\n",$g['lines']))+150;if($mode!=='delivery'||$used+$bytes<=18000){$selected[]=$g;$used+=$bytes;}}
 $counts=array_fill_keys(array_keys($rank),0);$ids=[];$importance='normal';$times=[];
 foreach($selected as $g){$counts[$g['category']]++;$ids=array_merge($ids,$g['ids']);if($g['importance']==='alert')$importance='alert';elseif($g['importance']==='warning'&&$importance!=='alert')$importance='warning';if(is_numeric($g['next'])&&$g['next']>$now)$times[]=(int)$g['next'];}
 $parts=[];
 foreach(['attention'=>'need attention','verifying'=>'being verified','updated'=>'verified','waiting'=>'waiting'] as $key=>$label)if($counts[$key])$parts[]=$counts[$key].' '.($key==='attention'&&$counts[$key]===1?'needs attention':$label);
 $summary=$parts?'Updates: '.implode(', ',$parts):($counts['inventory']?'Update tracking: '.$counts['inventory'].' removed from tracking':($counts['other']?'Coordinator: '.$counts['other'].' notice'.($counts['other']===1?'':'s'):'System updates: no reportable changes'));
 $lines=['SYSTEM UPDATE REPORT — '.date('d M Y H:i',$now).' SGT',$summary];
 $titles=['attention'=>'NEEDS ATTENTION','verifying'=>'VERIFICATION IN PROGRESS','updated'=>'UPDATED SUCCESSFULLY','waiting'=>'WAITING FOR AUTOMATIC RETRY','inventory'=>'INVENTORY CHANGES','other'=>'OTHER NOTICES'];
 foreach($titles as $category=>$title){if(!$counts[$category])continue;$lines[]='';$lines[]=$title;foreach($selected as $g)if($g['category']===$category){$lines[]='- '.$g['name'].($g['kind']==='plugin'?' (plugin)':'');foreach($g['lines'] as $line)if(!in_array($line,['Next step: Automatic verification will continue; no action currently required.','Next step: Automatic retry; no action currently required.'],true))$lines[]='  '.$line;}}
 if($times){$lines[]='';$lines[]='Next scheduled reassessment: '.when(min($times)).'. Eligibility will be checked again.';}
 $lines[]='';$lines[]=$counts['attention']?'Required action: Review the needs-attention entries above. Other work continues automatically.':'Automatic follow-up: waiting updates and verification continue on schedule.';
 $remaining=count($groups)-count($selected);if($remaining)$lines[]=$remaining.' additional application/report item(s) remain queued for the next delivery.';
 echo json_encode(['groups'=>$selected,'ids'=>array_values(array_unique($ids)),'body'=>implode("\n",$lines),'summary'=>$summary,'importance'=>$importance,'remainingGroups'=>$remaining],JSON_THROW_ON_ERROR|JSON_UNESCAPED_SLASHES);
}catch(Throwable $e){fwrite(STDERR,"Update report could not be rendered; original events retained.\n");exit(1);}
UPDATE_REPORT_PHP
    rc=$?;rm -f "$input" "${owned_events:-}";return "$rc"
}
render_update_report(){ update_report_model preview | jq -er .body; }
save_update_details() {
    local temp model events
    [[ ! -L "$STATE_DIR/reports/latest-update-details.txt" ]] || return 1
    temp=$(mktemp "$TMP_DIR/update-details.XXXXXX") || return 1
    model=$(mktemp "$TMP_DIR/update-current.XXXXXX") || { rm -f "$temp";return 1; }
    events=$(mktemp "$TMP_DIR/update-events.XXXXXX") || { rm -f "$temp" "$model";return 1; }
    jq '.outbox // []' "$STATE_FILE" >"$events" && update_report_model preview "$events" >"$model" || { rm -f "$temp" "$model" "$events";return 1; }
    rm -f "$events"
    if ! { jq -r .body "$model" && printf '\nRECOVERY LOCATIONS\n' &&
        jq -r --slurpfile current "$model" '
          ($current[0].groups|map(.key)) as $keys |
          [.jobs[]|select(.item as $key|$keys|index($key))|
            select(.recoveryPath!=null and (.status|IN("INTENT","VERIFYING","ATTENTION","COMPLETED")))] |
          group_by(.item) | if length==0 then "- No recovery bundle is associated with these current outcomes." else .[] |
          sort_by(.dispatchedAt//.startedAt//0)|last|
          "- "+(.kind//"application")+"/"+.name+": "+.status+"; "+.recoveryPath end' "$STATE_FILE";
        printf '\nEarlier installer and verification transitions remain in the update journal. A later verified outcome supersedes its earlier pending status; unrelated alerts remain separate.\n';
      } >"$temp";then rm -f "$temp" "$model";return 1;fi
    rm -f "$model"
    usr_report_format_file "$temp" "$STATE_DIR/reports/latest-update-details.txt" || printf 'Report formatting unavailable; original report retained.\n' >&2
    publish "$temp" "$STATE_DIR/reports/latest-update-details.txt" || { rm -f "$temp";return 1; }
}

# SECTION: Daily outcome report
# Present verified updates and actionable waiting/failed outcomes.
daily_update_report() {
    local day clock groups group key detail
    day=$(TZ=Asia/Singapore date +%F);clock=$(TZ=Asia/Singapore date +%H:%M)
    [[ "$clock" > "$(jq -r '.reportTime // "23:15"' "$POLICY_FILE")" || "$clock" == "$(jq -r '.reportTime // "23:15"' "$POLICY_FILE")" ]] || return 0
    [[ $(jq -r '.lastDailyReportDay // ""' "$STATE_FILE") != "$day" ]] || return 0
    groups=$(update_report_model daily) || return 1
    save_update_details || return 1
    while IFS= read -r group;do
        key=$(jq -r .key <<<"$group")
        detail=$(jq -r '.name+": "+(.lines|join("\n"))' <<<"$group")
        event normal 'Daily application update status' "$detail" "daily-item:$day:$key" || return 1
        # Attach presentation identity only; original event IDs remain durable.
        mutate --arg event "daily-item:$day:$key" --arg key "$key" '.outbox|=map(if .eventKey==$event then .entityKey=$key else . end)' || return 1
    done < <(jq -c '.[]' <<<"$groups")
    mutate --arg day "$day" '.lastDailyReportDay=$day | .normalDeliveryIds=[.outbox[]|select(.importance=="normal")|.id]' || return 1
    if [[ $(jq '.outbox|length' "$STATE_FILE") == 0 ]];then log INFO 'No updates, pending outcomes or available/unverified candidates; routine notification suppressed';fi
}

flush_notifications() {
    local body count importance summary rc=0 urgent=false total eligible model selected
    jq -e 'any(.outbox[];.importance!="normal" or .deliverImmediately==true)' "$STATE_FILE" >/dev/null && urgent=true
    jq -e '.outbox|length>0' "$STATE_FILE" >/dev/null || return 0
    eligible="$TMP_DIR/notify-eligible.json";model="$TMP_DIR/notify-model.json";selected="$TMP_DIR/notify-selected.json"
    jq --argjson urgent "$urgent" '
      (.normalDeliveryIds // []) as $batch |
      [.outbox[]|. as $e|select(if $urgent then .importance!="normal" or .deliverImmediately==true else ($batch|index($e.id))!=null end)]' "$STATE_FILE" >"$eligible" || return 1
    if [[ $(jq length "$eligible") == 0 ]];then log INFO 'Routine update events retained for the daily cutoff; urgent attention bypasses batching';return 0;fi
    # Close the exact workflow as one outcome: a later verification for an
    # already-eligible job joins its earlier notices. Unrelated late events wait.
    jq --slurpfile selected "$eligible" '[.outbox[]|. as $e|select(any($selected[0][];.id==$e.id) or
      ($e.jobId!=null and any($selected[0][];.jobId!=null and .jobId==$e.jobId)))]' "$STATE_FILE" >"$TMP_DIR/notify-related.json" &&
      mv "$TMP_DIR/notify-related.json" "$eligible" || return 1
    update_report_model delivery "$eligible" >"$model" || return 1
    count=$(jq '.ids|length' "$model");((count>0)) || { log ERROR 'No whole report group fits delivery budget; original events retained';return 1; }
    jq --slurpfile report "$model" '[.[]|. as $e|select(($report[0].ids|index($e.id))!=null)]' "$eligible" >"$selected" || return 1
    total=$(jq '.outbox|length' "$STATE_FILE")
    body=$(jq -er .body "$model") || return 1
    summary=$(jq -er .summary "$model") || return 1
    importance=$(jq -er .importance "$model") || return 1
    save_update_details || return 1
    USR_REPORT_FILE="$STATE_DIR/reports/latest-update-details.txt" usr_ops_notify timeout 30 "$NOTIFY_BIN" -i "$importance" -s 'System Update Coordinator' -d "$summary" -m "$body" || rc=$?
    if ((rc==0));then mutate --slurpfile sent "$selected" --argjson now "$(date +%s)" '
      reduce $sent[0][] as $e (.;.delivered[$e.id]=$now) |
      .outbox=([.outbox[]|. as $e|select(all($sent[0][];.id!=$e.id))]) |
      .normalDeliveryIds=([(.normalDeliveryIds // [])[] | . as $id | select(all($sent[0][];.id!=$id))]) |
      .delivered |= with_entries(select(.value>=$now-30*86400))' || return 1;fi
    if ((rc==0));then log INFO "Grouped notification accepted; acknowledged $count source event(s); $((total-count)) retained";else log ERROR "Notification delivery failed; all $total source event(s) retained for retry";fi
    return "$rc"
}

finish() {
    local rc=$? temp
    trap - EXIT INT TERM HUP
    # Never remove a live/uncertain native mutation's maintenance protection.
    if [[ -n "$LEASE_FILE" && "$INSTALL_ACTIVE" != true ]];then
      # Durable INTENT/VERIFYING/ATTENTION also suppress watchdog recovery;
      # the temporary lease itself can expire independently of this process.
      rm -f -- "$LEASE_FILE"
    fi
    [[ -z "${MAINT_FD:-}" ]] || exec {MAINT_FD}>&-
    release_operation_locks
    [[ "$REQUEST_KEEP" == true ]] || clear_update_request || true
    ((rc==0)) || RESULT=FAILED
    if ((rc!=0)) && [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]] && state_valid "$STATE_FILE";then
      event alert 'Coordinator stopped before completion' "${SUMMARY:-Coordinator operation failed}. Durable intents and recovery evidence were retained. No uncertain installer action will be replayed; next scheduled run reconciles actual state." coordinator-execution-failed || true
      flush_notifications || true
    fi
    if [[ -n "$TMP_DIR" && -d "$STATE_DIR" ]];then
      temp="$TMP_DIR/receipt.json"
      jq -n --arg status "$RESULT" --arg summary "${SUMMARY:-Update policy, evidence and pending work evaluated}" --arg version "$SCRIPT_VERSION" --arg run "$RUN_ID" --argjson epoch "$(date +%s)" --argjson started "$START_EPOCH" --arg mode "${MODE:-automatic}" --argjson automatic "$(jq -r '.lastAutomaticRunAt // 0' "$STATE_FILE" 2>/dev/null || printf 0)" \
       '{mode:$mode,lastAutomaticRunAt:$automatic,schema:1,name:"system_update_coordinator",status:$status,summary:$summary,scriptVersion:$version,runId:$run,epoch:$epoch,durationSeconds:($epoch-$started)}' >"$temp" && publish "$temp" "$STATUS_DIR/system_update_coordinator.json" || true
      if [[ "${QUIET_FINISH:-false}" == true ]];then
        usr_ops_append_log "$LOG_FILE" "$(usr_ops_log_line INFO policy 'Saved update policy/status inspected; no installer started')" || true
      else log INFO "Completed run; version=$SCRIPT_VERSION; status=$RESULT; ${SUMMARY:-pending work retained for its next eligible window}" || true;fi
      rm -rf -- "$TMP_DIR"
    fi
    exit "$rc"
}

usage() {
 cat <<'HELP'
Usage: /bin/bash /boot/config/plugins/user.scripts/scripts/system_update_coordinator/script [COMMAND]
No command: automatic policy evaluation, bounded checks, approved installation in
the configured Singapore windows, reconciliation and grouped reporting. Schedule: */15 * * * *.
--status                       Saved policy and update status; no registry/install.
--check-only [--refresh]       Refresh due/all bounded evidence; no installation.
--reconcile-only               Recheck existing update jobs and deliver eligible outcomes;
                               no installer, registry refresh or recovery pruning.
--candidates                   Show verified/held available update candidates and next attempts.
--allow docker NAME             Approve exact installed image repository/channel.
--allow plugin NAME.plg         Approve exact installed plugin source (OS excluded).
--allow-installed              Approve current installed identities; OS stays manual.
--report-preview               Preview grouped current app outcomes; no installation/email.
--deny docker|plugin NAME       Disable approval; retain reporting.
--pause / --resume              Pause/resume all new installations; checks continue.
--window HH:MM HH:MM            Set primary same-day Singapore window.
--add-window HH:MM HH:MM        Add a non-overlapping window (maximum four).
--remove-window HH:MM HH:MM     Remove a window; at least one must remain.
--report-time HH:MM             Set the daily grouped report time (default 23:15).
--hold docker|plugin NAME H     Override one installed identity hold (1-168 hours).
--archive-limit GIB             Bound previous-image size/archive (1-8 GiB; default 4).
--limits DOCKER PLUGINS HOLD_H  Set independent daily caps (1-12 Docker, 0-4 plugins) and
                               candidate hold (1-168 hours); one update/run stays fixed.
--retry-unapplied JOB_ID        Approve one guarded retry only when the old image,
                               container/settings and running state remain verified unchanged.
                               Timeouts require two unchanged idle/readiness observations
                               at least 60 seconds apart in normal checks/--reconcile-only.
                               Retried jobs cannot request another retry; no installer runs
                               from this command. Normal maintenance windows/quotas apply.
--resolve JOB_ID NOTE           Close a reviewed failed/uncertain job without
                               claiming success; no installer/recovery is executed.
--help / --version              No network checks or installation.
Removing an app/plugin needs no command: two complete inventories retire its entry.
New/reinstalled identities default to reporting only and can be approved with CLI.
No command changes Docker startup/template/application settings or image channels.
The two default windows are 13:15-15:30 and 21:15-23:00 Singapore.
The daily report defaults to 23:15 so both windows are included in one email.
Native schedules and relevant User Scripts jobs are checked before preparation
and dispatch; updates defer if the bounded restart cannot fit. Protected job
schedules, Docker startup and app configuration are never changed.
Two observed missed windows raise priority and a grouped warning; no guard is
overridden and no active job is killed to force an update.
Active conflicting scripts finish normally; updater waits up to 90 seconds, then
retries on its existing schedule. Expiring 20-minute requests let new conflicting
work yield, avoiding repeated collisions. Unrelated Docker apps remain eligible.
Plex direct play/direct stream permits updates (brief playback interruption is
possible); transcoding, database repair and backups still defer installation.
Approval enables native updates within the existing configured channel. The age
hold defaults to 6h for Docker, 1h for nightly/develop/unstable and 24h for plugins.
All holds measure this coordinator's observation, not registry publication.
Backup freshness follows the current appdata/boot User Scripts cron, allowing
one delayed run and 12 hours for completion. Invalid schedules defer updates.
Mover, non-correcting parity checks and unrelated remote copies are advisory.
All observed holds and the next reassessment time appear in the grouped report.
Unknown major OS/interface: installation stops. No OS install/reboot or automatic
DB rollback is provided. Old image/config evidence does not guarantee DB rollback.
HELP
}

# SECTION: Run orchestration
# Discover inventory, reconcile prior installers and admit eligible native updates.
main() {
    case "${1:-}" in --help|-h) usage;return 0;;--version) printf 'system_update_coordinator.sh %s\n' "$SCRIPT_VERSION";return 0;;esac
    MODE="${1:-automatic}"
    START_EPOCH=$(date +%s)
    local cadence interval
    cadence=$(usr_scripts_schedule_evidence system_update_coordinator) || cadence='{}'
    interval=$(jq -r '.intervalSeconds//0' <<<"$cadence")
    if [[ "$interval" =~ ^[1-9][0-9]*$ ]] && ((interval>120 && interval-60<MAX_RUNTIME_SECONDS));then MAX_RUNTIME_SECONDS=$((interval-60));fi
    MAX_CHECKS_PER_RUN=$(sd_pressure_workers "$MAX_CHECKS_PER_RUN");RUN_ID="$(date +%Y%m%d_%H%M%S)_$$"
    for cmd in jq php docker flock timeout gzip tar sha256sum sync stat find df mountpoint;do command -v "$cmd" >/dev/null || { printf 'Required command unavailable: %s\n' "$cmd" >&2;return 1; };done
    exec {UPDATE_FD}>"$LOCK_FILE";flock -n "$UPDATE_FD" || { printf 'Update coordinator already active; invocation deferred.\n';return 0; }
    if ! initialize;then
      local marker="/run/system-update-coordinator-startup-$(date +%F)"
      if [[ "$MODE" == automatic && ! -e "$marker" && -x "$NOTIFY_BIN" ]];then
        usr_ops_notify timeout 30 "$NOTIFY_BIN" -i alert -s 'System Update Coordinator' -d 'Coordinator startup failed; automatic updates stopped' -m 'State, policy, storage or native inventory could not be validated. Existing files were preserved and no installer was started. Review the operational console and restore valid coordinator state before resuming.' && : >"$marker" || true
      fi
      return 1
    fi
    prune_update_requests
    trap finish EXIT
    trap 'SUMMARY="Update coordinator interrupted; durable intent retained";exit 143' INT TERM HUP
    case "${1:-}" in
      --reconcile-only) [[ $# == 1 ]] || return 2;reconcile_jobs || return 1
        if jq -e 'any(.jobs[];.status=="ATTENTION" or .status=="INTENT")' "$STATE_FILE" >/dev/null;then RESULT=ATTENTION;fi
        SUMMARY='Existing update outcomes reconciled from native image/configuration/readiness evidence; no installation or recovery pruning'
        flush_notifications;return $?;;
      --candidates) QUIET_FINISH=true;jq '[.items|to_entries[]|select(.value.available==true)|{kind:.value.kind,name:.value.name,status:"CANDIDATE",candidate:.value.candidate,verified:(.value.checkStatus=="VERIFIED"),firstObservedAt:.value.candidateSeenAt,checkedAt:.value.checkedAt,scheduling:.value.scheduling,nextAttemptAt:.value.holds.nextAttemptAt,holds:(.value.holds.reasons // []),readiness:.value.readinessAssessment}]' "$STATE_FILE";return $?;;
      --status) QUIET_FINISH=true;jq -n --slurpfile p "$POLICY_FILE" --slurpfile s "$STATE_FILE" '{policy:$p[0],items:$s[0].items,jobs:$s[0].jobs,pendingNotifications:($s[0].outbox|length)}';return 0;;
      --pause|--resume) local enabled=false;[[ "$1" != --resume ]] || enabled=true;policy_update --argjson enabled "$enabled" '.enabled=$enabled';return $?;;
      --limits) [[ $# == 4 && "$2" =~ ^([1-9]|1[0-2])$ && "$3" =~ ^[0-4]$ && "$4" =~ ^[0-9]+$ ]] && ((10#$4>=1 && 10#$4<=168)) || return 2;policy_update --argjson docker "$2" --argjson plugins "$3" --argjson hold "$((10#$4))" '.limits += {dailyDocker:$docker,dailyPlugins:$plugins,dailyTotal:($docker+$plugins),candidateHoldHours:$hold}';return $?;;
      --hold)
        [[ $# == 4 && ( "$2" == docker || "$2" == plugin ) && "$4" =~ ^[0-9]+$ ]] && valid_name "$3" && ((10#$4>=1 && 10#$4<=168)) || return 2
        jq -e --arg kind "$2" --arg name "$3" '((if $kind=="docker" then .docker[$name] else .plugins[$name] end).identity|type)=="string"' "$POLICY_FILE" >/dev/null || return 2
        policy_update --arg kind "$2" --arg name "$3" --argjson hours "$((10#$4))" 'if $kind=="docker" then .docker[$name].candidateHoldHours=$hours else .plugins[$name].candidateHoldHours=$hours end';return $?;;
      --archive-limit) [[ $# == 2 && "$2" =~ ^[1-8]$ ]] || return 2;policy_update --argjson bytes "$((10#$2*1073741824))" '.limits.imageMaxBytes=$bytes';return $?;;
      --report-time) [[ $# == 2 && "$2" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || return 2;policy_update --arg time "$2" '.reportTime=$time';return $?;;
      --window) [[ $# == 3 && "$2" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ && "$3" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ && "$2" < "$3" ]] || return 2;policy_update --arg start "$2" --arg end "$3" '.window={start:$start,end:$end} | if .windows!=null then .windows[0]=.window | .windows|=sort_by(.start) | .window=.windows[0] else . end';return $?;;
      --add-window|--remove-window)
        [[ $# == 3 && "$2" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ && "$3" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ && "$2" < "$3" ]] || return 2
        if [[ "$1" == --add-window ]];then
          policy_update --arg start "$2" --arg end "$3" '.windows=((.windows // [.window])+[{start:$start,end:$end}]|unique|sort_by(.start)) | .window=.windows[0]'
        else policy_update --arg start "$2" --arg end "$3" '.windows=((.windows // [.window])|map(select(.start!=$start or .end!=$end))) | .window=.windows[0]';fi;return $?;;
      --retry-unapplied) [[ $# == 2 ]] || return 2;request_unapplied_retry "$2";return $?;;
      --resolve) [[ $# == 3 && -n "$3" && ${#3} -le 2000 ]] || return 2;jq -e --arg id "$2" '.jobs[$id]!=null and (.jobs[$id].status|IN("ATTENTION","VERIFYING","INTENT"))' "$STATE_FILE" >/dev/null || return 2;job_update "$2" '.jobs[$id].status="CLOSED_BY_OPERATOR" | .jobs[$id].resolutionNote=$note | .jobs[$id].closedAt=$now' --arg note "$3" --argjson now "$(date +%s)";return $?;;
      --report-preview) QUIET_FINISH=true;render_update_report;return $?;;
      --allow-installed)
        [[ $# == 1 ]] || return 2;collect_inventory || return 1
        policy_update --slurpfile inv "$TMP_DIR/inventory.json" --argjson now "$(date +%s)" "$APPROVAL_JQ"'
          . as $old |
          .docker=($inv[0].docker|with_entries(.key as $name|.value=approval(($old.docker[$name] // {});.value.repository;(.value.repository|length>0);"docker";$now))) |
          .plugins=($inv[0].plugins|with_entries(.key as $name|.value=approval(($old.plugins[$name] // {});.value.installed.url;(.key!="unRAIDServer.plg" and (.value.installed.url|startswith("https://")));"plugin";$now)))';return $?;;
      --allow|--deny)
        [[ $# == 3 && ( "$2" == docker || "$2" == plugin ) ]] && valid_name "$3" || return 2
        [[ "$3" != unRAIDServer.plg ]] || return 2
        if [[ "$1" == --deny ]];then
          policy_update --arg kind "$2" --arg name "$3" 'if $kind=="docker" then .docker[$name]=((.docker[$name] // {identity:""})+{allow:false}) else .plugins[$name]=((.plugins[$name] // {identity:""})+{allow:false}) end';return $?
        fi
        collect_inventory || return 1
        local identity allow=false;[[ "$1" != --allow ]] || allow=true
        if [[ "$2" == docker ]];then identity=$(jq -er --arg name "$3" '.docker[$name].repository|select(length>0)' "$TMP_DIR/inventory.json") || return 2
        else identity=$(jq -er --arg name "$3" '.plugins[$name].installed.url|select(startswith("https://"))' "$TMP_DIR/inventory.json") || return 2;fi
        policy_update --arg kind "$2" --arg name "$3" --arg identity "$identity" --argjson allow "$allow" --argjson now "$(date +%s)" \
          "$APPROVAL_JQ"'if $kind=="docker" then .docker[$name]=approval((.docker[$name] // {});$identity;$allow;$kind;$now) else .plugins[$name]=approval((.plugins[$name] // {});$identity;$allow;$kind;$now) end';return $?;;
      ''|--check-only)
        [[ $# -le 2 && ( $# -lt 2 || "$2" == --refresh ) ]] || return 2
        if [[ "${2:-}" == --refresh ]];then CHECK_INTERVAL_SECONDS=0;MAX_CHECKS_PER_RUN=32;fi;;
      *) return 2;;
    esac
    reconcile_script_schedules || { SUMMARY="Schedule reconciliation deferred: ${SUMMARY:-inventory unverified}";return 1; }
    verify_live_schedule_timing || { RESULT=ATTENTION;SUMMARY="Live cron verification unavailable; installation prohibited";return 1; }
    collect_inventory || { SUMMARY='Inventory unavailable/incomplete; no retirement or installation';return 1; }
    report_retired_updates || return 1
    check_updates || return 1
    recover_preparation || return 1
    track_update_windows || return 1
    reconcile_jobs || { RESULT=ATTENTION;SUMMARY='Pending update reconciliation incomplete; native actions not replayed'; }
    if [[ "${1:-}" != --check-only ]] && jq -e '.scheduleVerification.valid==true' "$STATE_FILE" >/dev/null;then install_one || return 1;fi
    if jq -e 'any(.jobs[];.status=="ATTENTION" or .status=="INTENT")' "$STATE_FILE" >/dev/null;then RESULT=ATTENTION;fi
    clean_recovery_sets || log WARNING 'Recovery-set retention deferred; existing evidence retained'
    collect_update_holds || log WARNING 'Update hold assessment incomplete; existing observations retained'
    warn_starved_updates || return 1
    log_update_queue_changes || return 1
    SUMMARY=$(update_queue_summary) || return 1
    daily_update_report || return 1
    flush_notifications || { RESULT=ATTENTION;SUMMARY='Notification delivery failed; report retained for retry'; }
    mutate --arg mode "$MODE" --argjson now "$(date +%s)" '.lastCompletedAt=$now | (if $mode=="automatic" then .lastAutomaticRunAt=$now else . end) | .jobs |= with_entries(select(.value.status=="INTENT" or .value.status=="VERIFYING" or .value.status=="ATTENTION" or (.value.startedAt // 0)>=$now-90*86400 or ((.value.recoveryPath // "")!="" and (.value.recoveryPrunedAt // 0)==0)))'
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]];then main "$@";fi

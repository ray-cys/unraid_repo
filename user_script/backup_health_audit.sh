#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="1.28.5"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'backup_health_audit.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Check that scheduled protection and its recorded evidence remain current.
# WORKFLOW: Read producer evidence and native schedules; allow bounded measured completion time;
#   report actionable gaps and overdue work.
# SAFETY LIMITS: Evidence inspection does not create backups, wake ISS, scan media or prove
#   every archive payload is restorable.
# COORDINATION: Consume producer receipts and dynamic schedules; publish the common overdue-work
#   view and audit findings.
# LOGGING: logs/current.log plus compressed logs/archive/; latest five runs total.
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
ae_explain_work() {
    local file="$1" name="${2:-}" now
    [[ -f "$file" && ! -L "$file" ]] || { printf 'No saved work evidence; await the owning scheduled run.\n' >&2;return 1; }
    now=$(date +%s)
    jq --arg name "$name" --argjson now "$now" '
      select(.schema==1)|{observedAt,readOnly:true,work:[.work[]?|select($name=="" or .name==$name)|
        {name,executionStatus,producerStatus,proofScope,lastUsefulProgressAt,proofFacets,pending,blocker,
         missedEligibleOpportunities,nextEligibleAttempt,nextStep,sourceUnverified,
         evidenceAgeSeconds:($now-(.lastExecutionCompletedAt // 0))}]}' "$file"
}

ae_explain_download() {
    local file="$1" id="$2"
    [[ "$id" =~ ^[A-Za-z0-9_-]{1,100}$ && -f "$file" && ! -L "$file" ]] || return 1
    jq --arg id "$id" 'select(.version==1 or .schema==1)|{schema:1,readOnly:true,
      actions:[.actions[]?|select((.downloadId|ascii_downcase)==($id|ascii_downcase))|
        {app,downloadId,targetId,parentId,mode,status,workflow,startedAt,handoff,
         cleanup:(.cleanup|{status,reason,at}),replacementState,
         nextStep:(if .workflow=="resolved" then "Verified handoff completed; no action needed"
           elif .workflow=="cleanup_blocked" then "Cleanup retains payload until exact proof and native guards pass; review the stated blocker"
           else "Owning scripts retry on existing eligible runs; an accepted request is not completion" end)}]}' "$file"
}
# END AUTOMATION EVIDENCE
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
# BEGIN PER-RUN LOGGING
# Shared per-run operational logging. Caller acquires its normal script lock first.
# current.log is the latest run; archive/ contains up to RUN_LOG_KEEP-1 prior runs.
RUN_LOG_KEEP="${RUN_LOG_KEEP:-5}"
RUN_LOG_MAX_BYTES="${RUN_LOG_MAX_BYTES:-2097152}"

usr_run_log_bound() {
    local file="$1" max="${2:-2097152}" size temp
    [[ "$max" =~ ^[1-9][0-9]*$ ]] && ((max>=4096)) || return 1
    [[ -f "$file" && ! -L "$file" && $(stat -c %h "$file") == 1 ]] || return 1
    size=$(stat -c %s "$file") || return 1
    ((size<=max)) && return 0
    temp=$(mktemp "${file%/*}/.run-log-tail.XXXXXX") || return 1
    { printf '[Earlier output omitted by the per-run size safeguard]\n'; tail -c "$((max-128))" -- "$file"; } >"$temp" || { rm -f -- "$temp";return 1; }
    # Keep the inode: an existing tee/append descriptor must not become detached.
    cat "$temp" >"$file";local rc=$?;rm -f -- "$temp";return "$rc"
}

usr_run_log_prune() {
    local logs="$1" keep="${RUN_LOG_KEEP:-5}" retain file
    local -a entries=()
    [[ "$keep" =~ ^[1-9][0-9]*$ && -d "$logs/archive" && ! -L "$logs/archive" ]] || return 1
    retain=$keep;[[ ! -f "$logs/current.log" ]] || retain=$((keep-1))
    mapfile -t entries < <(find "$logs/archive" -maxdepth 1 -type f -name 'run-*.log.gz' -printf '%T@\t%f\n' | sort -nr | cut -f2-)
    local i
    for ((i=retain;i<${#entries[@]};i++));do
        file=${entries[$i]}
        [[ "$file" =~ ^run-[0-9]{8}_[0-9]{6}_[0-9]+_[0-9]+\.log\.gz$ && ! -L "$logs/archive/$file" ]] || return 1
        rm -f -- "$logs/archive/$file" || return 1
    done
}

usr_run_log_begin() (
    # A short lock protects publication only. No inherited lock can strand workers.
    local root="$1" logs="$1/logs" fd id old='' pid='' stamp='' boot='' current_boot current_stamp temp archive permissions mask
    [[ "$RUN_LOG_KEEP" =~ ^[1-9][0-9]*$ && "$RUN_LOG_MAX_BYTES" =~ ^[1-9][0-9]*$ ]] && ((RUN_LOG_MAX_BYTES>=4096)) || return 1
    [[ -d "$root" && ! -L "$root" && ! -L "$logs" ]] || return 1
    mkdir -p -- "$logs" || return 1
    for temp in "$logs/archive" "$logs/current.log" "$logs/.current-run" "$logs/.run-log.lock";do [[ ! -L "$temp" ]] || return 1;done
    mkdir -p -- "$logs/archive" || return 1
    exec {fd}>"$logs/.run-log.lock" || return 1
    flock -w 5 "$fd" || return 75
    current_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || current_boot=unavailable
    if [[ -f "$logs/.current-run" ]];then
        IFS='|' read -r old pid stamp boot <"$logs/.current-run" || return 1
        [[ "$old" =~ ^[0-9]{8}_[0-9]{6}_[0-9]+_[0-9]+$ && "$pid" =~ ^[0-9]+$ && "$stamp" =~ ^[0-9]+$ && "$boot" =~ ^[a-zA-Z0-9-]+$ ]] || return 1
        if [[ "$boot" == "$current_boot" ]] && kill -0 "$pid" 2>/dev/null;then
            current_stamp=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}') || current_stamp=0
            [[ -n "$current_stamp" ]] || current_stamp=0
            # Parent Bash owns this call; the helper itself is a short subshell.
            if [[ "$stamp" == "$current_stamp" ]];then
                [[ "$pid" == "${USR_RUN_LOG_OWNER:-}" ]] && return 0
                printf 'Run log is owned by an active invocation; no archive/truncation performed.\n' >&2;return 75
            fi
        fi
    fi
    mask=$(umask);permissions=$(printf '%o' "$((0666 & ~(8#$mask)))")
    if [[ -f "$logs/current.log" ]];then
        permissions=$(stat -c %a "$logs/current.log") || return 1
        [[ $(stat -c %h "$logs/current.log") == 1 ]] || return 1
        [[ -n "$old" ]] || old="$(date '+%Y%m%d_%H%M%S')_0_$RANDOM"
        archive="$logs/archive/run-$old.log.gz"
        if [[ -e "$archive" ]];then
            [[ -f "$archive" && ! -L "$archive" ]] && gzip -t -- "$archive" || return 1
            [[ $(gzip -dc -- "$archive" | sha256sum) == $(sha256sum <"$logs/current.log") ]] || return 1
        else
            temp=$(mktemp "$logs/archive/.run-log.XXXXXX") || return 1
            gzip -n -1 -c -- "$logs/current.log" >"$temp" && gzip -t -- "$temp" || { rm -f -- "$temp";return 1; }
            chmod "$permissions" "$temp" && mv -T -- "$temp" "$archive" || { rm -f -- "$temp";return 1; }
        fi
    fi
    pid="${USR_RUN_LOG_OWNER:?Caller process identity missing}"
    stamp=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}') || stamp=0
    [[ -n "$stamp" ]] || stamp=0
    id="$(date '+%Y%m%d_%H%M%S')_${pid}_$RANDOM"
    temp=$(mktemp "$logs/.run-log-meta.XXXXXX") || return 1
    printf '%s|%s|%s|%s\n' "$id" "$pid" "$stamp" "$current_boot" >"$temp" && chmod 600 "$temp" && mv -T -- "$temp" "$logs/.current-run" || { rm -f -- "$temp";return 1; }
    temp=$(mktemp "$logs/.run-log-current.XXXXXX") || return 1
    chmod "$permissions" "$temp" && mv -T -- "$temp" "$logs/current.log" || { rm -f -- "$temp";return 1; }
    usr_run_log_prune "$logs"
)

usr_run_log_start() {
    # Export only to the helper subshell, not to application workers.
    USR_RUN_LOG_OWNER="${BASHPID:-$$}" usr_run_log_begin "$1" || return $?
    USR_RUN_LOG_STARTED=true
}
# END PER-RUN LOGGING
# Execution audit: consistent receipt snapshots and bounded completion read-back
# avoid false interruption alerts when a worker exits during the audit.
# shellcheck disable=SC2034
clearLog=true
arrayStarted=true
# Backup freshness, delivery and runtime-compatibility audit.
# Schedule: 20 * * * *. Reads local receipts/manifests only: no WOL, remote
# connection, media hashing, container actions or cleanup. Warning emails cover
# new/changed findings and 24-hour reminders. Zero-finding outcomes stay silent.
# CLI: bash script [--help|--version]. No CLI modifies backup or application data.
# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="backup_health_audit"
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
    usr_ops_delivery_record "$delivery_rc" "$importance" "$summary" "$message" "${args[@]}" || printf 'Notification delivery evidence could not be queued; producer failure remains active.\n' >&2
    return "$delivery_rc"
}

usr_ops_delivery_record() (
    local rc="$1" importance="$2" summary="$3" message="$4" subject='' i key root fd tmp
    shift 4
    case "${OPS_SCRIPT_ID:-}" in backup_boot_disk|backup_cache_appdata|backup_media_remote|backup_vault_remote|backup_restore_drill|media_plex_dbrepair) ;; *) return 0;; esac
    local -a original=("$@")
    local native_delivery=false arg export_fd ram="${USR_OPS_DELIVERY_RAM_ROOT:-/run/user-script-notification-outbox}"
    for arg in "${original[@]}";do [[ "$arg" != /usr/local/emhttp/webGui/scripts/notify ]] || native_delivery=true;done
    [[ "$native_delivery" == true || -n "${USR_OPS_DELIVERY_ROOT:-}" ]] || return 0
    for ((i=0;i<${#original[@]};i++));do [[ "${original[$i]}" != -s ]] || subject="${original[$((i+1))]:-}";done
    root="${USR_OPS_DELIVERY_ROOT:-/mnt/vault/cloud/logs/script/user_scripts_status/notification-outbox}"
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}"
    if ! mountpoint -q "${USR_OPS_VAULT_MOUNT:-/mnt/vault}" || ! flock -s -n "$export_fd";then root="$ram";fi
    [[ ! -L "$root" && $(realpath -m "$root") == "$root" ]] || return 1
    mkdir -p "$root" || return 1;chmod 700 "$root" || return 1
    exec {fd}>"${USR_OPS_DELIVERY_LOCK:-/run/user-script-delivery.lock}";flock -w 3 "$fd" || return 1
    key=$(printf '%s\0' "$OPS_SCRIPT_ID" "$importance" "$subject" "$summary" "$message"|sha256sum|cut -d ' ' -f1)
    if ((rc==0));then
        if [[ "$OPS_SCRIPT_ID" == backup_vault_remote && -n "${USR_OPS_DELIVERY_CONTEXT:-}" ]];then
            mkdir -p "$root/.delivery-receipts" || return 1
            tmp=$(mktemp "$root/.delivery-receipts/.accepted.XXXXXX") || return 1
            jq -n --arg context "$USR_OPS_DELIVERY_CONTEXT" --argjson at "$(date +%s)" '{schema:1,context:$context,acceptedAt:$at}' >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$root/.delivery-receipts/backup_vault_remote.json" || return 1
        fi
        rm -f -- "$root/$OPS_SCRIPT_ID.$key.json" "$ram/$OPS_SCRIPT_ID.$key.json";return
    fi
    (( $(find "$root" -maxdepth 1 -type f -name '*.json'|wc -l)<100 )) || [[ -f "$root/$OPS_SCRIPT_ID.$key.json" ]] || return 1
    tmp=$(mktemp "$root/.delivery.XXXXXX") || return 1
    trap 'rm -f -- "$tmp"' EXIT
    jq -n --arg context "${USR_OPS_DELIVERY_CONTEXT:-}" --arg id "$key" --arg script "$OPS_SCRIPT_ID" --arg importance "$importance" --arg subject "$subject" --arg summary "$summary" --arg message "$message" --argjson at "$(date +%s)" \
      '{schema:1,context:$context,id:$id,script:$script,importance:$importance,subject:$subject,summary:$summary,message:$message,queuedAt:$at}' >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$root/$OPS_SCRIPT_ID.$key.json"
)

usr_ops_vault_delivery_seen() {
    local context="$1" cutoff="${2:-0}" root file
    [[ -n "$context" ]] || return 1
    for root in "${USR_OPS_DELIVERY_ROOT:-/mnt/vault/cloud/logs/script/user_scripts_status/notification-outbox}" "${USR_OPS_DELIVERY_RAM_ROOT:-/run/user-script-notification-outbox}";do
        file="$root/.delivery-receipts/backup_vault_remote.json"
        [[ -f "$file" && ! -L "$file" ]] || continue
        jq -e --arg context "$context" --argjson cutoff "$cutoff" --argjson now "$(date +%s)" '.schema==1 and .context==$context and .acceptedAt>=$cutoff and .acceptedAt<=$now+300' "$file" >/dev/null 2>&1 && return 0
    done
    return 1
}

usr_ops_retry_deliveries() {
    local root="${USR_OPS_DELIVERY_ROOT:-/mnt/vault/cloud/logs/script/user_scripts_status/notification-outbox}" file count=0 subject summary message importance owner old_owner="${OPS_SCRIPT_ID:-}" rc=0
    local ram="${USR_OPS_DELIVERY_RAM_ROOT:-/run/user-script-notification-outbox}" digest old_context="${USR_OPS_DELIVERY_CONTEXT:-}" context
    [[ ! -L "$root" && ! -L "$ram" ]] || return 1
    [[ -d "$root" || -d "$ram" ]] || return 0
    while IFS= read -r -d '' file;do
        ((count<3)) || break
        jq -e '(.schema==1) and (.script|test("^(backup_(boot_disk|cache_appdata|media_remote|vault_remote|restore_drill)|media_plex_dbrepair)$")) and (.importance|IN("normal","warning","alert")) and all(.subject,.summary,.message;type=="string")' "$file" >/dev/null 2>&1 || continue
        owner=$(jq -r .script "$file");subject=$(jq -r .subject "$file");summary=$(jq -r .summary "$file");message=$(jq -r .message "$file");importance=$(jq -r .importance "$file")
        context=$(jq -r '.context // ""' "$file")
        if [[ "$owner" == backup_vault_remote ]] && usr_ops_vault_delivery_seen "$context" "$(jq -r .queuedAt "$file")";then rm -f -- "$file";continue;fi
        USR_OPS_DELIVERY_CONTEXT="$context"
        digest=$(sha256sum "$file"|cut -d ' ' -f1)
        OPS_SCRIPT_ID="$owner";count=$((count+1))
        if usr_ops_notify "${NOTIFY_BIN:-/usr/local/emhttp/webGui/scripts/notify}" -i "$importance" -s "$subject" -d "$summary" -m "$message";then
            if [[ -f "$file" && $(sha256sum "$file"|cut -d ' ' -f1) == "$digest" ]];then rm -f -- "$file";fi
        else rc=1;fi
        OPS_SCRIPT_ID="$old_owner";USR_OPS_DELIVERY_CONTEXT="$old_context"
    done < <(find "$root" "$ram" -maxdepth 1 -type f -name '*.json' -print0 2>/dev/null|sort -zu)
    return "$rc"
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
STATUS_DIR="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}"
STATE_DIR="${STATE_DIR:-/mnt/vault/cloud/logs/script/backup_health_audit}"
APPDATA_ROOT="${APPDATA_ROOT:-}"
FLASH_ROOT="${FLASH_ROOT:-}"
REMOTE_LOG_ROOT="${REMOTE_LOG_ROOT:-/mnt/vault/cloud/logs/script/backup_media_remote}"
UNRAID_VERSION_FILE="${UNRAID_VERSION_FILE:-/etc/unraid-version}"
DISK_HEALTH_RECEIPT="${DISK_HEALTH_RECEIPT:-/mnt/vault/cloud/logs/script/host_health_monitor/receipts/monitor_receipt.json}"
DISK_HEALTH_MAX_AGE_SECONDS=$((30*3600))
NOTIFY_BIN="${NOTIFY_BIN:-/usr/local/emhttp/webGui/scripts/notify}"
APPDATA_MAX_AGE_SECONDS=$((80*3600))
FLASH_MAX_AGE_SECONDS=$((80*3600))
MIRROR_MAX_AGE_SECONDS=$((8*86400))
DRILL_MAX_AGE_SECONDS=$((8*86400))
ISS_PENDING_MAX_AGE_SECONDS=$((6*3600))
REMINDER_SECONDS=86400
LOG_MAX_BYTES=262144
NOW=$(date +%s)
FINDINGS=()
ACTIONS=()
BACKUP_EVIDENCE=()
RUNTIME_SAFE=true
PLATFORM_VERSION=unknown

# SECTION: Audit findings and reporting
# Record actionable evidence without changing protected data.
finding() { FINDINGS+=("$*"); }
audit_log() { local line;line=$(usr_ops_log_line INFO audit "$*");printf '%s\n' "$line";[[ "${USR_RUN_LOG_STARTED:-false}" == true ]] || return 0;printf '%s\n' "$line" >>"$STATE_DIR/logs/current.log";usr_run_log_bound "$STATE_DIR/logs/current.log" "$LOG_MAX_BYTES"; }
# Structured evidence drives presentation; native filenames stay in saved detail.
audit_record_evidence() {
    local key="$1" label="$2" at="$3" result="$4" reference="${5:-}" row
    [[ "$at" =~ ^[0-9]+$ ]] || at=0
    row=$(jq -nc --arg key "$key" --arg label "$label" --argjson at "$at" --arg result "$result" --arg reference "$reference" '{key:$key,label:$label,at:$at,result:$result,reference:$reference}') || return 1
    BACKUP_EVIDENCE+=("$row")
}

audit_concise_attention() {
    local status="$1" findings="$2" evidence="$3" notes="$4"
    jq -nr --arg status "$status" --rawfile findings "$findings" --slurpfile evidence "$evidence" --rawfile notes "$notes" '
      ($findings|split("\n")|map(select(length>0))) as $f |
      "BACKUP HEALTH AUDIT — "+$status+"\n"+($f|length|tostring)+" finding(s) need attention.\n\nWhat needs attention\n"+
      ($f|map("- "+.)|join("\n"))+"\n\nAction taken: Backup records, freshness and protection evidence checked.\n"+
      "Next step: Review the affected backup/check above; scheduled audits reassess automatically.\n\n"+
      "Coverage: "+($evidence|length|tostring)+" evidence record(s) checked; archive payload verification remains with producers and restore drills.\n"+
      "Evidence groups: "+($evidence|map(.label)|unique|join(", "))+".\n"+
      ([$notes|split("\n")[]|select(test("notification|delivery|reconcil";"i"))]|unique|.[0:2]|map("Operational update: "+.[0:300])|join("\n"))+"\n"+
      (if any($f[];test("overdue|backlog";"i")) then "Work backlog details: overdue-work.txt (alongside the full audit report).\n" else "" end)'
}

audit_render_report() {
    local status="$1" findings evidence notes output rc=0
    findings=$(mktemp "$STATE_DIR/.finding-text.XXXXXX") || return 1
    evidence=$(mktemp "$STATE_DIR/.evidence.XXXXXX") || { rm -f "$findings";return 1; }
    notes=$(mktemp "$STATE_DIR/.notes.XXXXXX") || { rm -f "$findings" "$evidence";return 1; }
    output=$(mktemp "$STATE_DIR/.report.XXXXXX") || { rm -f "$findings" "$evidence" "$notes";return 1; }
    printf '%s\n' "${FINDINGS[@]}" >"$findings"
    printf '%s\n' "${BACKUP_EVIDENCE[@]}" >"$evidence"
    printf '%s\n' "${ACTIONS[@]}" >"$notes"
    jq -nr --arg status "$status" --arg host "${HOSTNAME:-Unraid}" --arg os "$PLATFORM_VERSION" --argjson now "$NOW" --arg root "$STATE_DIR" --rawfile findings "$findings" --slurpfile evidence "$evidence" --rawfile notes "$notes" '
      def lines:split("\n")|map(select(length>0));
      def stamp:if .>0 then strflocaltime("%d %b %Y, %H:%M %Z") else "date not recorded" end;
      ($findings|lines) as $f|($notes|lines|unique) as $notes|
      ["Backup Health Audit — "+$status,
       (if ($f|length)==0 then "No current findings require attention." else ($f|length|tostring)+" finding(s) require attention." end),
       "Host: "+$host+" | Unraid "+$os,"",
       (if ($f|length)>0 then "What needs attention\n"+($f|map("- "+.)|join("\n"))+"\n" else empty end),
       "Backup evidence",
       ($evidence[]|"- "+.label+": "+(if .at>0 then (.at|stamp)+" — " else "" end)+.result),
       ([$notes[]|select(startswith("Production validation — "))] as $validation |
         if ($validation|length)>0 then "\nProduction validation\n"+($validation|map("- "+.)|join("\n")) else empty end),
       (if ($notes|length)>0 and ($f|length)>0 then "\nRelated operational notes\n"+($notes|map("- "+.)|join("\n")) else empty end),
       "","Verification scope: backup records/metadata checked; archive payload checks remain with backup verification and restore drills.",
       "Action taken: checked backup protection; no backup or repair started.",
       (if ($f|length)>0 then "\nRecommended next step: review the affected backup and the finding above; scheduled audits recheck automatically." else empty end),
       (if any($f[];test("overdue|backlog";"i")) then "Work backlog details: "+$root+"/overdue-work.txt" else empty end)]|join("\n")
    ' >"$output" || rc=$?
    if ((rc==0));then
        { cat "$output";printf '\nTechnical references (saved detail)\n';jq -r '.[]|"- "+.label+": "+.reference' --slurp "$evidence"; } >"$STATE_DIR/reports/latest-report.txt.next" && mv "$STATE_DIR/reports/latest-report.txt.next" "$STATE_DIR/reports/latest-report.txt" || rc=1
    fi
    if ((rc==0));then
        usr_report_format_file "$STATE_DIR/reports/latest-report.txt" || printf 'Report formatting unavailable; original report retained.\n' >&2
        if [[ "$status" == OK ]];then cat "$output"
        else audit_concise_attention "$status" "$findings" "$evidence" "$notes" || rc=$?;fi
    fi
    rm -f -- "$findings" "$evidence" "$notes" "$output"
    return "$rc"
}

# Keep an unchanged, proven post-copy UNVERIFIED sample visible in the report,
# without reminding daily before its next enabled native retry slot. Never mute
# copy/retention failures, additional findings, invalid schedules or missed slots.
audit_media_waiting_retry() {
    [[ ${#FINDINGS[@]} == 1 && "${FINDINGS[0]}" == *'restore sample was not completed.'* && -s "${AUDIT_CATALOG_FILE:-}" ]] || return 1
    local job name record last_due completed window
    job=$(jq -ce '[.jobs[]|select(.role=="backup_media_remote" and .present and .enabled and .event!=true)]|select(length==1)|.[0]' "$AUDIT_CATALOG_FILE") || return 1
    name=$(jq -er .name <<<"$job") || return 1
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 1
    record="$STATUS_DIR/execution/$name.json"
    audit_media_postcopy_outcome "$record" >/dev/null || return 1
    jq -e '.mediaRestore.status=="UNVERIFIED" and .retention=="OK" and .notification=="sent" and .shutdown=="offline_observed"' "$STATUS_DIR/backup_media_remote.json" >/dev/null || return 1
    completed=$(jq -er '.lastCompletedAt|select(type=="number" and .>0)' "$record") || return 1
    window=$(usr_scripts_due_window "$AUDIT_CATALOG_FILE" backup_media_remote "$NOW" 0 288000) || return 1
    last_due=$(jq -er '.lastDue|select(type=="number" and .>0)' <<<"$window") || return 1
    ((last_due<=completed && completed<=NOW+300))
}

audit_notification_due() {
    # Zero-finding outcomes, including recovery, are recorded but never mailed.
    [[ "$1" != OK ]] || return 1
    [[ "$2" == "$3" ]] || return 0
    if audit_media_waiting_retry;then
        audit_log 'Unchanged unverified media restore sample awaits its next enabled backup slot; finding retained, daily reminder deferred'
        return 1
    fi
    ((NOW-$4>=REMINDER_SECONDS))
}

latest_path() {
    find "$1" -mindepth 1 -maxdepth 1 -type "$2" -name "$3" ! -name '*.partial' ! -name '*.failed' -printf '%f\n' 2>/dev/null | sort | tail -n 1
}
check_age() {
    local label="$1" epoch="$2" limit="$3" role="${4:-}" grace="${5:-0}" window cutoff
    if [[ -n "$role" && "$grace" -gt 0 ]];then grace=$(sd_allowance total "$grace" 60 "$grace" "$role");fi
    if ! [[ "$epoch" =~ ^[0-9]+$ ]] || (( epoch==0 )); then finding "$label: no successful completion evidence"; return; fi
    if [[ -n "$role" && -n "${AUDIT_CATALOG_FILE:-}" ]] && jq -e '.valid==true' "$AUDIT_CATALOG_FILE" >/dev/null 2>&1;then
        if window=$(usr_scripts_due_window "$AUDIT_CATALOG_FILE" "$role" "$NOW" "$grace" "$limit");then
            cutoff=$(jq -r .cutoff <<<"$window")
            if ((epoch>NOW+300));then finding "$label: future-dated receipt; clock/evidence review required"
            elif ((epoch<cutoff));then finding "$label: completion overdue against its current User Scripts schedule";ACTIONS+=("$label: $(jq -r .source <<<"$window")");fi
        else finding "$label: current scheduled protection is missing or cannot be validated; existing data retained";fi
        return
    fi
    if (( epoch>NOW+300 )); then finding "$label: future-dated receipt; clock/evidence review required"
    elif (( NOW-epoch>limit )); then finding "$label: completion is overdue (limit=$((limit/3600)) hours)"; ACTIONS+=("$label: last completion $(((NOW-epoch)/3600)) hours ago."); fi
}
audit_script_active() {
    local role="$1"
    [[ -n "${AUDIT_CATALOG_FILE:-}" && -s "$AUDIT_CATALOG_FILE" ]] || return 0
    jq -e '.valid==true' "$AUDIT_CATALOG_FILE" >/dev/null || return 0
    jq -e --arg role "$role" 'any(.jobs[];(.role==$role or .name==$role) and .present and .enabled)' "$AUDIT_CATALOG_FILE" >/dev/null
}

audit_disk_health_monitor() {
    audit_script_active host_health_monitor || { ACTIONS+=("Optional host_health_monitor checks retired: script absent or disabled; prior receipts retained");return 0; }
    local epoch
    epoch=$(jq -er 'select(.schema == 1) | .lastCompleteEpoch | numbers' "$DISK_HEALTH_RECEIPT" 2>/dev/null) || epoch=0
    check_age 'Disk health monitor' "$epoch" "$DISK_HEALTH_MAX_AGE_SECONDS" host_health_monitor 7200
    if jq -e '.schema == 1 and .notification == "failed"' "$DISK_HEALTH_RECEIPT" >/dev/null 2>&1; then
        finding 'Disk health monitor: the latest notification could not be delivered'
    fi
}
audit_media_integrity_monitor() {
    audit_script_active media_integrity_audit || { ACTIONS+=("Optional media_integrity_audit checks retired: script absent or disabled; prior receipts retained");return 0; }
    local receipt="$STATUS_DIR/media_integrity_audit.json" completed first max_gap progress
    if ! jq -e '.schema==1 and (.lastCompletedScanAt|type)=="number" and (.firstScheduledAt|type)=="number"' "$receipt" >/dev/null 2>&1; then
        finding 'Media integrity audit: completion/schedule receipt missing or invalid';return
    fi
    completed=$(jq -r 'if .evidenceSchema==2 then (.lastRealScanAt // 0) else .lastCompletedScanAt end' "$receipt");first=$(jq -r .firstScheduledAt "$receipt")
    progress=$(jq -r --argjson now "$NOW" '(if .evidenceSchema==2 then .lastDecodeProgressAt else .lastProgressScanAt end) as $p | if ($p|type)=="number" and $p>0 and $p<=$now+300 then $p else 0 end' "$receipt")
    ((progress<=completed)) || completed="$progress"
    max_gap=$(jq -r '.schedule.maxGapSeconds // 691200' "$receipt")
    [[ "$max_gap" =~ ^[1-9][0-9]*$ ]] && ((max_gap>=86400 && max_gap<=1382400)) || max_gap=691200
    if (( completed>0 )); then check_age 'Media integrity audit completion/progress' "$completed" "$max_gap" media_integrity_audit 10800
    elif (( first<=0 || NOW>first+86400 )); then
      local blocker deferred
      blocker=$(jq -r '.blocker // "See latest integrity report for the original blocker"' "$receipt")
      deferred=$(jq -r '.consecutiveDeferrals // 0' "$receipt")
      finding "Media integrity audit: normal scan coverage overdue; blocker=$blocker; consecutive deferrals=$deferred"
      ACTIONS+=("Integrity work will retry inside the next Wednesday/Sunday 07:00 invocation; total two-hour budget and maintenance guards remain active.")
    fi
    if jq -e '.notification=="failed"' "$receipt" >/dev/null; then finding 'Media integrity audit: grouped notification delivery failed; pending report retained';fi
    # Individual media findings remain owned by the scheduled audit, not repeated
    # in this hourly backup/runtime notification stream.
}

audit_media_coordination() {
    local receipt="$STATUS_DIR/media_stack_report.json" epoch
    if ! audit_script_active media_stack_report;then
      ACTIONS+=("Optional media stack report checks retired: script absent or disabled; prior receipts retained")
    elif jq -e '(.epoch|type)=="number"' "$receipt" >/dev/null 2>&1;then
      epoch=$(jq -r .epoch "$receipt");check_age 'Media stack report invocation' "$epoch" "$((8*3600))" media_stack_report 1800
      [[ $(jq -r '.weeklyReportStatus // "OK"' "$receipt") != FAILED ]] || finding 'Media stack weekly reporting failed; exact pending report retained for retry'
    else finding 'Media stack report: valid run receipt missing';fi
    receipt="$STATUS_DIR/media_integrity_audit.json"
    if audit_script_active media_integrity_audit && jq -e '(.stalledCompletedRuns // 0)>=3 and (.progress.capacity.attention // false)!=true' "$receipt" >/dev/null 2>&1;then finding 'Media integrity audit: three completed scans made no measurable coverage progress; review resource holds and scan budget';fi
}

audit_update_coordinator() {
    audit_script_active system_update_coordinator || { ACTIONS+=("Optional system_update_coordinator checks retired: script absent or disabled; prior receipts retained");return 0; }
    local state="${UPDATE_COORDINATOR_STATE_FILE:-/mnt/vault/cloud/logs/script/system_update_coordinator/state/state.json}" epoch installed
    if ! jq -e '.schema==1 and (.jobs|type)=="object" and (.installedAt|type)=="number"' "$state" >/dev/null 2>&1;then
      finding 'System update coordinator: valid journal missing; automatic-update supervision unavailable';return
    fi
    epoch=$(jq -r '.lastAutomaticRunAt // 0' "$state");installed=$(jq -r .installedAt "$state")
    if ((epoch>0));then check_age 'System update coordinator scheduled run' "$epoch" 10800 system_update_coordinator 900
    elif ((NOW>installed+10800));then finding 'System update coordinator: first automatic run overdue; CLI inspection does not count as scheduled execution';fi
    if jq -e --argjson now "$NOW" 'any(.jobs[];.status=="ATTENTION" or (.status=="INTENT" and (.dispatchedAt // 0)<$now-1200))' "$state" >/dev/null;then
      finding 'System update coordinator: unresolved installation outcome; further updates and affected watchdog recovery held for review'
    fi
    # Only sealed report pages and urgent events are due for delivery. Normal
    # late receipts wait for the next daily summary without becoming a failure.
    if jq -e --argjson now "$NOW" '(.normalDeliveryIds // []) as $batch | any(.outbox[]; . as $event | (.at // 0)<$now-1800 and (.importance!="normal" or ($batch|index($event.id))!=null))' "$state" >/dev/null;then
      finding 'System update coordinator: action report pending delivery; exact evidence remains queued'
    fi
}

audit_runtime() {
    local command version major missing=false
    for command in bash curl jq flock timeout rsync tar unzip sha256sum find sort stat df realpath docker smartctl findmnt mountpoint; do
        if ! command -v "$command" >/dev/null; then finding "Compatibility: required host command unavailable: $command"; missing=true; fi
    done
    PLATFORM_VERSION=$(sed -n 's/^version="\([^"]*\)"/\1/p' "$UNRAID_VERSION_FILE" 2>/dev/null)
    [[ -n "$PLATFORM_VERSION" ]] || PLATFORM_VERSION=unknown
    major=${PLATFORM_VERSION%%.*}
    if [[ "$major" != 7 ]]; then
        finding "Compatibility: Unraid $PLATFORM_VERSION is outside the validated 7.x family. Validate User Scripts scheduling, notification/boot hooks, Docker permissions and Mover interfaces before destructive automation. No compatibility approval inferred."
        missing=true
    fi
    # GNU find version is a standalone option, without a starting path.
    # shellcheck disable=SC2185
    if ! find --version 2>/dev/null | head -n 1 | grep -q GNU; then finding 'Compatibility: GNU find interface unavailable'; missing=true; fi
    if ! stat --version 2>/dev/null | head -n 1 | grep -q GNU; then finding 'Compatibility: GNU stat interface unavailable'; missing=true; fi
    version=$(rsync --version 2>/dev/null | head -n 1)
    if ! awk '{split($3,v,".");exit !(v[1]>3 || (v[1]==3 && v[2]>=1))}' <<<"$version"; then finding 'Compatibility: rsync >=3.1 required on Hubble; ISS is checked during transfers'; missing=true; fi
    [[ -x "$NOTIFY_BIN" ]] || { finding 'Compatibility: Unraid notification helper unavailable; notifications cannot be delivered'; missing=true; }
    if ! timeout 15 docker info --format '{{.ServerVersion}}' >/dev/null 2>&1; then finding 'Compatibility: Docker daemon/API unavailable'; missing=true; fi
    local path cron
    for path in /mnt/user /mnt/cache /mnt/data /mnt/vault /mnt/ramlogs; do
        mountpoint -q "$path" || { finding "Compatibility: required filesystem is not mounted: $path"; missing=true; }
    done
    cron=$(timeout 8 crontab -c /etc/cron.d -l 2>/dev/null) || { cron=""; finding 'Compatibility: active Unraid cron inventory unavailable'; missing=true; }
    AUDIT_CATALOG_FILE=$(mktemp /tmp/backup-audit-scripts.XXXXXX) || { finding 'Scheduling: script catalogue staging unavailable';RUNTIME_SAFE=false;return; }
    if ! usr_scripts_catalog "${USER_SCRIPTS_SCHEDULE_FILE:-/boot/config/plugins/user.scripts/schedule.json}" "${USER_SCRIPTS_PHYSICAL_ROOT:-/boot/config/plugins/user.scripts/scripts}" >"$AUDIT_CATALOG_FILE";then
      finding 'Scheduling: native schedule or script inventory invalid; existing files preserved';missing=true
    else
      for path in backup_cache_appdata backup_boot_disk backup_media_remote backup_vault_remote;do
        jq -e --arg role "$path" 'any(.jobs[];(.role==$role or .name==$role) and .present and .enabled)' "$AUDIT_CATALOG_FILE" >/dev/null || { finding "Scheduling: required backup protection missing or disabled: $path; replacement required";missing=true; }
      done
      local live_cron="$AUDIT_CATALOG_FILE.cron" verification="$AUDIT_CATALOG_FILE.verification" issue
      printf '%s\n' "$cron" >"$live_cron"
      if ! usr_scripts_verify_cron "$AUDIT_CATALOG_FILE" "$live_cron" >"$verification";then
        while IFS= read -r issue;do finding "Scheduling: $issue";done < <(jq -r '.issues[]?' "$verification")
        missing=true
      fi
      rm -f -- "$live_cron" "$verification"
      local orphans
      orphans=$(jq '[.jobs[]|select(.present|not)]|length' "$AUDIT_CATALOG_FILE")
      ((orphans==0)) || ACTIONS+=("Scheduling: $orphans absent-script reference(s) excluded from active checks; registry will retire confirmed leftovers")
    fi
    [[ "$missing" != true ]] || RUNTIME_SAFE=false
}
# Only inspect metadata after the first recovery-enabled export. Old snapshots
# are not retroactively treated as broken, and this audit never wakes ISS.
audit_recovery_inventory() {
    local root="${RECOVERY_BUNDLE_ROOT:-/mnt/vault/backup/operations_state/recovery}" status volumes
    [[ -e "$root" ]] || return 0
    if [[ -L "$root" ]] || ! jq -e '.schema==1 and (.runtimeStatus|type=="string") and (.namedVolumeMounts|type=="number")' "$root/inventory.json" >/dev/null 2>&1; then
        finding 'Recovery inventory: missing or invalid metadata; previous data backups are not reclassified'; return
    fi
    status=$(jq -r .runtimeStatus "$root/inventory.json")
    volumes=$(jq -r .namedVolumeMounts "$root/inventory.json")
    [[ "$status" == complete ]] || finding "Recovery inventory: Docker capture $status; runtime reconstruction evidence incomplete"
    (( volumes==0 )) || finding "Recovery inventory: $volumes named-volume mount(s) need explicit payload-backup review"
    audit_record_evidence inventory 'Recovery inventory' 0 "Runtime capture: $status; Docker named-volume mounts: $volumes." "$root/inventory.json"
}

# Execution evidence is independent from each producer's domain result. A
# completed invocation does not certify backup/media payload integrity.
execution_finding() {
    local role="$1";shift
    if [[ "$role" == media_torrent_management ]];then audit_log "Console-only torrent execution finding: $*";else finding "$*";fi
}

# Read one atomic receipt generation. A short-lived worker may exit before its
# supervising parent publishes completion; re-read that narrow handoff before
# reporting an interruption. Never mix PID/status/timestamps from different runs.
audit_execution_worker_active() {
    local record="$1" boot="$2" pid process_start
    pid=$(jq -r .pid "$record")
    [[ "$pid" =~ ^[1-9][0-9]*$ && $(jq -r .boot "$record") == "$boot" ]] || return 1
    kill -0 "$pid" 2>/dev/null || return 1
    process_start=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null|awk '{print $20}') || return 1
    [[ -n "$process_start" && "$process_start" == $(jq -r '.processStart // ""' "$record") ]]
}
audit_snapshot_execution() {
    local source="$1" snapshot="$2" boot="$3" attempt status
    AUDIT_EXECUTION_WORKER_ACTIVE=false
    for attempt in 0 1 2;do
      jq -ce 'select(type=="object")' "$source" >"$snapshot" || return 1
      jq -e '.schema==1 and (.executionStatus|IN("RUNNING","COMPLETED","FAILED")) and (.startedAt|type)=="number"' "$snapshot" >/dev/null || return 1
      status=$(jq -r .executionStatus "$snapshot")
      [[ "$status" == RUNNING ]] || return 0
      if audit_execution_worker_active "$snapshot" "$boot";then AUDIT_EXECUTION_WORKER_ACTIVE=true;return 0;fi
      # A previous boot is definite interruption, not a closing-parent race.
      [[ $(jq -r .boot "$snapshot") == "$boot" ]] || return 0
      ((attempt==2)) || sleep 1
    done
    return 0
}

# A scoped, real repair can reconcile failed modules without rewriting history
# or claiming that a complete scheduled cleanup ran successfully.
audit_cleanup_repaired() {
    local root="${AUDIT_CLEANUP_ROOT:-/mnt/vault/cloud/logs/script/media_cleanup}"
    local full="$STATUS_DIR/media_cleanup.json" latest="$root/latest-run.json" modules="$root/latest-module-results.json" saved='{"schema":1,"modules":{}}' recent='{}' summary
    [[ -f "$full" && ! -L "$full" ]] || return 1
    if [[ -f "$modules" && ! -L "$modules" ]];then saved=$(jq -ce 'select(.schema==1 and (.modules|type)=="object")' "$modules") || return 1;fi
    if [[ -f "$latest" && ! -L "$latest" ]];then recent=$(jq -ce 'select(.schema==1)' "$latest") || return 1;fi
    summary=$(jq -nr --slurpfile full "$full" --argjson recent "$recent" --argjson saved "$saved" --argjson now "$NOW" --argjson execution "$(cat "$record")" '
      $full[0] as $f | [$f.modules[]?|select(.status=="FAILED")|.module] as $failed |
      ($saved.modules + (if $recent.dryRun==false then
       ([$recent.modules[]?|{key:.module,value:(.+{epoch:$recent.epoch,bootId:$recent.bootId,runId:$recent.runId,dryRun:false})}]|from_entries) else {} end)) as $repairs |
      select(($failed|length)>0 and $f.bootId==$execution.boot and $f.startedAt>=$execution.startedAt-5 and $f.epoch<=$execution.finishedAt+5) |
      select(all($failed[];. as $m|$repairs[$m] as $r|$r.status=="COMPLETED" and $r.exit==0 and $r.dryRun==false and $r.bootId==$f.bootId and $r.epoch>$f.epoch and $r.epoch<=$now+300 and $r.runId!=$f.runId and
       (if $m=="arr" then
        ([$f.modules[]|select(.module=="arr")|.metrics.applications[]?|select((.errors // 0)>0 or .inventoryComplete!=true)|.application]|unique) as $affected|
        (if ($affected|length)>0 then $affected else ["SONARR","RADARR"] end) as $required|
        all($required[];. as $app|any($r.metrics.applications[]?;.application==$app and .inventoryComplete==true and .errors==0))
        else true end))) |
      "Prior full cleanup failed; its affected module(s) subsequently completed a verified execute run: "+($failed|join(", "))+". Original full-run failure is retained; next full scheduled confirmation remains pending."') || return 1
    [[ -n "$summary" ]] || return 1
    audit_log "$summary";ACTIONS+=("$summary")
}

# A failed post-copy check must not be described as a failed data transfer.
# Require both receipts to belong to this exact execution; old success cannot
# explain away a newer failed invocation. Do not edit historical exit evidence.
audit_media_postcopy_outcome() {
    local record="$1" native="$STATUS_DIR/backup_media_remote.json" success="$STATUS_DIR/backup_media_remote.last-success.json" start end restore result=''
    [[ -f "$native" && ! -L "$native" && -f "$success" && ! -L "$success" ]] || return 1
    start=$(jq -er '.startedAt|select(type=="number" and .>0)' "$record") || return 1
    end=$(jq -er '.lastCompletedAt|select(type=="number" and .>0)' "$record") || return 1
    jq -e '.executionStatus=="FAILED" and .lastExitCode==1' "$record" >/dev/null || return 1
    # Both pending and subsequently resolved samples must refer to this exact
    # verified copy. Validate that shared proof once; never borrow an older run.
    jq -e --argjson start "$start" --argjson end "$end" '
      .schema==2 and .name=="backup_media_remote" and .status=="OK" and .copy=="OK" and .verification=="rsync_transfer_verified" and
      (.epoch|type=="number") and .epoch>=$start-2 and .epoch<=$end+5 and
      (.startedAt|type=="number") and .startedAt>=$start-2 and .startedAt<=$start+2 and
      (.jobs|type=="array" and length>0 and all(.[];.exitCode==0))' "$success" >/dev/null || return 1
    if jq -e --slurpfile copy "$success" --argjson now "$NOW" '
      .mediaRestore as $m|.name=="backup_media_remote" and .copy=="OK" and .verification=="rsync_transfer_verified" and
      ($m.sourceRunId|type)=="string" and ($m.sourceRunId|length)>0 and
      $m.status=="OK" and $m.resolvedPreviousUnverified==true and $m.opportunistic==true and
      $m.epoch<=$now and $m.epoch>=$copy[0].epoch and
      $m.sourceRunId==$copy[0].runId and $m.policySha256==$copy[0].policySha256' "$native" >/dev/null;then
        # stdout is reserved for an unresolved finding. Empty success tells
        # the caller that this exact copy's later restore sample is verified.
        return 0
    fi
    jq -e --argjson start "$start" --argjson end "$end" '
      .name=="backup_media_remote" and .status=="WARNING" and .copy=="OK" and .verification=="rsync_transfer_verified" and
      (.phase|IN("notification","completed")) and (.epoch|type=="number") and .epoch>=$start-2 and .epoch<=$end+5 and
      (.mediaRestore.status|IN("FAILED","UNVERIFIED"))' "$native" >/dev/null || return 1
    restore=$(jq -r .mediaRestore.status "$native")
    if [[ "$restore" == FAILED ]];then
        result='Backup copied and transfer-verified; restore sample failed. Next: inspect the restore-sample result before relying on sampled recovery.'
    else
        local retry_window last_due retry_label='RETRY TIMING UNVERIFIED'
        if [[ -s "${AUDIT_CATALOG_FILE:-}" ]] && retry_window=$(usr_scripts_due_window "$AUDIT_CATALOG_FILE" backup_media_remote "$NOW" 0 288000 2>/dev/null);then
            last_due=$(jq -r '.lastDue // 0' <<<"$retry_window")
            if [[ "$last_due" =~ ^[1-9][0-9]*$ ]];then
                if ((last_due<=end));then retry_label='WAITING FOR SCHEDULED RETRY';else retry_label='SCHEDULED RETRY DUE';fi
            fi
        fi
        result="$retry_label — Backup copied and transfer-verified; restore sample was not completed."
        case "$retry_label" in
          'WAITING FOR SCHEDULED RETRY') result+=' Awaiting the next enabled media backup slot; verification remains pending.';;
          'SCHEDULED RETRY DUE') result+=' A scheduled retry slot has passed; review incomplete retry evidence.';;
          *) result+=' Check the current enabled backup schedule; retry timing could not be verified.';;
        esac
        result+=" Last attempt: $(TZ=Asia/Singapore date -d "@$end" '+%d %b %H:%M SGT')."
    fi
    [[ $(jq -r '.retention // ""' "$native") != FAILED ]] || result+=' Retention also failed.'
    case $(jq -r '.notification // ""' "$native") in failed|unavailable) result+=' Notification delivery also needs review.';;esac
    case $(jq -r '.shutdown // ""' "$native") in offline_observed) result+=' ISS shutdown observed.';; deferred) result+=' ISS shutdown deferred to another backup.';; *) result+=' ISS shutdown outcome needs review.';;esac
    printf '%s\n' "$result"
}

audit_execution_outcome() {
    local role="$1" record="$2" native_summary check="$STATUS_DIR/$1.last-check.json" started completed receipt_epoch=0
    native_summary=$(jq -r '.summary // "No separate producer summary was saved"' "$STATUS_DIR/$role.json" 2>/dev/null) || native_summary='No separate producer summary was saved'
    [[ "$role" != media_health_monitor ]] || native_summary=$(jq -r '.monitor.lastError // "Monitor exited before publishing a detailed failure"' /mnt/vault/cloud/logs/script/media_health_monitor/state/state.json 2>/dev/null)
    # A cheap hourly request check must not borrow the outcome of an
    # older successful transfer and present it as the failed operation.
    started=$(jq -r '.startedAt // 0' "$record");completed=$(jq -r '.lastCompletedAt // 0' "$record")
    if [[ "$role" == backup_vault_remote && -f "$check" ]] && jq -e --argjson start "$started" --argjson end "$completed" ' .schema==1 and .status=="FAILED" and .epoch>=$start-2 and .epoch<=$end+2' "$check" >/dev/null 2>&1;then
        native_summary="Local ISS request check: $(jq -r .summary "$check"). No transfer started; prior verified transfer evidence was retained."
    elif [[ "$role" == backup_vault_remote ]];then
        receipt_epoch=$(jq -r '.epoch // 0' "$STATUS_DIR/$role.json" 2>/dev/null) || receipt_epoch=0
        if [[ "$receipt_epoch" =~ ^[0-9]+$ ]] && ((receipt_epoch<started-5));then native_summary="Current check ended before publishing transfer details. The last transfer receipt predates this execution; it is not evidence that this check transferred or lost data.";fi
    fi
    printf '%s\n' "$native_summary"
}

# Event jobs do not have recurring due dates. Native boot/launcher evidence is
# required before a missing receipt is overdue; installation after that event
# waits for the next eligible event. Failed/interrupted receipts remain separate.
audit_execution_boot_epoch() {
    awk '/^btime /{print $2}' "${AUDIT_PROC_STAT:-/proc/stat}"
}
audit_execution_window() {
    local role="$1" seen="$2" grace="$3" job frequency name marker='' event_at=0 boot_at=0 cutoff=0 source
    job=$(jq -ce --arg role "$role" '[.jobs[]|select((.role==$role or .name==$role) and .present and .enabled)]|select(length==1)|.[0]' "$AUDIT_CATALOG_FILE") || return 1
    if [[ $(jq -r '.event // false' <<<"$job") != true ]];then
        usr_scripts_due_window "$AUDIT_CATALOG_FILE" "$role" "$NOW" "$grace" 288000
        return $?
    fi
    frequency=$(jq -r '.frequency // "unknown"' <<<"$job")
    name=$(jq -r .name <<<"$job")
    source="Event-only ${frequency} schedule; no eligible native trigger observed since schedule enrolment"
    boot_at=$(audit_execution_boot_epoch) || return 1
    [[ "$boot_at" =~ ^[1-9][0-9]*$ && "$seen" =~ ^[0-9]+$ ]] || return 1
    case "$frequency" in
      boot)
        marker="${AUDIT_USER_SCRIPTS_RUNTIME_ROOT:-/tmp/user.scripts}/booted"
        if [[ -f "$marker" && ! -L "$marker" ]];then
            event_at=$(stat -c %Y -- "$marker") || return 1
            source='Native first-array-start marker for this boot'
        fi;;
      custom)
        # Native catalogue flags custom @reboot as event-only.
        event_at=$boot_at;source='Native cron reboot event';;
      start|stop)
        # Do not invent a timer for unobserved array transitions. A launcher
        # copy proves this exact job was dispatched (manual or native event).
        [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 1
        marker="${AUDIT_USER_SCRIPTS_RUNTIME_ROOT:-/tmp/user.scripts}/tmpScripts/$name/script"
        if [[ -f "$marker" && ! -L "$marker" && ! -L "${marker%/*}" ]];then
            event_at=$(stat -c %Y -- "$marker") || return 1
            source="Native User Scripts launcher for ${frequency} job"
        fi;;
      *) return 1;;
    esac
    [[ "$event_at" =~ ^[0-9]+$ ]] || return 1
    if ((event_at>NOW+60));then return 1;fi
    # A previous boot's marker cannot establish a current trigger. Enrolment
    # at/after a trigger is deliberately prospective, avoiding retroactive debt.
    if ((event_at>=boot_at && event_at>seen && NOW>=event_at+grace));then
        cutoff=$event_at
    fi
    jq -nc --argjson cutoff "$cutoff" --argjson trigger "$event_at" --arg source "$source" \
      '{cutoff:$cutoff,lastDue:$cutoff,event:true,triggerAt:$trigger,source:$source}'
}

# SECTION: Schedule and deployment checks
# Compare current receipts with eligible native schedule occurrences.
# External/native integrations without this contract must not be judged by its
# receipt cadence. Reviewed core contracts and existing receipts remain strict.
audit_execution_contract_expected() {
    local name="$1" role="$2" registry="$STATUS_DIR/deployments.json" path root="${USER_SCRIPTS_PHYSICAL_ROOT:-/boot/config/plugins/user.scripts/scripts}"
    if [[ -f "${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}/$role.json" || -f "$STATUS_DIR/execution/$role.json" ]];then return 0;fi
    if [[ -f "$registry" ]] && jq -e --arg role "$role" '.scripts[$role].executionEvidenceVersioned==true' "$registry" >/dev/null;then return 0;fi
    path="$root/$name/script"
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ && -f "$path" && ! -L "$path" && -r "$path" ]] || return 0
    grep -q '^usr_ops_execution_record() (' "$path"
}

audit_script_executions() {
    [[ -s "${AUDIT_CATALOG_FILE:-}" ]] || return 0
    local name role record epoch window cutoff now="$NOW" pid boot status first grace max_active native_summary inventory="$STATE_DIR/receipts/execution-inventory.json" tmp
    [[ -f "$inventory" ]] || printf '{"schema":1,"scripts":{}}' >"$inventory"
    tmp=$(mktemp "$STATE_DIR/.execution-inventory.XXXXXX") || return 1
    jq --slurpfile catalog "$AUDIT_CATALOG_FILE" --argjson now "$NOW" '
      .scripts as $old | .scripts=([$catalog[0].jobs[]|select(.present and .enabled)|. as $job |
        [$job.path,$job.frequency,$job.cron,$job.event] as $identity |
        ($old[.name] // {firstSeen:$now}) as $prior |
        {key:.name,value:($prior+{scheduleIdentity:$identity,
          scheduleSeenAt:(if $prior.scheduleIdentity!=null and $prior.scheduleIdentity!=$identity
            then $now else ($prior.scheduleSeenAt // $prior.firstSeen // $now) end)})}]|from_entries)' "$inventory" >"$tmp" && mv "$tmp" "$inventory" || return 1
    boot=$(cat /proc/sys/kernel/random/boot_id)
    AUDIT_EXECUTION_SNAPSHOT=$(mktemp /tmp/backup-health-execution.XXXXXX) || return 1
    local source_record
    while IFS=$'\t' read -r name role;do
        [[ "$role" != backup_health_audit ]] || continue
        if ! audit_execution_contract_expected "$name" "$role";then
            audit_log "$name: native/external workflow has no shared execution-receipt contract; its own outcome reporting remains authoritative"
            continue
        fi
        record="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}/$role.json"
        [[ -f "$record" ]] || record="$STATUS_DIR/execution/$role.json"
        first=$(jq -r --arg name "$name" '.scripts[$name].scheduleSeenAt // .scripts[$name].firstSeen' "$inventory")
        grace=600
        case "$role" in backup_cache_appdata|host_health_monitor) grace=7200;;backup_media_remote|backup_vault_remote) grace=21600;;media_integrity_audit) grace=10800;;media_cleanup) grace=3600;;media_plex_dbrepair) grace=21600;;esac
        window=$(audit_execution_window "$role" "$first" "$grace") || { execution_finding "$role" "$name: execution cadence could not be validated";continue; }
        cutoff=$(jq -r .cutoff <<<"$window")
        if [[ ! -f "$record" ]];then
            if ((first<cutoff));then
                if [[ $(jq -r '.event // false' <<<"$window") == true ]];then
                    execution_finding "$role" "$name: no completion receipt after its observed native startup/array event and finish grace"
                else
                    execution_finding "$role" "$name: no completion receipt after two eligible schedule occurrences and finish grace"
                fi
            elif [[ $(jq -r '.event // false' <<<"$window") == true ]];then
                audit_log "$name: awaiting an eligible native event; no recurring completion deadline applies"
            fi
            continue
        fi
        source_record="$record"
        if ! audit_snapshot_execution "$source_record" "$AUDIT_EXECUTION_SNAPSHOT" "$boot";then execution_finding "$role" "$name: execution receipt invalid; previous workflow data retained";continue;fi
        record="$AUDIT_EXECUTION_SNAPSHOT"
        status=$(jq -r .executionStatus "$record");epoch=$(jq -r '.lastCompletedAt // 0' "$record")
        if [[ "$status" == FAILED ]] && ! { [[ "$role" == media_cleanup ]] && audit_cleanup_repaired; };then
          if [[ "$role" == backup_media_remote ]] && native_summary=$(audit_media_postcopy_outcome "$record");then
              if [[ -n "$native_summary" ]];then
                  execution_finding "$role" "$name: $native_summary"
              else
                  audit_log "$name: Later restore sample verified; prior copy/execution timestamps retained"
              fi
          else
              native_summary=$(audit_execution_outcome "$role" "$record")
              # Producer logs/receipts retain performance and worker details.
              native_summary=${native_summary//$'\n'/ }
              execution_finding "$role" "$name: execution failed (exit=$(jq -r .lastExitCode "$record")). ${native_summary:0:320}$(if ((${#native_summary}>320));then printf '… Details retained in the producer report.';fi)"
          fi
        fi
        if [[ "$status" == RUNNING ]];then
            if [[ "$AUDIT_EXECUTION_WORKER_ACTIVE" != true ]];then
                execution_finding "$role" "$name: recorded execution ended without a completion receipt after bounded read-back; review interruption evidence"
                continue
            fi
            # Report overruns without terminating active backup/database work.
            max_active=$((grace*2));((max_active>=1800)) || max_active=1800
            case "$role" in backup_cache_appdata) max_active=21600;;backup_boot_disk) max_active=14400;;backup_media_remote|backup_vault_remote) max_active=86400;;media_plex_dbrepair) max_active=43200;;esac
            if ((NOW-$(jq -r .startedAt "$record")>max_active));then execution_finding "$role" "$name: execution remains active beyond its $((max_active/60))-minute allowance; no termination or replay was attempted";fi
            continue
        fi
        ((first>=cutoff || epoch>=cutoff)) || execution_finding "$role" "$name: no completed invocation within its current schedule allowance"
    done < <(jq -r '.jobs[]|select(.present and .enabled)|[.name,.role]|@tsv' "$AUDIT_CATALOG_FILE")
    rm -f -- "$AUDIT_EXECUTION_SNAPSHOT";AUDIT_EXECUTION_SNAPSHOT=''
    local pending count
    pending="${USR_OPS_DELIVERY_ROOT:-$STATUS_DIR/notification-outbox}"
    count=$({ find "$pending" "${USR_OPS_DELIVERY_RAM_ROOT:-/run/user-script-notification-outbox}" -maxdepth 1 -type f -name '*.json' 2>/dev/null || true; }|wc -l)
    ((count==0)) || finding "Notifications: $count producer report(s) remain pending delivery; hourly bounded retries preserve exact details"
    local availability="${MEDIA_HEALTH_STATE_DIR:-/mnt/vault/cloud/logs/script/media_health_monitor}/state/maintenance-availability.json" row
    if [[ -f "$availability" ]] && jq -e --argjson now "$NOW" '.epoch>$now-600' "$availability" >/dev/null;then
      while IFS= read -r row;do finding "$row: read-only service probe failed during unrelated maintenance; no recovery action was attempted";done < <(jq -r '.services[]|select(.ready==false and .expectedMaintenance==false)|.app' "$availability")
    fi
    local operation=/mnt/vault/cloud/logs/script/media_plex_dbrepair/state/active-operation.json operation_pid
    if [[ -f "$operation" ]];then
      operation_pid=$(jq -r '.pid // 0' "$operation" 2>/dev/null)
      if ! [[ "$operation_pid" =~ ^[1-9][0-9]*$ ]] || ! kill -0 "$operation_pid" 2>/dev/null;then finding 'Plex DBRepair: interrupted operation journal retained; updates/recovery held for reconciliation';fi
    fi
    if audit_script_active ram_logs_watchdog && (( $(cut -d . -f1 /proc/uptime)>=1800 ));then audit_ram_checkpoint;fi
    local receipt
    if audit_script_active host_health_watchdog && (( $(cut -d . -f1 /proc/uptime)>=1800 ));then
      receipt="$STATUS_DIR/host_health_watchdog.json"
      # Dynamic schedule owns the allowance; disabled/retired scripts are excluded.
      local freshness cutoff
      freshness=$(usr_scripts_due_window "$AUDIT_CATALOG_FILE" host_health_watchdog "$NOW" 600 900) || freshness='{"cutoff":0}'
      cutoff=$(jq -r '.cutoff // 0' <<<"$freshness")
      jq -e --arg boot "$boot" --argjson now "$NOW" --argjson cutoff "$cutoff" '.schema==1 and .bootId==$boot and .lastSuccessfulScanAt<=$now+60 and .lastSuccessfulScanAt>=$cutoff and $cutoff>0' "$receipt" >/dev/null 2>&1 || finding 'Host health watchdog: no recent successful scan and delivery receipt within the current schedule allowance; execution alone does not prove monitoring coverage'
    fi
}

audit_deployed_code() {
    local registry="$STATUS_DIR/deployments.json" name role path expected actual
    if [[ ! -f "$registry" ]];then
      [[ ! -e "$STATUS_DIR/.deployment-enrolled" ]] || finding 'Deployment registry missing after enrollment; code provenance needs review'
      return 0
    fi
    jq -e '.schema==1 and (.scripts|type)=="object"' "$registry" >/dev/null || { finding 'Deployment registry invalid; no scripts were changed';return; }
    while IFS=$'\t' read -r name role path;do
      expected=$(jq -r --arg role "$role" '.scripts[$role].sha256 // ""' "$registry")
      if [[ -z "$expected" ]];then finding "Deployment: installed script $name is not enrolled; record its reviewed code before trusting drift checks";continue;fi
      actual=$(sha256sum "$path"|cut -d ' ' -f1)
      [[ "$actual" == "$expected" ]] || finding "Deployment: $name differs from its reviewed live-script checksum; inspect code/private setting edits. No overwrite or execution was attempted"
    done < <(jq -r '.jobs[]|select(.present)|[.name,.role,.physicalPath]|@tsv' "$AUDIT_CATALOG_FILE")
}

audit_restore_coverage() {
    local file="${RESTORE_COVERAGE_FILE:-/mnt/vault/cloud/logs/script/backup_restore_drill/receipts/restore-coverage.json}" name at scope
    [[ -f "$file" ]] || return 0
    while IFS=$'\t' read -r name at scope;do
      ((at>0)) || continue
      local allowance=$((90*86400));case "$name" in sonarr|radarr|pihole|plex-media|plex-media-server) allowance=$((21*86400));;esac
      ((NOW-at<=allowance)) || finding "Restore coverage: $name last successful $scope restore is older than $((allowance/86400)) days; oldest-first bounded drill will prioritize it"
    done < <(jq -r '.archives|to_entries[]|[.key,.value.verifiedAt,.value.scope]|@tsv' "$file")
}

# stdout is a precise finding (rc=1) or an explicit in-progress note (rc=75).
# Snapshot the receipt once, after acquiring the same lock as the producer.
audit_ram_checkpoint_read() (
    local receipt="$STATUS_DIR/ram_logs_watchdog.json" lock="${RAMLOG_CHECKPOINT_LOCK:-/run/ram-logs-checkpoint.lock}" fd snapshot boot checked path manifest bytes cutoff window root="${RAMLOG_ARCHIVE_ROOT:-/mnt/vault/cloud/logs/ram_logs_watchdog_archives}"
    boot=$(cat "${RAMLOG_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}") || { printf 'RAM logs: current boot identity unavailable; checkpoint verification deferred';return 1; }
    local archive_grace;archive_grace=$(sd_allowance archive-checkpoint 1800 120 1800 ram_logs_watchdog)
    window=$(usr_scripts_due_window "$AUDIT_CATALOG_FILE" ram_logs_watchdog "$NOW" "$archive_grace" 3600) || window='{}'
    cutoff=$(jq -r '.cutoff // 0' <<<"$window");[[ "$cutoff" =~ ^[0-9]+$ ]] || cutoff=0
    ((cutoff>0 && cutoff<=NOW-3600)) || cutoff=$((NOW-3600))
    [[ ! -L "$lock" ]] || { printf 'RAM logs: checkpoint coordination lock is a symlink; verification refused';return 1; }
    exec {fd}>"$lock" || { printf 'RAM logs: checkpoint coordination lock unavailable';return 1; }
    if ! flock -s -w "${RAMLOG_AUDIT_WAIT_SECONDS:-5}" "$fd";then
        if jq -e --arg boot "$boot" --argjson cutoff "$cutoff" --argjson now "$NOW" '.checkpoint.bootId==$boot and (.checkpoint.checkedAt|type)=="number" and .checkpoint.checkedAt>=$cutoff and .checkpoint.checkedAt<=$now+60' "$receipt" >/dev/null 2>&1;then
            printf 'RAM logs: checkpoint currently being written; read-back deferred after bounded wait. Recent prior receipt retained; no new archive verification claimed';return 75
        fi
        printf 'RAM logs: checkpoint publication busy and the last current-boot receipt is missing or overdue; crash-log coverage requires attention';return 1
    fi
    snapshot=$(mktemp "$STATE_DIR/.ram-checkpoint.XXXXXX") || return 1
    trap 'rm -f -- "$snapshot"' EXIT
    jq -ce 'select(type=="object")' "$receipt" >"$snapshot" 2>/dev/null || { printf 'RAM logs: checkpoint receipt missing or unreadable; crash-log coverage requires attention';return 1; }
    jq -e '.checkpoint.schema==1 and (.checkpoint.checkedAt|type)=="number" and .checkpoint.checkedAt==(.checkpoint.checkedAt|floor)' "$snapshot" >/dev/null || { printf 'RAM logs: checkpoint receipt fields are invalid; no archive verification claimed';return 1; }
    jq -e --arg boot "$boot" '.checkpoint.bootId==$boot' "$snapshot" >/dev/null || { printf 'RAM logs: checkpoint belongs to a previous/different boot; current-boot crash logs are not protected';return 1; }
    checked=$(jq -r .checkpoint.checkedAt "$snapshot")
    ((checked<=NOW+60)) || { printf 'RAM logs: checkpoint timestamp is in the future; check the host clock';return 1; }
    ((checked>=cutoff)) || { printf 'RAM logs: checkpoint overdue; last verified read-back was %s minute(s) ago; crash-log coverage requires attention' "$(((NOW-checked)/60))";return 1; }
    if jq -e '.checkpoint.empty==true' "$snapshot" >/dev/null;then
        local source="${RAMLOG_PATH:-/mnt/ramlogs}" listing
        listing=$(mktemp "$STATE_DIR/.ram-empty.XXXXXX") || return 1
        if [[ $(jq -r '.checkpoint.source // ""' "$snapshot") == "$source" ]] && mountpoint -q "$source" && [[ $(findmnt -rn -T "$source" -o FSTYPE) == tmpfs ]] && find "$source" -xdev -type f -print -quit >"$listing" && [[ ! -s "$listing" ]];then rm -f "$listing";return 0;fi
        rm -f "$listing";printf 'RAM logs: empty checkpoint cannot be confirmed against the current RAM filesystem; new logs or mount/access changes need a fresh capture';return 1
    fi
    path=$(jq -r '.checkpoint.path // ""' "$snapshot")
    [[ "$path" == "$root"/ramlogs_* && $(dirname "$path") == "$root" ]] || { printf 'RAM logs: checkpoint archive path is outside the managed archive root; verification refused';return 1; }
    [[ -d "$path" && ! -L "$path" && -f "$path/.owner" && ! -L "$path/.owner" && $(cat "$path/.owner") == ramlog_archive ]] || { printf 'RAM logs: checkpoint archive is missing or ownership cannot be verified; previous archives retained';return 1; }
    [[ -f "$path/manifest.json" && ! -L "$path/manifest.json" && -f "$path/payload.tar.gz" && ! -L "$path/payload.tar.gz" ]] || { printf 'RAM logs: checkpoint archive manifest/payload missing or unsafe; archive retained for review';return 1; }
    manifest=$(sha256sum "$path/manifest.json"|cut -d ' ' -f1) || { printf 'RAM logs: archive manifest could not be read; verification incomplete';return 1; }
    bytes=$(stat -c %s "$path/payload.tar.gz") || { printf 'RAM logs: archive payload size could not be read; verification incomplete';return 1; }
    jq -e --arg digest "$manifest" '.checkpoint.manifestSha256==$digest' "$snapshot" >/dev/null || { printf 'RAM logs: checkpoint manifest hash mismatch; archive retained for review';return 1; }
    jq -e --argjson bytes "$bytes" '.checkpoint.payloadBytes==$bytes' "$snapshot" >/dev/null || { printf 'RAM logs: checkpoint payload size mismatch; archive retained for review';return 1; }
    jq -e --arg boot "$boot" '.schema==1 and .bootId==$boot' "$path/manifest.json" >/dev/null || { printf 'RAM logs: archive manifest boot/schema does not match the checkpoint; archive retained for review';return 1; }
)

# SECTION: RAM-log protection
# Validate current-boot checkpoint freshness and archive read-back.
audit_ram_checkpoint() {
    local message rc=0
    message=$(audit_ram_checkpoint_read) || rc=$?
    if ((rc==75));then ACTIONS+=("$message");audit_log "$message"
    elif ((rc!=0));then finding "${message:-RAM logs: checkpoint verification failed; prior archive evidence retained}";fi
}

audit_ram_archive_payloads() {
    audit_script_active ram_logs_watchdog || return 0
    local root="${RAMLOG_ARCHIVE_ROOT:-/mnt/vault/cloud/logs/ram_logs_watchdog_archives}" dir mark="$STATE_DIR/state/ram-payload-verification.json" previous=0 now_sig fd
    if [[ -f "$mark" ]];then previous=$(jq -r '.at // 0' "$mark");fi
    # Weekly payload validation shares the checkpoint lock so retention cannot
    # remove a managed generation between checksum and gzip checks.
    ((NOW-previous>=604800)) || return 0
    exec {fd}>"${RAMLOG_CHECKPOINT_LOCK:-/run/ram-logs-checkpoint.lock}" || return 1
    if ! flock -s -w 5 "$fd";then exec {fd}>&-;ACTIONS+=('RAM logs: weekly payload validation deferred while a checkpoint is being published');return 0;fi
    now_sig=$(find "$root" -mindepth 2 -maxdepth 2 -name SHA256SUMS -type f -exec sha256sum {} + 2>/dev/null|sort|sha256sum|cut -d ' ' -f1)
    local success=true checked=0
    while IFS= read -r -d '' dir;do
      [[ -d "$dir" && ! -L "$dir" && -f "$dir/.owner" && $(cat "$dir/.owner") == ramlog_archive && -f "$dir/SHA256SUMS" ]] || continue
      # Only two bounded managed generations; reject extra paths in manifests.
      if ! awk 'NF!=2 || ($2!="payload.tar.gz" && $2!="manifest.json"){bad=1}END{exit bad}' "$dir/SHA256SUMS" || ! (cd "$dir" && timeout --kill-after=2 180 sha256sum -c SHA256SUMS >/dev/null) || ! timeout --kill-after=2 60 gzip -t "$dir/payload.tar.gz";then
        success=false;finding "RAM logs: retained payload checksum/CRC failed for ${dir##*/}; archive preserved for review"
      fi
      checked=$((checked+1));((checked<2)) || break
    done < <(find "$root" -mindepth 1 -maxdepth 1 -type d -name 'ramlogs_*' -print0 2>/dev/null)
    if [[ "$success" == true && "$checked" != 0 ]];then jq -n --argjson at "$NOW" --arg signature "$now_sig" '{at:$at,signature:$signature}' >"$mark.tmp" && mv "$mark.tmp" "$mark";fi
    exec {fd}>&-

}

# SECTION: Backup evidence
# Discover producer-owned paths and inspect completed protection records.
audit_backups() {
    local latest path created epoch=0 request delivered requested source manifest old_digest new_digest copy_epoch=0 manifest_ok=false
    local appdata_ready=true boot_ready=true discovery_error
    discovery_error=$(mktemp /tmp/backup-path-error.XXXXXX) || return 1
    if ! APPDATA_ROOT=$(pd_backup_root backup_cache_appdata "$APPDATA_ROOT" 2>"$discovery_error");then
        finding "Appdata backup path unverified: $(head -c 700 "$discovery_error"). No guessed root inspected; other backup evidence remains checked."
        appdata_ready=false
    fi
    if ! FLASH_ROOT=$(pd_backup_root backup_boot_disk "$FLASH_ROOT" 2>"$discovery_error");then
        finding "Boot backup path unverified: $(head -c 700 "$discovery_error"). No guessed root inspected; other backup evidence remains checked."
        boot_ready=false
    fi
    rm -f "$discovery_error"
    if [[ "$appdata_ready" == true ]];then
    latest=$(latest_path "$APPDATA_ROOT" d 'backup_[0-9]*_[0-9]*')
    path="$APPDATA_ROOT/$latest"
    if [[ -n "$latest" && -f "$path/backup_manifest.tsv" && -f "$path/backup_manifest.tsv.sha256" ]]; then
        old_digest=$(awk 'NR==1 {print $1}' "$path/backup_manifest.tsv.sha256")
        new_digest=$(sha256sum "$path/backup_manifest.tsv" | awk '{print $1}')
        if [[ "$old_digest" == "$new_digest" && "$old_digest" =~ ^[a-f0-9]{64}$ ]];then manifest_ok=true
        else finding 'Appdata: current generation manifest checksum mismatch; archive payloads were not rehashed by this audit';fi
        created=$(sed -n 's/^# created=//p' "$path/backup_manifest.tsv")
        epoch=$(date -d "$created" +%s 2>/dev/null || printf 0)
        audit_record_evidence appdata Appdata "$epoch" "$(if [[ "$manifest_ok" == true ]];then printf 'Manifest checksum checked.';else printf 'Manifest checksum mismatch; review required.';fi)" "$path"
    fi
    check_age Appdata "$epoch" "$APPDATA_MAX_AGE_SECONDS" backup_cache_appdata 43200
    fi
    if [[ "$boot_ready" == true ]];then
    latest=$(latest_path "$FLASH_ROOT" f '*-boot-backup-*.zip')
    epoch=0
    if [[ -n "$latest" && -f "$FLASH_ROOT/$latest.sha256" ]]; then epoch=$(stat -c %Y "$FLASH_ROOT/$latest"); audit_record_evidence boot 'Boot disk' "$epoch" 'Backup and checksum file present; ZIP payload not rechecked.' "$FLASH_ROOT/$latest"; fi
    check_age Flash "$epoch" "$FLASH_MAX_AGE_SECONDS" backup_boot_disk 43200
    fi
    local mirror_success="$STATUS_DIR/backup_media_remote.last-success.json" mirror_attempt="$STATUS_DIR/backup_media_remote.last-attempt.json"
    if [[ -f "$mirror_success" ]] && jq -e '.schema==2 and .copy=="OK" and .verification=="rsync_transfer_verified" and (.jobs|length)>0 and all(.jobs[];.exitCode==0)' "$mirror_success" >/dev/null;then
        copy_epoch=$(jq -r .epoch "$mirror_success")
        audit_record_evidence media 'Media on ISS' "$copy_epoch" 'Completed copy recorded; rsync verified transferred files.' "$mirror_success"
        if [[ -f "$mirror_attempt" ]] && jq -e --argjson completed "$copy_epoch" '.epoch>$completed' "$mirror_attempt" >/dev/null;then finding "Media mirror: latest attempt did not complete verification. $(jq -r '.lastError // .status' "$mirror_attempt") Previous successful evidence retained.";fi
    else
        finding 'Media mirror: structured last-success receipt missing or invalid; completion is unverified'
    fi
    check_age 'Media/Secure mirror' "$copy_epoch" "$MIRROR_MAX_AGE_SECONDS"
    request="$STATUS_DIR/iss-backup-request.json"; delivered="$STATUS_DIR/iss-backup-delivered.json"
    if [[ -f "$request" ]]; then
        if jq -e '.schema==1 and (.completedAt|type)=="number" and (.manifestSha256|type)=="string"' "$request" >/dev/null; then
            requested=$(jq -r .completedAt "$request")
            source=$(jq -r .generation "$request"); manifest=$(jq -r .manifestSha256 "$request")
            if [[ -f "$delivered" ]] && jq -e --arg id "${source##*/}:$manifest" '.requestId==$id and .verification=="sha256"' "$delivered" >/dev/null; then
                audit_record_evidence iss 'Appdata on ISS' "$(jq -r '.verifiedAt // 0' "$delivered")" 'Remote SHA verification recorded for this backup generation.' "${source##*/}"
                [[ -f /mnt/vault/backup/operations_state/export.json ]] || finding 'Operational-state export missing after ISS delivery; check the vault script version and source map'
            else
                check_age 'Pending ISS completion request' "$requested" "$ISS_PENDING_MAX_AGE_SECONDS"
                audit_record_evidence iss 'Appdata on ISS' "$requested" 'Transfer pending; the vault backup workflow retries automatically.' "${source##*/}"
            fi
        else finding 'ISS request: invalid completion receipt; existing file preserved'; fi
    else
        ACTIONS+=('Appdata on ISS: awaiting a successful local-backup completion request.')
    fi
    if [[ -f "$STATUS_DIR/backup_vault_remote.json" ]]; then
        [[ $(jq -r '.restoreDrill // "not_observed"' "$STATUS_DIR/backup_vault_remote.json") != FAILED ]] || finding 'ISS restore drill failed after a verified copy; backup retained; inspect the vault drill summary'
        epoch=$(jq -r '.restoreDrillEpoch // 0' "$STATUS_DIR/backup_vault_remote.json")
    else epoch=0; fi
    if [[ "$epoch" =~ ^[0-9]+$ ]] && (( epoch>0 )); then check_age 'ISS rotating restore drill' "$epoch" "$DRILL_MAX_AGE_SECONDS"
    elif [[ -f "$STATUS_DIR/backup_restore_drill.json" ]]; then
        epoch=$(jq -r 'if .status=="OK" or .status=="WARNING" then .epoch else 0 end' "$STATUS_DIR/backup_restore_drill.json")
        check_age 'Local rotating restore drill' "$epoch" "$DRILL_MAX_AGE_SECONDS"
        ACTIONS+=('ISS restore drill: execution evidence not recorded; local drill evidence is tracked separately.')
    else finding 'Restore drill: no successful local or ISS completion evidence'; fi
}

# SECTION: Overdue-work view and run orchestration
# Derive pending work from evidence, then dispatch diagnostics or the scheduled audit.
# BEGIN OPERATIONAL WORK ADAPTERS
# Normalize producer evidence for the common view; never grants action authority.
ow_normalize() {
    php -d auto_prepend_file= -d auto_append_file= /dev/stdin "$1" "$2" "$3" <<'OW_NORMALIZE'
<?php
[$role,$file,$now]=array_slice($argv,1);$now=(int)$now;
function owTime($v,$now){return is_numeric($v)&&$v>0&&$v<=$now+60?(int)$v:0;}
$v=[];if(is_file($file)&&!is_link($file)&&filesize($file)<=8388608){$x=json_decode(file_get_contents($file),true);if(is_array($x))$v=$x;}
if(isset($v['name'])&&$v['name']!==$role)$v=[];
$status=strtoupper((string)($v['status']??'UNKNOWN'));if($status==='COMPLETE')$status='COMPLETED';
$scope='producer_check';$progress=0;$pending=in_array($status,['DEFERRED','BLOCKED','PENDING'],true);$copy=0;$sample=0;
if($role==='host_health_monitor'){$scope='host_collection';$progress=owTime($v['lastCompleteEpoch']??0,$now);}
elseif($role==='media_integrity_audit'){$scope='decode_progress';$progress=owTime($v['lastDecodeProgressAt']??0,$now);}
elseif(in_array($role,['backup_media_remote','backup_vault_remote'])){
 $scope='verified_copy';$expected=$role==='backup_media_remote'?'rsync_transfer_verified':'sha256_verified';
 if(($v['copy']??'')==='OK'&&($v['verification']??'')===$expected)$copy=$progress=owTime($v['epoch']??0,$now);
 $r=$role==='backup_media_remote'?($v['mediaRestore']['status']??'UNKNOWN'):($v['restoreDrill']??'UNKNOWN');
 $pending=$pending||($copy&&in_array(strtoupper($r),['UNVERIFIED','FAILED','PENDING','NOT_STARTED']));
 if(strtoupper($r)==='OK')$sample=owTime($v['mediaRestore']['epoch']??$v['restoreDrillEpoch']??0,$now);
}elseif($role==='host_startup_audit'){$scope='boot_readiness';if(in_array($status,['READY','ATTENTION','INCOMPLETE']))$progress=owTime($v['finishedAt']??$v['epoch']??0,$now);}
elseif(!in_array($status,['FAILED','DEFERRED','RUNNING','STARTING','BLOCKED','UNKNOWN'])){
 foreach(['lastCompleteEpoch','finishedEpoch','completedAt','observedAt','epoch'] as $key){$progress=owTime($v[$key]??0,$now);if($progress)break;}
}
if($role==='media_cleanup'&&($v['dryRun']??true)===false&&in_array($v['mode']??'', ['all','--execute'])){
 foreach($v['modules']??[] as $module){$metrics=$module['metrics']??[];foreach(array_merge([$metrics],$metrics['applications']??[]) as $m)foreach(['retired','sidecarsQuarantined','foldersRemoved','quarantined','purgedBytes','episodeActions','seasonActions','seriesActions'] as $k)if(is_numeric($m[$k]??null)&&$m[$k]>0)$progress=max($progress,owTime($v['epoch']??0,$now));}
}
$reason=(string)($v['blocker']??$v['summary']??$v['reason']??'No detailed producer outcome');
$reason=preg_replace('/(api[_-]?key|token|password)=([^\s&;]+)/i','$1=redacted',$reason);$reason=substr(str_replace(["\r","\n"],' ',$reason),0,1200);
$def=$v['deferral']??null;
$eligible=$role!=='system_update_coordinator'&&is_array($def)&&($def['schema']??0)===1&&($def['eligible']??false)===true&&in_array($def['code']??'', ['RUNTIME_BUDGET','READ_BUDGET','WRITE_BUDGET','ACTION_LIMIT'],true);
$attempt=owTime($v['lastRealScanAt']??$v['epoch']??0,$now);
echo json_encode(['attemptAt'=>$attempt,'deferralCode'=>is_array($def)?($def['code']??'UNKNOWN'):'UNKNOWN','eligibleOpportunityVerified'=>(bool)$eligible,'schema'=>1,'role'=>$role,'status'=>$status,'progress'=>$progress,'scope'=>$scope,'pending'=>(bool)$pending,'blocker'=>$reason,'copyAt'=>$copy,'sampleAt'=>$sample],JSON_UNESCAPED_SLASHES|JSON_INVALID_UTF8_SUBSTITUTE);
OW_NORMALIZE
}
ow_pending_fields() {
    local previous="$1" name="$2" now="$3" progress="$4" due="$5" pending="$6" status="$7"
    [[ "${8:-true}" == true ]] || due=0
    jq -nc --slurpfile previous "$previous" --arg name "$name" --argjson now "$now" --argjson progress "$progress" --argjson due "$due" --argjson pending "$pending" --arg status "$status" '
      ([$previous[0].work[]?|select(.name==$name)][0]//{}) as $p |
      (if $pending then (if $progress>($p.lastUsefulProgressAt // 0) then $now else ($p.blockedSince // $now) end) else 0 end) as $since |
      (if $pending and $p.pending==true and $p.producerStatus==$status and $progress<=($p.lastUsefulProgressAt // 0) then ($p.lastCountedOpportunity // 0) else $due end) as $last |
      (if $pending and $p.pending==true and $p.producerStatus==$status and $progress<=($p.lastUsefulProgressAt // 0) then ($p.missedEligibleOpportunities // 0)+(if $due>$last and $due>$since then 1 else 0 end) else 0 end) as $missed |
      {pending:$pending,blockedSince:(if $pending then (if $since>0 then $since else $now end) else 0 end),lastCountedOpportunity:(if $pending then [$last,$due]|max else 0 end),missedEligibleOpportunities:$missed,
       nextStep:(if $pending and $missed>=2 then "Review repeated eligible deferral; original safety guards remain enforced" elif $pending then "Waiting for the owning script next eligible scheduled pass" else "No pending workflow inferred" end)} | if $status=="UNKNOWN" then .pending=($p.pending//false)|.blockedSince=($p.blockedSince//0)|.lastCountedOpportunity=($p.lastCountedOpportunity//0)|.missedEligibleOpportunities=($p.missedEligibleOpportunities//0)|.sourceUnverified=true|.nextStep="Producer result unavailable; prior work tracking retained for review" else . end'
}
# Purge only named derived files, after confirmed absence and a 30-day hold.
# Installed-but-disabled scripts may still be delegated consumers: retain them.
ow_retire_derived() {
    php -d auto_prepend_file= -d auto_append_file= /dev/stdin "${AUDIT_CATALOG_FILE:-}" "${STATUS_DIR}/deployments.json" "${OW_SCRIPT_DATA_ROOT:-/mnt/vault/cloud/logs/script}" "$STATE_DIR/receipts/disposable-retirement.json" "$NOW" <<'OW_RETIRE'
<?php
function orRead($f){if(!is_file($f)||is_link($f)||filesize($f)>8388608)return [];return json_decode(file_get_contents($f),true)?:[];}
[$catalog,$registry,$root,$ledger,$now]=array_slice($argv,1);$now=(int)$now;$c=orRead($catalog);$r=orRead($registry);$old=orRead($ledger);$tracked=[];$removed=[];
if(($c['valid']??false)!==true||!is_array($c['installed']??null)||!is_array($r['scripts']??null)||is_link($root)||is_link($ledger))exit(1);
foreach(array_slice(array_keys($r['scripts']),0,256) as $name){
 if(!preg_match('/^[a-z][a-z0-9_]*$/D',$name)||in_array($name,$c['installed'],true))continue;
 $prior=$old['scripts'][$name]??[];$first=$prior['firstAbsentAt']??$now;$count=($prior['observations']??0)+(($old['observedAt']??0)<$now?1:0);
 $tracked[$name]=['firstAbsentAt'=>$first,'observations'=>$count];if($count<2||$first>$now-2592000)continue;
 $base=$root.'/'.$name;if(is_link($base)||realpath($base)!==$base)continue;
 // Never discard a journal to make an absent operation look complete.
 $journals=array_merge(glob($base.'/state/*recovery*.json')?:[],glob($base.'/state/*pending*operation*.json')?:[],glob($base.'/state/*active*operation*.json')?:[]);if($journals)continue;
 foreach(['state/dynamic-timing.json','state/discovery-cache.json','reports/latest-report.txt','reports/weekly-report.previous.txt','receipts/dynamic-policy.json'] as $relative){
  $f=$base.'/'.$relative;$st=@lstat($f);if(!$st||!is_file($f)||is_link($f)||$st['nlink']!==1||realpath($f)!==$f||is_link(dirname($f)))continue;
  if(unlink($f))$removed[]=$name.'/'.$relative;
 }
}
// Removed container identities retire only disposable timing keys. A failed
// or changing native inventory retains every key; recovery journals are untouched.
$names=[];$complete=true;
for($pass=0;$pass<2;$pass++){
 $proc=proc_open(['timeout','8','docker','container','ls','-a','--format','{{.Names}}'],[0=>['pipe','r'],1=>['pipe','w'],2=>['file','/dev/null','w']],$pipes);
 if(!is_resource($proc)){$complete=false;break;}fclose($pipes[0]);$out=stream_get_contents($pipes[1],65537);fclose($pipes[1]);$rc=proc_close($proc);
 $current=array_values(array_filter(explode("\n",trim($out))));sort($current);
 if($rc||strlen($out)>65536||count($current)>256||($pass&&$current!==$names)){$complete=false;break;}$names=$current;
}
if($complete){
 $retired=orRead($root.'/system_update_coordinator/state/state.json')['retired']??[];$drop=[];
 foreach($retired as $row)if(($row['kind']??'')==='docker'&&($row['missingScans']??0)>=2&&($row['retiredAt']??$now)<=$now-2592000&&!in_array($row['name']??'', $names,true)&&preg_match('/^[A-Za-z0-9_.-]+$/D',$row['name']??''))foreach(['startup/','job/','probe/'] as $prefix)$drop[]=$prefix.$row['name'];
 $file=$root.'/docker_service_watchdog/state/dynamic-timing.json';$v=orRead($file);$lockPath=$file.'.lock';
 if($drop&&($v['schema']??0)===1&&is_array($v['samples']??null)&&!is_link($file)&&!is_link(dirname($file))&&!is_link($lockPath)){
  $lock=fopen($lockPath,'c');if($lock&&flock($lock,LOCK_EX|LOCK_NB)){
   $v=orRead($file);if(($v['schema']??0)===1&&is_array($v['samples']??null)){foreach($drop as $key)if(array_key_exists($key,$v['samples']??[])){unset($v['samples'][$key]);$removed[]='docker_service_watchdog/timing/'.$key;}
   $v['samples']=(object)$v['samples'];$tmp=tempnam(dirname($file),'.timing-retire-');if($tmp!==false){chmod($tmp,0600);if(file_put_contents($tmp,json_encode($v,JSON_THROW_ON_ERROR))!==false)rename($tmp,$file);if(is_file($tmp))unlink($tmp);}}flock($lock,LOCK_UN);fclose($lock);
  }
 }
}
$next=['schema'=>1,'observedAt'=>$now,'scripts'=>$tracked,'removedThisRun'=>$removed,'scope'=>'Derived allowlist only; journals, payloads, backups, configuration and current reports retained'];
$tmp=tempnam(dirname($ledger),'.retired-');if($tmp===false)exit(1);chmod($tmp,0600);if(file_put_contents($tmp,json_encode($next,JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR))===false||!rename($tmp,$ledger)){@unlink($tmp);exit(1);}echo count($removed)." obsolete derived file(s) retired; protected records retained\n";
OW_RETIRE
}
# END OPERATIONAL WORK ADAPTERS


# BEGIN PRODUCTION VALIDATION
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
# END PRODUCTION VALIDATION

# Derived view only: never grants mutation authority or treats invocation as progress.
audit_overdue_work_view() {
    [[ -s "${AUDIT_CATALOG_FILE:-}" ]] || return 1
    local rows tmp name role cron record receipt execution finished started progress blocker status count window lastdue enabled seen normalized pending scope eligible pending_fields previous_view root artifact source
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
main() {
    case "${1:-}" in
      --production-validation) [[ -f "$STATE_DIR/receipts/production-validation.json" && ! -L "$STATE_DIR/receipts/production-validation.json" ]] || { printf 'No production validation receipt yet; await the hourly audit.\n' >&2;return 1; };cat "$STATE_DIR/receipts/production-validation.json";return;;
      --explain-download) [[ -n "${2:-}" ]] || return 2;ae_explain_download "${MEDIA_HEALTH_STATE_DIR:-/mnt/vault/cloud/logs/script/media_health_monitor}/state/policy-actions.json" "$2";return $?;;
      --explain) ae_explain_work "$STATE_DIR/reports/overdue-work.json" "${2:-}";return $?;;
      --overdue) [[ -f "$STATE_DIR/reports/overdue-work.json" && ! -L "$STATE_DIR/reports/overdue-work.json" ]] || { printf 'No overdue-work view yet; await the next hourly audit.\n' >&2;return 1; };cat "$STATE_DIR/reports/overdue-work.json";return;; --version) printf 'backup_health_audit.sh %s\n' "$SCRIPT_VERSION"; return;; --help) printf 'Usage: bash script [--overdue|--explain [SCRIPT]|--production-validation|--help|--version]\n--explain-download ID: explain exact policy/cleanup handoff from saved state; read-only.\n--explain [SCRIPT]: explain saved work, proof scope, blocker and next retry; read-only.\n--overdue: print the last common work/freshness view, without probes or mutations.\n--production-validation: print saved release execution, appdata-retention and real baseline integrity validation; no jobs started.\nHourly backup freshness/runtime audit; never wakes ISS or starts backups.\nStorage-layout documentation is maintained in GitHub: docs/state-file-layout.md.\n'; return;; '') ;; *) return 2;; esac
    for command in jq php flock timeout date find stat sha256sum; do command -v "$command" >/dev/null || return 1; done
    if ! mountpoint -q /mnt/vault; then printf 'Vault unavailable; no shadow audit state created.\n' >&2; return 1; fi
    usr_ops_storage_prepare "$STATE_DIR" || return 1
    mkdir -p "$STATE_DIR" "$STATUS_DIR" || return 1
    exec 9>"$STATE_DIR/audit.lock" || return 1
    flock -n 9 || return 0
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 1
    flock -s -n "$export_fd" || return 0
    usr_run_log_start "$STATE_DIR" || return 1
    trap '[[ -z "${AUDIT_CATALOG_FILE:-}" ]] || rm -f -- "$AUDIT_CATALOG_FILE"; [[ -z "${AUDIT_EXECUTION_SNAPSHOT:-}" ]] || rm -f -- "$AUDIT_EXECUTION_SNAPSHOT"' EXIT
    local previous='' last=0 fingerprint temp status=OK importance=normal body notification=suppressed_healthy
    audit_runtime; audit_deployed_code; audit_restore_coverage; audit_ram_archive_payloads; usr_ops_retry_deliveries || true; audit_script_executions; audit_backups; audit_production_validation || finding 'Production validation evidence could not be published; previous record retained'; audit_recovery_inventory; audit_disk_health_monitor; audit_media_integrity_monitor; audit_media_coordination; audit_update_coordinator
    local retirement_note
    if retirement_note=$(ow_retire_derived);then audit_log "$retirement_note";else finding 'Derived-data retirement could not be verified; files retained';fi
    audit_overdue_work_view || finding 'Common overdue-work view could not be published; individual producer evidence retained'
    fingerprint=$(printf '%s\n' "${FINDINGS[@]}" | sort | sha256sum | awk '{print $1}')
    if [[ -f "$STATE_DIR/state/state.json" ]]; then
        jq -e '.fingerprint|type=="string"' "$STATE_DIR/state/state.json" >/dev/null || { printf 'Invalid audit state preserved.\n' >&2; return 1; }
        previous=$(jq -r .fingerprint "$STATE_DIR/state/state.json"); last=$(jq -r '.notifiedAt // 0' "$STATE_DIR/state/state.json")
        [[ "$last" =~ ^[0-9]+$ ]] || return 1
    fi
    if (( ${#FINDINGS[@]}>0 )); then status=WARNING; importance=warning; fi
    body=$(audit_render_report "$status") || return 1
    [[ "$status" == OK ]] || notification=suppressed_unchanged
    if audit_notification_due "$status" "$fingerprint" "$previous" "$last";then
        if [[ ! -x "$NOTIFY_BIN" ]] || ! USR_REPORT_FILE="$STATE_DIR/reports/latest-report.txt" usr_ops_notify timeout 30 "$NOTIFY_BIN" -i "$importance" -s 'Backup Health Audit' -d "Backup audit: $status" -m "$body"; then
            printf 'Audit notification failed; transition remains pending.\n' >&2; return 1
        fi
        last=$NOW;notification=sent
    fi
    temp=$(mktemp "$STATE_DIR/.state.XXXXXX") || return 1
    jq -n --arg fingerprint "$fingerprint" --argjson notifiedAt "$last" --arg notification "$notification" --argjson epoch "$NOW" '{fingerprint:$fingerprint,notifiedAt:$notifiedAt,epoch:$epoch,notification:$notification}' >"$temp" && mv "$temp" "$STATE_DIR/state/state.json" || return 1
    temp=$(mktemp "$STATUS_DIR/.backup-audit.XXXXXX") || return 1
    jq -n --arg name backup_health_audit --arg status "$status" --arg summary "$body" --arg version "$PLATFORM_VERSION" --argjson safe "$RUNTIME_SAFE" --arg notification "$notification" --argjson evidence "$(printf '%s\n' "${BACKUP_EVIDENCE[@]}"|jq -sc '.')" --argjson epoch "$NOW" '{name:$name,status:$status,summary:$summary,platformVersion:$version,runtimeCapabilitiesPassed:$safe,epoch:$epoch,notification:$notification,backupEvidence:$evidence}' >"$temp" && mv "$temp" "$STATUS_DIR/backup_health_audit.json" || return 1
    audit_log "Audit complete: $status; findings=${#FINDINGS[@]}; platform=$PLATFORM_VERSION; notification=$notification"
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi

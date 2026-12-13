#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly VERSION="3.9.1"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'media_plex_dbrepair.sh %s\n' "$VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Check and maintain databases for discovered installed Plex containers.
# WORKFLOW: Validate DBRepair; journal original container state; run checks/maintenance; restore
#   availability; record verified outcomes.
# SAFETY LIMITS: Preserve interrupted-operation recovery and original container state; ambiguous
#   output does not prove repair or recovery.
# COORDINATION: Publish maintenance leases for backups, Docker watchdog and updates; delegate
#   weekly maintenance evidence to media_stack_report.
# LOGGING: logs/current.log plus compressed logs/archive/; latest five runs total.
# REFERENCE: docs/script-reference-map.md links CLI commands, settings and workflows.
# END CURRENT OPERATIONAL PURPOSE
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
clearLog=true

###############################################################################
# Plex DBRepair Scheduler Wrapper
#
# Unraid 7.4-focused scheduler for the current standalone DBRepair executable.
# It verifies the official GitHub release, stages updates safely inside each
# Plex Docker container, runs unattended maintenance, restores the container's
# original state, records a structured receipt, and sends one operational
# grouped notification only when something changed or needs attention.
###############################################################################

# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="media_plex_dbrepair"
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

# BEGIN MEDIA NOTIFICATION PRESENTATION
# Presentation only. Delivery, severity, journals and automation remain producer-owned.
media_ops_notify() {
    local -a media_args=("$@")
    local i media_index=-1 media_importance=normal media_summary='' media_message='' media_rendered
    for ((i=0;i<${#media_args[@]};i++));do
      case "${media_args[$i]}" in
        -i) media_importance="${media_args[$((i+1))]:-normal}";;
        -d) media_summary="${media_args[$((i+1))]:-}";;
        -m) media_index=$((i+1));media_message="${media_args[$media_index]:-}";;
      esac
    done
    # Modern issue pages and intentionally complete weekly chunks already have
    # their own semantic renderer. Never truncate or reinterpret those bodies.
    if [[ "$media_message" != *'Finding:'* || "$media_message" != *'Recommended next step:'* ]] &&
       [[ "$media_message" != *$'\n  Findings:'* || "$media_message" != *$'\n  Next step:'* ]] &&
       [[ "$media_message" != 'MEDIA CLEANUP REPORT'* && "$media_message" != 'MEDIA INTEGRITY REPORT'* && "$media_message" != 'Updates in this email:'* && "$media_message" != 'MEDIA STACK WEEKLY REVIEW'* ]];then
      media_rendered=$(jq -nr --arg profile "${OPS_SCRIPT_ID:-media}" --arg importance "$media_importance" --arg summary "$media_summary" --arg raw "$media_message" '
        def short($n): if length>$n then .[0:$n]+"…" else . end;
        ($raw|split("\n")|map(select(length>0))) as $lines |
        ($lines|map(select(test("^(Action:|Recovery:|No .* (started|performed|changed)|.* (preserved|retained|restored|skipped|not attempted))";"i")))|.[0:3]|join(" ")) as $actions |
        "Finding: "+($summary|short(220))+"\n"+($raw|short(1000))+
        "\nAction taken: "+(if $actions!="" then ($actions|short(500)) else "No additional corrective action is asserted by this notice." end)+
        "\nRecommended next step: "+(if $importance=="normal" then "No intervention indicated unless a pending condition is listed above."
          elif $profile=="media_cleanup" then "Review the stated blocker; the next daily run retries eligible work."
          elif $profile=="media_integrity_audit" then "Review the verifier/storage evidence; an unverified check alone does not authorize replacement."
          elif $profile=="media_plex_dbrepair" then "Review the database result and final Plex/container state before another maintenance attempt."
          else "Review the affected application or workflow and its stated blocker." end)') || media_rendered="$media_message"
      if ((media_index>=0));then media_args[$media_index]="$media_rendered";else media_args+=(-m "$media_rendered");fi
    fi
    usr_ops_notify "${media_args[@]}"
}

# A central cleanup event remains an exact independent journal/delivery record.
# This renderer does not merge identities or infer that deferred work succeeded.
# END MEDIA NOTIFICATION PRESENTATION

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
# BEGIN MEDIA PLEX INVENTORY
# Read-only complete Docker inventory. Private Docker environment is never saved.
# Explicit exclusions are policy; removal/rename of a Plex instance needs no edit.
media_plex_inventory() {
    local root="${TMP_DIR:-${RUNTIME_DIR:-/tmp}}" before after inspect tmp id
    local -a ids=()
    MEDIA_PLEX_NAMES=()
    tmp=$(mktemp -d "$root/.plex-inventory.XXXXXX") || return 1
    before=$(timeout 10 docker ps -aq --no-trunc) || { rm -rf "$tmp";return 1; }
    if [[ -n "$before" ]];then
        mapfile -t ids <<<"$before"
        ((${#ids[@]}<=256)) || { rm -rf "$tmp";return 1; }
        timeout 15 docker inspect "${ids[@]}" | jq -ce '[.[]|{Id,Name,Image:.Config.Image,labels:(.Config.Labels // {}),mounts:[.Mounts[]?|{Destination,Type}]}]' >"$tmp/inventory" || { rm -rf "$tmp";return 1; }
        printf '%s\n' "$before" >"$tmp/ids"
        jq -e --rawfile ids "$tmp/ids" --argjson expected "${#ids[@]}" 'length==$expected and ([.[].Id]|unique|length)==$expected and all(.[];(.Id as $id|$ids|split("\n")|index($id)!=null) and (.Id|type)=="string" and (.Name|type)=="string" and (.Image|type)=="string")' "$tmp/inventory" >/dev/null || { rm -rf "$tmp";return 1; }
    else printf '[]' >"$tmp/inventory";fi
    after=$(timeout 10 docker ps -aq --no-trunc) || { rm -rf "$tmp";return 1; }
    [[ $(printf '%s\n' "$before"|sort) == "$(printf '%s\n' "$after"|sort)" ]] || { rm -rf "$tmp";return 1; }
    jq -r '.[]|select((.Image|test("(^|/)(plex|plexmediaserver|pms-docker)(:|@|$)";"i")) or .labels["unraid.media.plex"]=="true")|select(any(.mounts[];.Destination=="/config" and .Type=="bind"))|.Name|ltrimstr("/")' "$tmp/inventory" >"$tmp/names" || { rm -rf "$tmp";return 1; }
    while IFS= read -r id;do
        [[ "$id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || { rm -rf "$tmp";return 1; }
        local skip=false excluded
        for excluded in "${PLEX_EXCLUDED_CONTAINERS[@]}";do [[ "$id" != "$excluded" ]] || skip=true;done
        [[ "$skip" == true ]] || MEDIA_PLEX_NAMES+=("$id")
    done <"$tmp/names"
    rm -rf "$tmp"
}
# END MEDIA PLEX INVENTORY

# BEGIN SCHEDULED EXECUTION SUPERVISOR
if [[ "${BASH_SOURCE[0]}" == "$0" && $# == 0 && "${USR_OPS_SUPERVISED:-}" != "$OPS_SCRIPT_ID" ]];then
    usr_ops_supervise "$0";exit $?
fi
# END SCHEDULED EXECUTION SUPERVISOR
set -uo pipefail


###############################################################################
# CONFIGURATION
###############################################################################

CONTAINERS=()
PLEX_EXCLUDED_CONTAINERS=()

DBREPAIR_INSTALL_DIR="/config/DBRepair"
DBREPAIR_PATH="${DBREPAIR_INSTALL_DIR}/DBRepair"
DBREPAIR_PREVIOUS_PATH="${DBREPAIR_INSTALL_DIR}/DBRepair.previous"
DBREPAIR_ARGS=("automatic" "exit")
DBREPAIR_TIMEOUT_SECONDS=14400

GITHUB_RELEASE_API="https://api.github.com/repos/ChuckPa/DBRepair/releases/latest"
GITHUB_API_ACCEPT="application/vnd.github+json"

LOG_DIR="/mnt/vault/cloud/logs/script/media_plex_dbrepair"
LOG_FILE="$LOG_DIR/logs/current.log"
LOG_MAX_BYTES=$((2 * 1024 * 1024))

REPORT_DIR="${LOG_DIR}/reports"
REPORT_RETENTION_DAYS=180
NOTIFICATION_STATE_FILE="$LOG_DIR/state/notification-state.json"
NOTIFY_BIN="/usr/local/emhttp/webGui/scripts/notify"

STATUS_DIR="/mnt/vault/cloud/logs/script/user_scripts_status"
LOCK_FILE="/run/media_plex_dbrepair.lock"
DOCKER_MAINTENANCE_DIR="${DOCKER_MAINTENANCE_DIR:-/run/docker-service-maintenance}"
ACTIVE_MAINTENANCE_CONTAINER=""

CONTAINER_START_TIMEOUT_SECONDS=90
PLEX_START_TIMEOUT_SECONDS=90

###############################################################################
# RUNTIME
###############################################################################

START_EPOCH="$(date +%s)"
RUN_STAMP="$(date '+%Y%m%d_%H%M%S')_$$"
RUNTIME_DIR=""
RUN_REPORT_FILE=""

DOWNLOAD_READY=0
LATEST_VERSION=""
LATEST_ASSET_NAME=""
LATEST_ASSET_DIGEST=""
STAGED_BINARY=""
UPDATE_STATE="not-checked"
UPDATE_DETAIL="Not performed."
HOST_PACKAGE_ARCH=""

WARNING_COUNT=0
ERROR_COUNT=0
NOTIFICATION_FAILED=0

CONTAINERS_PROCESSED=0
CONTAINERS_SUCCESSFUL=0
CONTAINERS_FAILED=0
CONTAINERS_REPAIRED=0
CONTAINERS_HEALTHY=0
CONTAINERS_UPDATED=0
CONTAINERS_TEMP_STARTED=0
CONTAINERS_RECOVERED=0

RUN_HAS_REPAIR=0
RUN_HAS_ISSUE=0
RUN_HIGHEST_SEVERITY="normal"
GLOBAL_ISSUE_KEY=""

declare -a RESULT_ORDER=()
declare -A RESULT_CLASS=()
declare -A RESULT_FINDING=()
declare -A RESULT_ACTION=()
declare -A RESULT_FINAL_STATE=()
declare -A RESULT_VERSION=()
declare -A RESULT_RC=()
declare -A RESULT_DETAILS=()
declare -A RESULT_UPDATE=()

###############################################################################
# GENERAL HELPERS
###############################################################################

timestamp() {
    date '+%Y-%m-%d %H:%M:%S'
}

log() {
    local level="$1"
    shift
    if [[ "${USR_RUN_LOG_STARTED:-false}" != true ]];then usr_ops_log_line "$level" MAIN "$*";return;fi
    usr_ops_log_line "$level" MAIN "$*" | tee -a "$LOG_FILE"
    usr_run_log_bound "$LOG_FILE" "$LOG_MAX_BYTES"
}

warn() {
    log WARN "$*"
    WARNING_COUNT=$((WARNING_COUNT + 1))
    RUN_HAS_ISSUE=1
    GLOBAL_ISSUE_KEY+="warning:$*;"
    raise_severity warning
}

error() {
    log ERROR "$*" >&2
    ERROR_COUNT=$((ERROR_COUNT + 1))
    RUN_HAS_ISSUE=1
    GLOBAL_ISSUE_KEY+="error:$*;"
    raise_severity alert
}

human_duration() {
    local seconds="${1:-0}"
    printf '%dh:%02dm:%02ds' \
        $((seconds / 3600)) \
        $(((seconds % 3600) / 60)) \
        $((seconds % 60))
}

severity_rank() {
    case "$1" in
        alert) printf '3' ;;
        warning) printf '2' ;;
        *) printf '1' ;;
    esac
}

raise_severity() {
    local proposed="$1"
    if (( $(severity_rank "$proposed") > $(severity_rank "$RUN_HIGHEST_SEVERITY") )); then
        RUN_HIGHEST_SEVERITY="$proposed"
    fi
}

safe_name() {
    printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_'
}

map_linux_arch() {
    case "$1" in
        x86_64|amd64) printf 'x86_64' ;;
        aarch64|arm64) printf 'arm64' ;;
        armv7l|armv7|armhf) printf 'arm32' ;;
        *) return 1 ;;
    esac
}

extract_version() {
    grep -Eo '[0-9]{2}\.[0-9]{2}\.[0-9]+' | awk 'NR == 1 {print; exit}'
}

cleanup() {
    local rc=$?
    if [[ -n "$ACTIVE_MAINTENANCE_CONTAINER" ]]; then
        rm -f -- "$DOCKER_MAINTENANCE_DIR/$ACTIVE_MAINTENANCE_CONTAINER.dbrepair.json"
    fi
    if [[ -n "$RUNTIME_DIR" && "$RUNTIME_DIR" == /tmp/media_plex_dbrepair.* ]]; then
        rm -rf -- "$RUNTIME_DIR"
    fi
    trap - EXIT
    exit "$rc"
}

notify_unraid() {
    local importance="$1" description="$2" message="$3"
    if [[ ! -x "$NOTIFY_BIN" ]]; then
        error "Unraid notification command is unavailable: $NOTIFY_BIN"
        NOTIFICATION_FAILED=1
        return 1
    fi
    if ! USR_REPORT_FILE="${RUN_REPORT_FILE:-}" media_ops_notify "$NOTIFY_BIN" \
        -i "$importance" \
        -s "Media Plex DBRepair" \
        -d "$description" \
        -m "$message" \
        >/dev/null 2>&1; then
        error "Unraid notification command failed"
        NOTIFICATION_FAILED=1
        return 1
    fi
}

###############################################################################
# LOGS, REPORTS, AND STATUS
###############################################################################





prune_reports() {
    local report removed=0
    mkdir -p -- "$REPORT_DIR" || return 1
    while IFS= read -r -d '' report; do
        [[ "$report" == "$REPORT_DIR"/media_plex_dbrepair-*.txt ]] || continue
        rm -f -- "$report" "$report.details.json" || return 1
        removed=$((removed + 1))
    done < <(
        find "$REPORT_DIR" -mindepth 1 -maxdepth 1 -type f \
            -name 'media_plex_dbrepair-*.txt' \
            -mtime "+${REPORT_RETENTION_DAYS}" -print0 2>/dev/null
    )
    (( removed == 0 )) || log INFO "Removed $removed DBRepair report(s) older than $REPORT_RETENTION_DAYS days"
}

write_status_receipt() {
    local status="$1" summary="$2" now tmp detail=""
    now="$(date +%s)"
    mkdir -p -- "$STATUS_DIR" 2>/dev/null || return 0
    tmp="$(mktemp "${STATUS_DIR}/.media_plex_dbrepair.XXXXXX")" || return 0
    (( ${#RESULT_ORDER[@]}==0 )) || detail="$(build_notification_text)"
    if jq -n \
        --arg detail "${detail:0:12000}" \
        --arg name "media_plex_dbrepair" \
        --arg status "$status" \
        --arg summary "$summary" \
        --arg log "$LOG_FILE" \
        --arg report "$RUN_REPORT_FILE" \
        --argjson epoch "$now" \
        --argjson duration "$((now - START_EPOCH))" \
        '{name:$name,status:$status,summary:$summary,details:$detail,log:$log,report:$report,epoch:$epoch,duration_seconds:$duration}' \
        >"$tmp"; then
        mv -f -- "$tmp" "${STATUS_DIR}/media_plex_dbrepair.json"
    else
        rm -f -- "$tmp"
    fi
}

###############################################################################
# VALIDATION AND LOCKING
###############################################################################

require_commands() {
    local command missing=0
    for command in awk cat chmod date docker find flock grep jq mkdir mktemp \
        mv rm sed sha256sum stat tee timeout tr uname; do
        if ! command -v "$command" >/dev/null 2>&1; then
            printf '%s [ERROR] [DBREPAIR] Required command not found: %s\n' \
                "$(timestamp)" "$command" >&2
            missing=1
        fi
    done
    (( missing == 0 ))
}

validate_configuration() {
    [[ "$DBREPAIR_INSTALL_DIR" == /config/* &&
       "$DBREPAIR_INSTALL_DIR" != *$'\n'* ]] || {
        error "DBREPAIR_INSTALL_DIR must be a safe path below /config"
        return 1
    }
    [[ "$DBREPAIR_PATH" == "$DBREPAIR_INSTALL_DIR"/* ]] || return 1
    [[ "$DBREPAIR_TIMEOUT_SECONDS" =~ ^[1-9][0-9]*$ ]] || return 1
    [[ "$REPORT_RETENTION_DAYS" =~ ^[1-9][0-9]*$ ]] || return 1
    [[ "$CONTAINER_START_TIMEOUT_SECONDS" =~ ^[1-9][0-9]*$ ]] || return 1
    [[ "$PLEX_START_TIMEOUT_SECONDS" =~ ^[1-9][0-9]*$ ]] || return 1
    docker info >/dev/null 2>&1 || {
        error "Docker is unavailable or the Unraid Docker service is not running"
        return 1
    }
}

acquire_lock() {
    exec 9>"$LOCK_FILE"
    if ! flock -n 9; then
        log INFO "Another Plex DBRepair run is active; exiting"
        return 1
    fi
}

###############################################################################
# OFFICIAL RELEASE DISCOVERY AND VERIFICATION
###############################################################################

release_fallback() {
    local message="$1"
    DOWNLOAD_READY=0
    UPDATE_STATE="fallback-existing"
    UPDATE_DETAIL="$message; fallback policy: use validated installed executables"
    RUN_HAS_ISSUE=1
    GLOBAL_ISSUE_KEY+="release-fallback;"
    raise_severity warning
    warn "$UPDATE_DETAIL"
}

prepare_latest_release() {
    local release_json asset_row asset_url asset_size expected_digest
    local actual_size actual_digest version_output

    if ! command -v curl >/dev/null 2>&1 ||
       ! command -v unzip >/dev/null 2>&1; then
        release_fallback "curl or unzip is unavailable for DBRepair updates"
        return 0
    fi

    HOST_PACKAGE_ARCH="$(map_linux_arch "$(uname -m 2>/dev/null || true)" || true)"
    if [[ -z "$HOST_PACKAGE_ARCH" ]]; then
        release_fallback "Unsupported Unraid host architecture: $(uname -m 2>/dev/null || printf unknown)"
        return 0
    fi

    release_json="${RUNTIME_DIR}/release.json"
    if ! curl --fail --silent --show-error --location \
        --retry 2 --retry-delay 2 --connect-timeout 15 --max-time 90 \
        -H "Accept: ${GITHUB_API_ACCEPT}" \
        "$GITHUB_RELEASE_API" -o "$release_json"; then
        release_fallback "Could not query the official DBRepair release"
        return 0
    fi

    LATEST_VERSION="$(jq -r '.tag_name // ""' "$release_json" | sed 's/^v//')"
    asset_row="$(jq -r --arg suffix "-Linux-${HOST_PACKAGE_ARCH}.zip" '
        .assets[]?
        | select(.name | endswith($suffix))
        | [.name, .browser_download_url, (.digest // ""), (.size | tostring)]
        | @tsv
    ' "$release_json" | awk 'NR == 1 {print; exit}')"
    IFS=$'\t' read -r LATEST_ASSET_NAME asset_url LATEST_ASSET_DIGEST asset_size \
        <<<"$asset_row"

    if ! [[ "$LATEST_VERSION" =~ ^[0-9]{2}\.[0-9]{2}\.[0-9]+$ ]] ||
       ! [[ "$LATEST_ASSET_NAME" =~ ^DBRepair-[A-Za-z0-9._-]+-Linux-${HOST_PACKAGE_ARCH}\.zip$ ]] ||
       [[ "$asset_url" != https://github.com/ChuckPa/DBRepair/releases/* ]] ||
       [[ "$LATEST_ASSET_DIGEST" != sha256:* ]] ||
       ! [[ "$asset_size" =~ ^[1-9][0-9]*$ ]]; then
        release_fallback "The official release metadata was incomplete or unsafe"
        return 0
    fi

    expected_digest="${LATEST_ASSET_DIGEST#sha256:}"
    [[ "$expected_digest" =~ ^[[:xdigit:]]{64}$ ]] || {
        release_fallback "The official release did not provide a valid SHA-256 digest"
        return 0
    }

    log INFO "Downloading official DBRepair ${LATEST_VERSION} package for Linux ${HOST_PACKAGE_ARCH}"
    if ! curl --fail --silent --show-error --location \
        --retry 2 --retry-delay 2 --connect-timeout 15 --max-time 300 \
        "$asset_url" -o "${RUNTIME_DIR}/${LATEST_ASSET_NAME}"; then
        release_fallback "DBRepair ${LATEST_VERSION} download failed"
        return 0
    fi

    actual_size="$(stat -c '%s' "${RUNTIME_DIR}/${LATEST_ASSET_NAME}" 2>/dev/null || printf 0)"
    actual_digest="$(sha256sum -- "${RUNTIME_DIR}/${LATEST_ASSET_NAME}" | awk '{print $1}')"
    if [[ "$actual_size" != "$asset_size" || "$actual_digest" != "$expected_digest" ]]; then
        release_fallback "DBRepair ${LATEST_VERSION} package size or SHA-256 verification failed"
        return 0
    fi
    if ! unzip -tq "${RUNTIME_DIR}/${LATEST_ASSET_NAME}" >/dev/null 2>&1; then
        release_fallback "DBRepair ${LATEST_VERSION} ZIP validation failed"
        return 0
    fi

    mkdir -p -- "${RUNTIME_DIR}/release" || return 1
    if ! unzip -q "${RUNTIME_DIR}/${LATEST_ASSET_NAME}" DBRepair \
        -d "${RUNTIME_DIR}/release"; then
        release_fallback "DBRepair ${LATEST_VERSION} executable could not be extracted"
        return 0
    fi
    STAGED_BINARY="${RUNTIME_DIR}/release/DBRepair"
    chmod 0755 "$STAGED_BINARY" || {
        release_fallback "DBRepair ${LATEST_VERSION} executable could not be enabled"
        return 0
    }

    if ! version_output="$(
        cd "${RUNTIME_DIR}/release" && timeout 30 ./DBRepair --version 2>&1
    )" ||
       [[ "$(printf '%s\n' "$version_output" | extract_version)" != "$LATEST_VERSION" ]]; then
        release_fallback "The downloaded DBRepair executable failed its version test"
        return 0
    fi

    DOWNLOAD_READY=1
    UPDATE_STATE="verified-latest"
    UPDATE_DETAIL="Official DBRepair ${LATEST_VERSION} package passed size, SHA-256, ZIP and executable checks"
    log INFO "$UPDATE_DETAIL"
}

###############################################################################
# DOCKER AND DBREPAIR INSTALLATION
###############################################################################

container_exists() {
    docker inspect "$1" >/dev/null 2>&1
}

container_is_running() {
    [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null || true)" == true ]]
}

wait_container_running() {
    local container="$1" deadline=$((SECONDS + CONTAINER_START_TIMEOUT_SECONDS))
    while (( SECONDS < deadline )); do
        container_is_running "$container" && return 0
        sleep 2
    done
    return 1
}

plex_process_running() {
    local processes
    processes="$(docker top "$1" -eo args 2>/dev/null || docker top "$1" 2>/dev/null)" || return 1
    grep -Fq 'Plex Media Server' <<<"$processes"
}

wait_plex_process() {
    local container="$1" deadline=$((SECONDS + PLEX_START_TIMEOUT_SECONDS))
    while (( SECONDS < deadline )); do
        plex_process_running "$container" && return 0
        sleep 3
    done
    return 1
}

read_container_tool_version() {
    local container="$1" path="$2" output
    output="$(docker exec -u 0 -w "$DBREPAIR_INSTALL_DIR" \
        "$container" "$path" --version 2>&1)" || return 1
    printf '%s\n' "$output" | extract_version
}

install_or_resolve_dbrepair() {
    local container="$1" container_arch current_version staged_version
    local staged_path="${DBREPAIR_PATH}.new"

    RESULT_UPDATE["$container"]=""
    docker exec -u 0 "$container" mkdir -p "$DBREPAIR_INSTALL_DIR" \
        >/dev/null 2>&1 || {
        RESULT_UPDATE["$container"]="Installation directory creation failed: $DBREPAIR_INSTALL_DIR"
        return 1
    }

    current_version="$(read_container_tool_version "$container" "$DBREPAIR_PATH" || true)"

    if (( DOWNLOAD_READY == 1 )); then
        container_arch="$(docker exec -u 0 "$container" uname -m 2>/dev/null || true)"
        container_arch="$(map_linux_arch "$container_arch" || true)"
        if [[ "$container_arch" != "$HOST_PACKAGE_ARCH" ]]; then
            RESULT_UPDATE["$container"]="Container architecture does not match the verified ${HOST_PACKAGE_ARCH} package"
        elif [[ "$current_version" == "$LATEST_VERSION" ]]; then
            RESULT_UPDATE["$container"]="DBRepair ${current_version} current; update not required"
        elif docker cp "$STAGED_BINARY" "$container:$staged_path" >/dev/null 2>&1 &&
             docker exec -u 0 "$container" chmod 0755 "$staged_path" >/dev/null 2>&1; then
            staged_version="$(read_container_tool_version "$container" "$staged_path" || true)"
            if [[ "$staged_version" == "$LATEST_VERSION" ]] &&
               docker exec -u 0 "$container" sh -c '
                   set -e
                   target="$1"
                   previous="$2"
                   staged="$3"
                   if [ -e "$target" ]; then cp -f "$target" "$previous"; fi
                   mv -f "$staged" "$target"
               ' sh "$DBREPAIR_PATH" "$DBREPAIR_PREVIOUS_PATH" "$staged_path" \
               >/dev/null 2>&1; then
                current_version="$staged_version"
                CONTAINERS_UPDATED=$((CONTAINERS_UPDATED + 1))
                RESULT_UPDATE["$container"]="Installed verified DBRepair ${current_version}"
                log INFO "[$container] Installed verified DBRepair ${current_version}"
            else
                docker exec -u 0 "$container" rm -f "$staged_path" >/dev/null 2>&1 || true
                RESULT_UPDATE["$container"]="Verified release could not replace the existing executable; existing copy retained"
            fi
        else
            docker exec -u 0 "$container" rm -f "$staged_path" >/dev/null 2>&1 || true
            RESULT_UPDATE["$container"]="Verified release could not be copied into the container; existing copy retained"
        fi
    else
        RESULT_UPDATE["$container"]="$UPDATE_DETAIL"
    fi

    case "${RESULT_UPDATE[$container]}" in
        *"could not"*|*"does not match"*|*"retained"*)
            warn "[$container] ${RESULT_UPDATE[$container]}"
            RUN_HAS_ISSUE=1
            GLOBAL_ISSUE_KEY+="${container}-update-fallback;"
            raise_severity warning
            ;;
    esac

    current_version="$(read_container_tool_version "$container" "$DBREPAIR_PATH" || true)"
    if [[ -z "$current_version" ]]; then
        RESULT_UPDATE["$container"]+="; no usable current DBRepair executable is installed"
        return 1
    fi



    RESULT_VERSION["$container"]="$current_version"
    return 0
}

###############################################################################
# OUTPUT CLASSIFICATION
###############################################################################

# Keep recognition and notification excerpts on the same input. Exclude only
# known routine progress/clean-result lines; preserve unknown messages and
# explicit WARNING/ERROR lines for review. Strip ANSI escapes before matching.
classification_output() {
    sed -E $'s/\033\\[[0-9;]*[[:alpha:]]//g' "$1" |
        awk '{
            line = $0
            sub(/^[[:space:]]*\[[0-9][0-9][0-9][0-9]-[^]]*\][[:space:]]*/, "", line)
            sub(/^[[:space:]]*/, "", line)
            sub(/[[:space:]]*$/, "", line)
            normalized = tolower(line)
            if (normalized ~ /^checking (main|blobs) (db|database) for orphaned media items[.]*$/) next
            if (normalized ~ /^(no|0) orphaned media items found[.]*$/) next
            print $0
        }'
}

output_has() {
    local file="$1" expression="$2"
    # Drain the stream to avoid SIGPIPE under pipefail for large tool output.
    classification_output "$file" | grep -Ei -- "$expression" >/dev/null
}

extract_notable_output() {
    local file="$1"
    classification_output "$file" |
        grep -Ei 'NOTICE|WARNING|ERROR|FAIL|damaged|unrecoverable|requires repair|ghost entr|NULL title|orphan|revert|rollback' |
        sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' |
        awk 'NF && !seen[$0]++ {print "- " $0; count++} count >= 8 {exit}' || true
}

classify_container_output() {
    local container="$1" output_file="$2" rc="$3"
    local main_ok=0 blobs_ok=0 damage=0 fts=0 bloat=0 ghost=0 orphan=0
    local promoted=0 rebuilt=0 unrecoverable=0 reverted=0 notices=0 details=""

    output_has "$output_file" 'Main([[:space:]]+Database|[[:space:]]+DB)[[:space:]]+is[[:space:]]+OK' && main_ok=1
    output_has "$output_file" 'Blobs([[:space:]]+Database|[[:space:]]+DB)[[:space:]]+is[[:space:]]+OK' && blobs_ok=1
    output_has "$output_file" 'damaged|malformed|corrupt|requires repair' && damage=1
    output_has "$output_file" 'FTS.*(damaged|corrupt)|search index.*(damaged|corrupt)' && fts=1
    output_has "$output_file" 'is[[:space:]]+bloated|database bloat|[1-9][0-9]*(\.[0-9]+)?% fragmented|requires.*(deflate|optimization)' && bloat=1
    output_has "$output_file" 'ghost entr|NULL title' && ghost=1
    output_has "$output_file" 'orphan|not connected to their parent' && orphan=1
    output_has "$output_file" 'Swap complete|Live databases updated|Making DB.*active' && promoted=1
    output_has "$output_file" 'rebuild and verification complete' && rebuilt=1
    output_has "$output_file" 'unrecoverable|use .*Replace|cannot be repaired|unable to recover' && unrecoverable=1
    output_has "$output_file" 'revert.*(complete|successful|prior)|restor.*prior.*database|rollback.*(complete|successful)' && reverted=1
    output_has "$output_file" 'NOTICE|WARNING' && notices=1

    details="$(extract_notable_output "$output_file")"
    RESULT_DETAILS["$container"]="$details"
    RESULT_RC["$container"]="$rc"

    if (( unrecoverable == 1 )); then
        RESULT_CLASS["$container"]="UNRECOVERABLE"
        RESULT_FINDING["$container"]="Unrecoverable database corruption reported."
        RESULT_ACTION["$container"]="Verified replacement not confirmed. Manual recovery required: DBRepair Replace with a verified Plex database backup."
        RUN_HAS_ISSUE=1
        raise_severity alert
        return 0
    fi

    if (( rc != 0 )); then
        RESULT_CLASS["$container"]="FAILED"
        if (( rc == 124 )); then
            RESULT_FINDING["$container"]="Maintenance timeout exceeded (${DBREPAIR_TIMEOUT_SECONDS}s)."
        elif (( damage == 1 )); then
            RESULT_FINDING["$container"]="Database corruption reported; maintenance exited with code ${rc}."
        else
            RESULT_FINDING["$container"]="Automatic maintenance failed (exit code ${rc})."
        fi
        if (( promoted == 1 && reverted == 1 )); then
            RESULT_ACTION["$container"]="Database activation followed by reported rollback to prior databases. Verify rollback in DBRepair.log."
        elif (( promoted == 1 )); then
            RESULT_ACTION["$container"]="Database activation reported before failure; final database state unverified. Inspect DBRepair.log."
        else
            RESULT_ACTION["$container"]="Database replacement not reported. Service recovery status follows below."
        fi
        RUN_HAS_ISSUE=1
        raise_severity alert
        return 0
    fi

    if (( promoted == 1 && rebuilt == 1 )); then
        RESULT_CLASS["$container"]="REPAIRED"
        RESULT_FINDING["$container"]="Database rebuild and activation confirmed."
        [[ $fts -eq 0 ]] || RESULT_FINDING["$container"]+=" Search-index corruption detected."
        [[ $bloat -eq 0 ]] || RESULT_FINDING["$container"]+=" Fragmentation or database bloat detected."
        [[ $ghost -eq 0 ]] || RESULT_FINDING["$container"]+=" Ghost or invalid-title records detected."
        RESULT_ACTION["$container"]="Main and blobs databases rebuilt, verified, and activated."
        RUN_HAS_REPAIR=1
        CONTAINERS_REPAIRED=$((CONTAINERS_REPAIRED + 1))
        if (( notices == 1 || orphan == 1 )); then
            RESULT_CLASS["$container"]="WARNING"
            (( orphan == 0 )) || RESULT_FINDING["$container"]+=" Orphaned media records detected."
            RESULT_ACTION["$container"]+=" Additional findings require diagnostic review."
            RUN_HAS_ISSUE=1
            raise_severity warning
        fi
        return 0
    fi

    if (( main_ok == 1 && blobs_ok == 1 && damage == 0 )); then
        RESULT_CLASS["$container"]="HEALTHY"
        RESULT_FINDING["$container"]="Main OK; Blobs OK."
        RESULT_ACTION["$container"]="No repair required."
        CONTAINERS_HEALTHY=$((CONTAINERS_HEALTHY + 1))
        if (( notices == 1 || orphan == 1 )); then
            RESULT_CLASS["$container"]="WARNING"
            (( orphan == 0 )) || RESULT_FINDING["$container"]+=" Orphaned media records detected."
            RESULT_ACTION["$container"]="Advisory correction unverified; inspect diagnostics and DBRepair.log."
            RUN_HAS_ISSUE=1
            raise_severity warning
        fi
        return 0
    fi

    if (( damage == 1 )); then
        RESULT_CLASS["$container"]="WARNING"
        RESULT_FINDING["$container"]="Database damage detected; verified repair activation not confirmed."
        RESULT_ACTION["$container"]="Database replacement unverified. Inspect DBRepair.log before manual recovery."
    else
        RESULT_CLASS["$container"]="WARNING"
        RESULT_FINDING["$container"]="Exit code 0; database verification outcome unrecognized."
        RESULT_ACTION["$container"]="Database changes unverified. Inspect DBRepair.log."
    fi
    RUN_HAS_ISSUE=1
    raise_severity warning
}

###############################################################################
# CONTAINER PROCESSING
###############################################################################

execute_dbrepair() {
    local container="$1" output_file="$2"
    timeout --signal=TERM --kill-after=60 "$DBREPAIR_TIMEOUT_SECONDS" \
        docker exec -u 0 -i -w "$DBREPAIR_INSTALL_DIR" \
        "$container" "$DBREPAIR_PATH" "${DBREPAIR_ARGS[@]}" \
        2>&1 | tee -a "$LOG_FILE" "$output_file"
    return "${PIPESTATUS[0]}"
}

restore_container_state() {
    local container="$1" originally_running="$2" class
    class="${RESULT_CLASS[$container]:-FAILED}"

    if [[ "$originally_running" == false ]]; then
        if container_is_running "$container"; then
            log INFO "[$container] Restoring original stopped container state"
            if ! docker stop -t 30 "$container" >/dev/null 2>&1 ||
               container_is_running "$container"; then
                RESULT_FINAL_STATE["$container"]="Original stopped state not restored; container stop failed or container remains running."
                RESULT_CLASS["$container"]="FAILED"
                RUN_HAS_ISSUE=1
                raise_severity alert
                return 1
            fi
        fi
        RESULT_FINAL_STATE["$container"]="Container stopped; original state restored."
        return 0
    fi

    if ! container_is_running "$container"; then
        warn "[$container] Container stopped unexpectedly; attempting recovery start"
        if docker start "$container" >/dev/null 2>&1 &&
           wait_container_running "$container"; then
            CONTAINERS_RECOVERED=$((CONTAINERS_RECOVERED + 1))
            RESULT_ACTION["$container"]+=" Recovery start completed for stopped container."
        else
            RESULT_FINAL_STATE["$container"]="Container running state unconfirmed; recovery start failed."
            RESULT_CLASS["$container"]="FAILED"
            RUN_HAS_ISSUE=1
            raise_severity alert
            return 1
        fi
    fi

    if wait_plex_process "$container"; then
        RESULT_FINAL_STATE["$container"]="Container running; server process detected."
        return 0
    fi

    warn "[$container] Plex process was not detected; restarting the Docker container once"
    if docker restart -t 30 "$container" >/dev/null 2>&1 &&
       wait_container_running "$container" &&
       wait_plex_process "$container"; then
        CONTAINERS_RECOVERED=$((CONTAINERS_RECOVERED + 1))
        RESULT_ACTION["$container"]+=" Recovery restart completed."
        RESULT_FINAL_STATE["$container"]="Container running; server process detected after recovery restart."
        [[ "$class" == HEALTHY || "$class" == REPAIRED ]] && \
            RESULT_CLASS["$container"]="WARNING"
        RUN_HAS_ISSUE=1
        raise_severity warning
        return 0
    fi

    RESULT_FINAL_STATE["$container"]="Recovery failed to confirm both container running state and server process."
    RESULT_CLASS["$container"]="FAILED"
    RUN_HAS_ISSUE=1
    raise_severity alert
    return 1
}

plex_maintenance_begin() {
    local name="$1" fd tmp boot ttl process_start
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 1
    mkdir -p -- "$DOCKER_MAINTENANCE_DIR" || return 1
    exec {fd}>"$DOCKER_MAINTENANCE_DIR/$name.lock" || return 1
    flock -w 120 "$fd" || { exec {fd}>&-; return 1; }
    tmp="$(mktemp "$DOCKER_MAINTENANCE_DIR/.dbrepair.XXXXXX")" || { exec {fd}>&-; return 1; }
    boot="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || printf unknown)"
    process_start="$(sed 's/.*) //' "/proc/$$/stat" 2>/dev/null | awk '{print $20}')"
    ttl=$((DBREPAIR_TIMEOUT_SECONDS + 3600))
    (( ttl <= 86400 )) || ttl=86400
    printf '{"boot":"%s","pid":%s,"processStart":"%s","expires":%s,"reason":"Plex DBRepair"}\n' \
        "$boot" "$$" "$process_start" "$(( $(date +%s) + ttl ))" >"$tmp"
    mv -f -- "$tmp" "$DOCKER_MAINTENANCE_DIR/$name.dbrepair.json"
    local rc=$?
    exec {fd}>&-
    return "$rc"
}

# SECTION: Per-instance maintenance
# Journal and restore each Plex container independently.
process_container() {
    local container="$1" rc
    if [[ -e "$LOG_DIR/state/active-operation.json" ]];then
        error "[$container] Earlier native database outcome is unresolved; additional maintenance skipped"
        CONTAINERS_FAILED=$((CONTAINERS_FAILED+1));RUN_HAS_ISSUE=1;raise_severity alert;return 1
    fi
    if ! plex_maintenance_begin "$container"; then
        RESULT_ORDER+=("$container")
        RESULT_CLASS["$container"]=FAILED
        RESULT_FINDING["$container"]="Watchdog maintenance lease unavailable."
        RESULT_ACTION["$container"]="Maintenance skipped; inspect shared lease directory permissions."
        RESULT_FINAL_STATE["$container"]="Not modified."
        RESULT_VERSION["$container"]=unknown
        RESULT_RC["$container"]=not-run
        RESULT_DETAILS["$container"]=""
        RESULT_UPDATE["$container"]="Not attempted."
        CONTAINERS_FAILED=$((CONTAINERS_FAILED + 1))
        error "[$container] Maintenance lease creation failed"
        return 1
    fi
    ACTIVE_MAINTENANCE_CONTAINER="$container"
    process_container_impl "$container"; rc=$?
    rm -f -- "$DOCKER_MAINTENANCE_DIR/$container.dbrepair.json"
    ACTIVE_MAINTENANCE_CONTAINER=""
    return "$rc"
}

process_container_impl() {
    local container="$1" originally_running=false output_file rc=1
    local safe_container

    RESULT_ORDER+=("$container")
    RESULT_CLASS["$container"]="FAILED"
    RESULT_FINDING["$container"]="Container workflow incomplete."
    RESULT_ACTION["$container"]="Database operations unconfirmed."
    RESULT_FINAL_STATE["$container"]="Not evaluated."
    RESULT_VERSION["$container"]="unknown"
    RESULT_RC["$container"]="not-run"
    RESULT_DETAILS["$container"]=""
    RESULT_UPDATE["$container"]=""

    log INFO "[$container] Starting DBRepair workflow"
    if ! container_exists "$container"; then
        RESULT_FINDING["$container"]="Configured Docker container not found."
        RESULT_ACTION["$container"]="Maintenance skipped. Review discovered Plex identity and /config mount."
        RESULT_FINAL_STATE["$container"]="Container not found."
        CONTAINERS_FAILED=$((CONTAINERS_FAILED + 1))
        RUN_HAS_ISSUE=1
        raise_severity alert
        error "[$container] Configured container was not found"
        return 1
    fi
    CONTAINERS_PROCESSED=$((CONTAINERS_PROCESSED + 1))

    container_is_running "$container" && originally_running=true
    if [[ "$originally_running" == false ]]; then
        log INFO "[$container] Container was stopped; starting it temporarily"
        if ! docker start "$container" >/dev/null 2>&1 ||
           ! wait_container_running "$container" ||
           ! wait_plex_process "$container"; then
            RESULT_FINDING["$container"]="Temporary startup failed container or server-process verification."
            RESULT_ACTION["$container"]="Maintenance skipped; container stop requested."
            RESULT_FINAL_STATE["$container"]="Startup verification failed; final stopped state unverified."
            docker stop -t 30 "$container" >/dev/null 2>&1 || true
            CONTAINERS_FAILED=$((CONTAINERS_FAILED + 1))
            RUN_HAS_ISSUE=1
            raise_severity alert
            error "[$container] Could not start Plex temporarily"
            return 1
        fi
        CONTAINERS_TEMP_STARTED=$((CONTAINERS_TEMP_STARTED + 1))
    fi

    if ! install_or_resolve_dbrepair "$container"; then
        RESULT_FINDING["$container"]="Validated DBRepair executable unavailable."
        RESULT_ACTION["$container"]="Maintenance skipped; no verified DBRepair executable is available."
        RESULT_FINAL_STATE["$container"]="Container state restoration pending."
        restore_container_state "$container" "$originally_running" || true
        CONTAINERS_FAILED=$((CONTAINERS_FAILED + 1))
        RUN_HAS_ISSUE=1
        raise_severity alert
        error "[$container] No usable current DBRepair executable"
        return 1
    fi

    safe_container="$(safe_name "$container")"
    output_file="${RUNTIME_DIR}/${safe_container}.output.log"
    : >"$output_file"
    log INFO "[$container] Running DBRepair ${RESULT_VERSION[$container]}: ${DBREPAIR_ARGS[*]}"
    local operation="$LOG_DIR/state/active-operation.json" operation_tmp
    operation_tmp=$(mktemp "$LOG_DIR/.operation.XXXXXX") || return 1
    jq -n --arg container "$container" --argjson running "$originally_running" --argjson pid "$$" --argjson at "$(date +%s)" '{schema:1,container:$container,originallyRunning:$running,pid:$pid,startedAt:$at,phase:"native_dbrepair"}' >"$operation_tmp" && mv "$operation_tmp" "$operation" || return 1
    execute_dbrepair "$container" "$output_file"
    rc=$?
    classify_container_output "$container" "$output_file" "$rc"
    if ((rc>=128));then
        error "[$container] Native execution interrupted (exit=$rc); operation journal retained, no uncertain restart attempted"
        CONTAINERS_FAILED=$((CONTAINERS_FAILED+1));RUN_HAS_ISSUE=1;raise_severity alert;return 1
    fi
    if (( rc == 124 )); then
        warn "[$container] DBRepair timed out; restarting the Docker container to terminate the maintenance process safely"
        if docker restart -t 30 "$container" >/dev/null 2>&1 &&
           wait_container_running "$container"; then
            CONTAINERS_RECOVERED=$((CONTAINERS_RECOVERED + 1))
            RESULT_ACTION["$container"]+=" Container restarted to terminate timed-out maintenance."
        else
            RESULT_ACTION["$container"]+=" Post-timeout container restart failed."
        fi
    fi
    if restore_container_state "$container" "$originally_running";then rm -f -- "$operation";else
        error "[$container] Final state unresolved; active operation retained for review"
    fi

    case "${RESULT_CLASS[$container]}" in
        FAILED|UNRECOVERABLE)
            CONTAINERS_FAILED=$((CONTAINERS_FAILED + 1))
            error "[$container] Completed with ${RESULT_CLASS[$container]} (exit $rc)"
            return 1
            ;;
        *)
            CONTAINERS_SUCCESSFUL=$((CONTAINERS_SUCCESSFUL + 1))
            log INFO "[$container] Completed with ${RESULT_CLASS[$container]} (exit $rc)"
            return 0
            ;;
    esac
}

###############################################################################
# RUN REPORT AND NOTIFICATIONS
###############################################################################

build_summary_text() {
    local include_report_path="${1:-true}" container details text=""

    text+="Release verification: ${UPDATE_DETAIL}"$'\n'
    text+="Containers: ${#CONTAINERS[@]} selected; ${CONTAINERS_SUCCESSFUL} successful; ${CONTAINERS_FAILED} failed; ${CONTAINERS_REPAIRED} repaired; ${CONTAINERS_HEALTHY} healthy."$'\n\n'
    for container in "${RESULT_ORDER[@]}"; do
        text+="[${container}] ${RESULT_CLASS[$container]}"$'\n'
        text+="Database checks: ${RESULT_FINDING[$container]}"$'\n'
        text+="Maintenance: ${RESULT_ACTION[$container]}"$'\n'
        text+="Plex status: ${RESULT_FINAL_STATE[$container]}"$'\n'
        text+="DBRepair: ${RESULT_VERSION[$container]}; exit code: ${RESULT_RC[$container]}"$'\n'
        text+="Deployment: ${RESULT_UPDATE[$container]:-Not attempted.}"$'\n'
        details="${RESULT_DETAILS[$container]}"
        if [[ -n "$details" ]]; then
            text+="Diagnostics:"$'\n'"${details}"$'\n'
        fi
        text+="Container log: ${DBREPAIR_INSTALL_DIR}/DBRepair.log"$'\n\n'
    done
    text+="Wrapper log: ${LOG_FILE}"$'\n'
    if [[ "$include_report_path" == true && -n "$RUN_REPORT_FILE" ]]; then
        text+="Run report: ${RUN_REPORT_FILE}"$'\n'
    fi
    printf '%s' "$text"
}

# SECTION: Outcome reporting
# Separate verified checks, repairs, advisory findings and availability.
build_notification_text() {
    local container text='' details
    for container in "${RESULT_ORDER[@]}";do
      text+="[$container] ${RESULT_CLASS[$container]}"$'\n'
      text+="Finding: ${RESULT_FINDING[$container]}"$'\n'
      text+="Action taken: ${RESULT_ACTION[$container]}"$'\n'
      text+="Final state: ${RESULT_FINAL_STATE[$container]}"$'\n'
      case "${RESULT_CLASS[$container]}" in
        HEALTHY|REPAIRED) text+='Recommended next step: No further action for this verified database result.'$'\n';;
        *) text+='Recommended next step: Review the database finding and final service state before another maintenance attempt.'$'\n';;
      esac
      details="${RESULT_DETAILS[$container]}"
      [[ -z "$details" ]] || text+="Evidence: ${details:0:400}"$'\n'
      text+="Reference: ${RUN_STAMP}; DBRepair ${RESULT_VERSION[$container]}; exit=${RESULT_RC[$container]}"$'\n\n'
    done
    if [[ -n "$GLOBAL_ISSUE_KEY" || "$UPDATE_STATE" != verified-latest ]];then
      text+="Finding: Release verification — ${UPDATE_DETAIL}"$'\n'
      text+='Recommended next step: Review release verification before assuming maintenance completed.'$'\n'
    fi
    [[ -z "$RUN_REPORT_FILE" ]] || text+="Detailed report: $RUN_REPORT_FILE"$'\n'
    printf '%s' "$text"
}

write_run_report() {
    local tmp
    mkdir -p -- "$REPORT_DIR" || return 1
    RUN_REPORT_FILE="${REPORT_DIR}/media_plex_dbrepair-${RUN_STAMP}.txt"
    tmp="$(mktemp "${REPORT_DIR}/.media_plex_dbrepair-report.XXXXXX")" || return 1
    {
        printf 'Plex DBRepair run report\n'
        printf 'Started epoch: %s\n' "$START_EPOCH"
        printf 'Finished: %s\n' "$(timestamp)"
        printf 'Wrapper version: %s\n' "$VERSION"
        printf 'Duration: %s\n\n' "$(human_duration "$(($(date +%s) - START_EPOCH))")"
        build_summary_text false
    } >"$tmp" || {
        rm -f -- "$tmp"
        return 1
    }
    mv -f -- "$tmp" "$RUN_REPORT_FILE"
    usr_report_format_file "$RUN_REPORT_FILE" || printf 'Report formatting unavailable; original report retained.\n' >&2
}

initialize_notification_state() {
    local tmp
    if [[ -f "$NOTIFICATION_STATE_FILE" ]] &&
       jq -e 'type == "object" and ((.attention // {}) | type == "object")' \
       "$NOTIFICATION_STATE_FILE" >/dev/null 2>&1; then
        return 0
    fi
    tmp="$(mktemp "${LOG_DIR}/.notification-state.XXXXXX")" || return 1
    printf '%s\n' '{"version":1,"attention":{}}' >"$tmp" || return 1
    mv -f -- "$tmp" "$NOTIFICATION_STATE_FILE"
}

issue_signature_text() {
    local container text=""
    text+="$GLOBAL_ISSUE_KEY"
    [[ "$UPDATE_STATE" == verified-latest ]] || text+="update:${UPDATE_STATE};"
    for container in "${RESULT_ORDER[@]}"; do
        case "${RESULT_CLASS[$container]}" in
            HEALTHY|REPAIRED) ;;
            *) text+="${container}:${RESULT_CLASS[$container]}:${RESULT_RC[$container]};" ;;
        esac
    done
    printf '%s' "$text"
}

save_attention_state() {
    local signature="$1" severity="$2" notified_epoch="$3"
    local now tmp previous_raised previous_signature
    now="$(date +%s)"
    previous_signature="$(jq -r '.attention.signature // ""' "$NOTIFICATION_STATE_FILE")"
    previous_raised="$(jq -r '.attention.raisedEpoch // 0' "$NOTIFICATION_STATE_FILE")"
    [[ "$previous_raised" =~ ^[0-9]+$ ]] || previous_raised=0
    [[ "$previous_signature" == "$signature" ]] || previous_raised=0
    (( previous_raised > 0 )) || previous_raised="$now"
    tmp="$(mktemp "${LOG_DIR}/.notification-state.XXXXXX")" || return 1
    jq \
        --arg signature "$signature" \
        --arg severity "$severity" \
        --argjson raised "$previous_raised" \
        --argjson seen "$now" \
        --argjson notified "$notified_epoch" '
        .version = 1
        | .attention = {
            signature: $signature,
            severity: $severity,
            raisedEpoch: $raised,
            lastSeenEpoch: $seen,
            lastNotifiedEpoch: $notified
          }
    ' "$NOTIFICATION_STATE_FILE" >"$tmp" || {
        rm -f -- "$tmp"
        return 1
    }
    mv -f -- "$tmp" "$NOTIFICATION_STATE_FILE"
}

clear_attention_state() {
    local tmp
    tmp="$(mktemp "${LOG_DIR}/.notification-state.XXXXXX")" || return 1
    jq '.version = 1 | .attention = {}' "$NOTIFICATION_STATE_FILE" >"$tmp" || {
        rm -f -- "$tmp"
        return 1
    }
    mv -f -- "$tmp" "$NOTIFICATION_STATE_FILE"
}

update_notifications() {
    local signature_text signature="" previous_signature previous_severity
    local last_notified=0 now description body should_notify=0 previous_active=0
    now="$(date +%s)"
    signature_text="$(issue_signature_text)"
    [[ -z "$signature_text" ]] || \
        signature="$(printf '%s' "$signature_text" | sha256sum | awk '{print $1}')"
    previous_signature="$(jq -r '.attention.signature // ""' "$NOTIFICATION_STATE_FILE")"
    previous_severity="$(jq -r '.attention.severity // ""' "$NOTIFICATION_STATE_FILE")"
    last_notified="$(jq -r '.attention.lastNotifiedEpoch // 0' "$NOTIFICATION_STATE_FILE")"
    [[ "$last_notified" =~ ^[0-9]+$ ]] || last_notified=0
    [[ -n "$previous_signature" ]] && previous_active=1

    if [[ -n "$signature" ]]; then
        if ((last_notified==0)) || [[ "$signature" != "$previous_signature" ||
              "$RUN_HIGHEST_SEVERITY" != "$previous_severity" ]] ||
           (( RUN_HAS_REPAIR == 1 )); then
            should_notify=1
        fi
        if (( should_notify == 1 )); then
            case "$RUN_HIGHEST_SEVERITY" in
                alert) description="DBRepair FAILED - operator action required" ;;
                *) description="DBRepair WARNING - diagnostic review required" ;;
            esac
            body="$(build_notification_text)"
            if ! notify_unraid "$RUN_HIGHEST_SEVERITY" "$description" "$body";then
                save_attention_state "$signature" "$RUN_HIGHEST_SEVERITY" "$last_notified" || true
                return 1
            fi
            if ! save_attention_state "$signature" "$RUN_HIGHEST_SEVERITY" "$now"; then
                error "DBRepair notification state could not be saved"
                NOTIFICATION_FAILED=1
            fi
        else
            log INFO "Unchanged DBRepair finding retained for media_stack_report; duplicate notification suppressed"
            if ! save_attention_state "$signature" "$RUN_HIGHEST_SEVERITY" "$last_notified"; then
                error "DBRepair notification state could not be saved"
                NOTIFICATION_FAILED=1
            fi
        fi
        return 0
    fi

    if (( RUN_HAS_REPAIR == 1 )); then
        body="$(build_notification_text)"
        notify_unraid normal "DBRepair REPAIRED - database activation verified" "$body" || return 1
    elif (( previous_active == 1 )); then
        body="Recovery: Previously reported DBRepair conditions are no longer detected."$'\n\n'"$(build_notification_text)"
        notify_unraid normal "DBRepair RESOLVED - no active conditions detected" "$body" || return 1
    else
        log INFO "All Plex databases were healthy; routine notification suppressed"
    fi
    if ! clear_attention_state; then
        error "DBRepair notification state could not be cleared"
        NOTIFICATION_FAILED=1
    fi
}

###############################################################################
# MAIN
###############################################################################

# SECTION: Run orchestration
# Validate tooling, coordinate maintenance and process configured Plex instances.
main() {
    local platform_version
    if [[ -r "${UNRAID_VERSION_FILE:-/etc/unraid-version}" ]]; then
        platform_version=$(sed -n 's/^version="\([^"]*\)"/\1/p' "${UNRAID_VERSION_FILE:-/etc/unraid-version}")
        [[ "$platform_version" == 7.* ]] || { printf 'Unvalidated Unraid %s; maintenance/config mutations deferred.\n' "$platform_version"; return 0; }
    fi
    local container final_status="OK" final_summary
    umask 022
    trap cleanup EXIT

    usr_ops_storage_prepare "$LOG_DIR" || return 1
    if ! mkdir -p -- "$LOG_DIR"; then
        printf '%s [ERROR] [DBREPAIR] Unable to create log directory: %s\n' \
            "$(timestamp)" "$LOG_DIR" >&2
        return 1
    fi
    acquire_lock || return 0
    usr_run_log_start "$LOG_DIR" || return 1

    if ! require_commands; then
        notify_unraid alert "DBRepair STARTUP FAILED - missing dependencies" \
            "Validation: Required commands unavailable. Maintenance: Not started. Action: Install missing dependencies listed in $LOG_FILE." || true
        write_status_receipt FAILED "Required command validation failed"
        return 1
    fi
    if ! media_plex_inventory;then
        write_status_receipt FAILED 'Complete Plex container inventory unavailable; no maintenance attempted';return 1
    fi
    CONTAINERS=("${MEDIA_PLEX_NAMES[@]}")
    if ((${#CONTAINERS[@]}==0));then
        log INFO 'No installed Plex instances selected; maintenance not required'
        write_status_receipt OK 'No installed Plex instances selected; no maintenance performed';return 0
    fi
    if ! validate_configuration; then
        notify_unraid alert "DBRepair STARTUP FAILED - configuration or Docker" \
            "Validation: Configuration or Docker service check failed. Maintenance: Not started. Action: Inspect $LOG_FILE and correct configuration or restore Docker service." || true
        write_status_receipt FAILED "Configuration or Docker validation failed"
        return 1
    fi
    exec {APPDATA_EXCLUSION_FD}>"${APPDATA_LOCK_FILE:-/tmp/backup_cache_appdata.lock}" || return 1
    if ! flock -s -n "$APPDATA_EXCLUSION_FD"; then
        printf 'MAINTENANCE: appdata backup owns the producer lock; DBRepair deferred without database changes.\n'
        return 0
    fi
    exec {STATE_EXPORT_FD}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 1
    flock -s -n "$STATE_EXPORT_FD" || return 0
    RUNTIME_DIR="$(mktemp -d /tmp/media_plex_dbrepair.XXXXXX)" || return 1
    prune_reports || warn "Old DBRepair reports could not be pruned"
    initialize_notification_state || {
        error "Notification state could not be initialized"
        notify_unraid alert "DBRepair STARTUP FAILED - notification state" \
            "State initialization: Failed. Maintenance: Not started. Action: Check storage availability and permissions for $NOTIFICATION_STATE_FILE. Log: $LOG_FILE" || true
        return 1
    }

    if [[ -e "$LOG_DIR/state/active-operation.json" ]];then
        notify_unraid alert 'DBRepair INTERRUPTED - outcome requires reconciliation' 'An earlier database operation did not record verified final service state. No new repair or restart was attempted. The operation journal, original container state and prior report are retained. Inspect the native DBRepair process/log and validate both databases before clearing the journal.' || true
        write_status_receipt FAILED 'Interrupted DBRepair operation retained; no uncertain maintenance replayed'
        return 1
    fi
    log INFO "===== Plex DBRepair Scheduler START v${VERSION} ====="
    log INFO "Selected installed Plex instances: ${CONTAINERS[*]}"
    prepare_latest_release || release_fallback "Unexpected release preparation failure"

    for container in "${CONTAINERS[@]}"; do
        process_container "$container" || true
    done

    if ! write_run_report; then
        error "Structured DBRepair run report could not be written"
        RUN_REPORT_FILE=""
        RUN_HAS_ISSUE=1
        GLOBAL_ISSUE_KEY+="report-write-failed;"
        raise_severity alert
    fi
    update_notifications || true

    final_summary="processed=${CONTAINERS_PROCESSED} successful=${CONTAINERS_SUCCESSFUL} failed=${CONTAINERS_FAILED} repaired=${CONTAINERS_REPAIRED} healthy=${CONTAINERS_HEALTHY} updated=${CONTAINERS_UPDATED} temporarily_started=${CONTAINERS_TEMP_STARTED} recovered=${CONTAINERS_RECOVERED} warnings=${WARNING_COUNT} errors=${ERROR_COUNT}"
    if (( CONTAINERS_FAILED > 0 || ERROR_COUNT > 0 || NOTIFICATION_FAILED > 0 )); then
        final_status="FAILED"
        log ERROR "Run summary: $final_summary"
        log ERROR "===== Plex DBRepair Scheduler COMPLETE WITH ERRORS ====="
        write_status_receipt "$final_status" "$final_summary"
        return 1
    fi
    if (( RUN_HAS_ISSUE > 0 || WARNING_COUNT > 0 )); then
        final_status="WARNING"
        log WARN "Run summary: $final_summary"
        log WARN "===== Plex DBRepair Scheduler COMPLETE WITH WARNINGS ====="
    else
        log INFO "Run summary: $final_summary"
        log INFO "===== Plex DBRepair Scheduler COMPLETE ====="
    fi
    write_status_receipt "$final_status" "$final_summary"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi

<?php
/* No mail/network calls: native dispatch and SMTP acceptance are injected. */
define('UR_REPORT_LIBRARY_ONLY',true);require __DIR__.'/../tools/report_attachment.php';
function check($ok,$why){if(!$ok)throw new RuntimeException('Fixture failed: '.$why);}
$base='/tmp/user-report-mail-test-'.bin2hex(random_bytes(6));mkdir($base,0700);mkdir($base.'/state',0700);mkdir($base.'/reports',0700);
$report=$base.'/reports/latest-report.txt';$original="Latest report: café\nX-Api-Key: abcdef12345678901234567890\nOriginal evidence\n";file_put_contents($report,$original);
$cfg=['notify'=>['normal'=>7,'warning'=>3,'alert'=>3],'ssmtp'=>['RcptTo'=>'fixture@example.invalid','root'=>'unraid@example.invalid','Subject'=>'[Unraid] ','SetEmailPriority'=>'True']];
$args=['timeout','--kill-after=5','30','/usr/local/emhttp/webGui/scripts/notify','-i','warning','-s','Fixture report','-d','Latest details','-m','Status: ATTENTION'];
try{
 $records="REPORT\n\n[Kometa] [WARNING] Missing artwork | OPEN\nLibrary: TV\nMessage: Provider artwork unavailable\nRecommended action: Review provider source; no restart needed.\nItem: Title One\nReference: key-one\n\n[Kometa] [WARNING] Missing artwork | OPEN\nLibrary: TV\nMessage: Provider artwork unavailable\nRecommended action: Review provider source; no restart needed.\nItem: Title Two\nReference: key-two\n\n[Kometa] [WARNING] Missing artwork | RESOLVED\nLibrary: TV\nMessage: Provider artwork unavailable\nItem: Title Three\nReference: key-three\n\n[Kometa] [WARNING] Missing artwork | OPEN\nLibrary: Movies\nMessage: Different failure\nItem: Title Four\nReference: key-four\n";
 $readable=ur_readable_report($records);
 check(substr_count($readable,'Recommended action: Review provider source; no restart needed.')===1,'shared guidance once');
 foreach(['Title One','Title Two','Title Three','Title Four','key-one','key-two','key-three','key-four','RESOLVED','Different failure'] as $fact)check(strpos($readable,$fact)!==false,'distinct report fact retained: '.$fact);
 check(substr_count($readable,' — 2 records')===1,'only matching owner/status/library grouped');
 check(ur_readable_report($readable)===$readable,'formatting is idempotent');
 check(strlen($readable)<strlen($records),'repeated facts reduce TXT bytes without compression');
 $episodes="- [Sonarr] Exact parent A\n  S01E01 — Needs attention\n  Finding: Native reason one\n  Recommended next step: Review mapping.\n  Reference: ep-one\n\n  S01E02 — Needs attention\n  Finding: Native reason two\n  Recommended next step: Review mapping.\n  Reference: ep-two\n\n- [Sonarr] Exact parent B\n  S01E01 — Needs attention\n  Finding: Native reason one\n  Reference: ep-three\n";
 $grouped=ur_readable_report($episodes);
 foreach(['Exact parent A','Exact parent B','S01E01','S01E02','Native reason one','Native reason two','ep-one','ep-two','ep-three'] as $fact)check(strpos($grouped,$fact)!==false,'episode scope/evidence retained');
 check(substr_count($grouped,'Recommended next step: Review mapping.')===1,'episode guidance once within exact printed parent');
 $message="Status: ATTENTION\nSummary: Cleanup findings\n\nNEEDS ATTENTION\n- [Sonarr] Example S01E01\n  Finding: Imported destination not verified.\n  Action taken: Payload preserved; native Arr bin was not used.\n  Recommended next step: Review Sonarr mapping.\n  Reference: tracking-id\n  Full report: /mnt/vault/cloud/logs/script/media_cleanup/reports/latest.txt\n  Evidence: /mnt/vault/cloud/logs/script/media_cleanup/state/proof.json; payload retained.\n\nCOMPLETED\n- Purged 5 expired sidecars.\nWAITING\n- 3 retirement actions deferred; automatic retry.\nNext step: Run /bin/bash /boot/config/plugins/user.scripts/scripts/media_cleanup/script --status\nRecovery command: cp /mnt/vault/backup/system_updates/recovery/config.xml /tmp/review.xml\nOpen in Sonarr: https://sonarr.example.invalid/series/example\nLast checked: series/Example/Season 01/Example.S01E01.mkv\n";
 $body=ur_email_body($message);
 check(strpos($body,'tracking-id')===false&&strpos($body,'/cloud/logs/')===false,'internal references removed from attachment email');
 check(strpos($body,'payload retained.')!==false&&strpos($body,'Payload preserved; native Arr bin was not used.')!==false,'disposition and blocker preserved');
 check(strpos($body,'Needs attention')!==false&&strpos($body,'Completed')!==false&&strpos($body,'Waiting')!==false,'readable headings');
 check(strpos($body,'--status')!==false&&strpos($body,'/mnt/vault/backup/system_updates/recovery/config.xml')!==false,'essential commands and recovery paths preserved');
 check(strpos($body,'https://sonarr.example.invalid/series/example')!==false,'useful application link preserved');
 check(strpos($body,'Last checked: Example.S01E01.mkv')!==false&&substr_count($body,'Details: see attached report.')===1,'short file label and single attachment reference');
 $e=ur_queue('backup_health_audit',$base,$report,$args,'fixture-one',$cfg,true);$snapshot=file_get_contents($e['path'].'/report.txt');check(strpos($snapshot,'[REDACTED]')!==false&&strpos($snapshot,'abcdef123')===false,'credential redaction');
 file_put_contents($report,'NEWER report must not replace a pending snapshot');$nativeCount=0;$sendCount=0;$captured=[];
 $native=function($a)use(&$nativeCount){$nativeCount++;$p=ur_parse($a);check($p['override']===1,'native email bit suppressed');return 0;};
 $sender=function(...$mail)use(&$sendCount,&$captured){$sendCount++;$captured=$mail;return $sendCount>1;};
 check(!ur_attempt($e['path'],$cfg,$native,$sender),'failed transport remains pending');check(is_file($e['path'].'/report.txt'),'snapshot retained');
 $r=ur_read($e['path'].'/record.json');$r['lastAttemptAt']=0;ur_json($e['path'].'/record.json',$r);
 check(ur_attempt($e['path'],$cfg,$native,$sender),'retry accepted');check($nativeCount===1&&$sendCount===2,'UI submitted once while email retries');
 check(!is_dir($e['path'])&&ur_read($e['queue'].'/latest.json')['status']==='email_accepted','accepted snapshot removed, receipt retained');
 check(strpos($captured[2],'multipart')===false&&strpos($captured[3],'multipart/mixed')!==false,'MIME headers');
 preg_match_all('/Content-Transfer-Encoding: base64\r\n\r\n(.*?)\r\n--/s',$captured[2],$parts);check(count($parts[1])===2,'one body and one attachment');
 $emailBody=base64_decode(preg_replace('/\s/','',$parts[1][0]),true);check(strpos($emailBody,'Event:')===false&&strpos($emailBody,'Details: see attached report.')!==false,'MIME body uses concise attachment presentation');
 $attached=base64_decode(preg_replace('/\s/','',$parts[1][1]),true);check($attached===$snapshot&&strpos($attached,'NEWER')===false,'exact queued report, no newer content');
 check(strpos($captured[3],'Message-ID: <')!==false&&strpos($captured[3],'Date: ')!==false,'stable mail identifiers and date');
 file_put_contents($report,$original);check(ur_queue('backup_health_audit',$base,$report,$args,'fixture-one',$cfg,true)['alreadyAccepted']??false,'same delivery not sent twice');
 $off=$cfg;$off['notify']['warning']=1;check(ur_queue('backup_health_audit',$base,$report,$args,'disabled',$off,true)['nativeOnly'],'email-disabled policy respected');
 $args[]='-t';$forced=ur_queue('backup_health_audit',$base,$report,$args,'email-test',$off,true);$testNative=0;
 check(ur_attempt($forced['path'],$cfg,function()use(&$testNative){$testNative++;return 0;},fn()=>true),'explicit email-only test');check($testNative===0,'no native duplicate test email');array_pop($args);
 $clean=ur_queue('backup_health_audit',$base,$report,$args,'cleanup-after-send',$cfg,true);$r=ur_read($clean['path'].'/record.json');$r['emailPhase']='accepted';ur_json($clean['path'].'/record.json',$r);check(ur_attempt($clean['path'],$cfg,fn()=>throw new RuntimeException('native duplicate'),fn()=>throw new RuntimeException('email duplicate'))&&!is_dir($clean['path']),'accepted interrupted cleanup does not resend');
 $uncertain=ur_queue('backup_health_audit',$base,$report,$args,'uncertain',$cfg,true);$r=ur_read($uncertain['path'].'/record.json');$r['emailPhase']='submitting';$r['lastAttemptAt']=0;ur_json($uncertain['path'].'/record.json',$r);$alerts=0;
 $alert=function($a)use(&$alerts){$alerts++;check(ur_parse($a)['importance']==='alert','uncertain submission flagged');return 0;};
 check(!ur_attempt($uncertain['path'],$cfg,$alert,fn()=>throw new RuntimeException('uncertain SMTP replay')),'uncertain send paused');
 check(!ur_attempt($uncertain['path'],$cfg,$alert,fn()=>throw new RuntimeException('uncertain SMTP replay'))&&$alerts===1,'uncertain outcome raised once');
 file_put_contents($report,str_repeat('x',UR_REPORT_LIMIT+1));try{ur_queue('backup_health_audit',$base,$report,$args,'oversized',$cfg,true);throw new RuntimeException('oversized report accepted');}catch(RuntimeException $ex){check(strpos($ex->getMessage(),'5 MiB')!==false,'attachment size cap');}
 unlink($report);symlink('/etc/hostname',$report);try{ur_queue('backup_health_audit',$base,$report,$args,'symlink',$cfg,true);throw new RuntimeException('symlink accepted');}catch(RuntimeException $ex){check(strpos($ex->getMessage(),'outside report storage')!==false,'symlink refusal');}
 echo "Attachment fixtures passed: frozen latest-only report, MIME decoding, redaction, channel policy, retry ownership, no duplicate native email, size cap and symlink refusal\n";
}finally{
 $iter=new RecursiveIteratorIterator(new RecursiveDirectoryIterator($base,FilesystemIterator::SKIP_DOTS),RecursiveIteratorIterator::CHILD_FIRST);foreach($iter as $f){$f->isDir()&&!$f->isLink()?rmdir($f->getPathname()):unlink($f->getPathname());}rmdir($base);
}

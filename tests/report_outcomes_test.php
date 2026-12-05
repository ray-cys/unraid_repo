<?php
/* Pure reporting and byte-budget fixtures. No mail or live services. */
define('UR_REPORT_LIBRARY_ONLY',true);require __DIR__.'/../tools/report_attachment.php';
function expect($ok,$why){if(!$ok)throw new RuntimeException($why);}
$source="REPORT\n\n[Sonarr] Example · S01E01\nEntity reference: Sonarr:42:1\nFinding: Lower-score duplicate.\nAction taken: Removed queue entry and quarantined payload.\nResult: Queue removal and quarantine verified; library retained.\nNext step: None.\n\n[Sonarr] Example · S01E01\nEntity reference: Sonarr:42:1\nFinding: Lower-score duplicate.\nAction taken: Removed queue entry and quarantined payload.\nResult: Queue removal and quarantine verified; library retained.\nNext step: None.\n\n[Sonarr] Example · S01E02\nEntity reference: Sonarr:42:2\nFinding: Import destination unverified.\nAction taken: Payload preserved.\nResult: Cleanup pending.\nNext step: Automatic retry; inspect mapping if persistent.\n";
$out=ur_outcome_report('media_cleanup',$source,'/fixture/reports/ (matching .txt.details.json file)');
expect(substr_count($out,'[Sonarr] Example · S01E01')===1,'one exact entity entry');
foreach(['Problem: Lower-score duplicate.','Action: Removed queue entry and quarantined payload.','Result: Queue removal and quarantine verified; library retained.','Cleanup pending.','Next step: Automatic retry'] as $v)expect(str_contains($out,$v),'explicit evidence retained: '.$v);
expect(ur_outcome_report('media_cleanup',$out)===$out,'repeat formatting is stable');
$unknown=ur_outcome_report('media_integrity_audit',"[Media integrity] File\nFinding: Container could not be verified.\nAction taken: Original retained.\n");
expect(str_contains($unknown,'Outcome not established')&&!str_contains($unknown,'No further action'),'unknown is not recovery');
$big='REPORT'."\n";
for($i=0;$i<7000;$i++)$big.="\n[Sonarr] 番組 $i\nFinding: ".str_repeat('Detailed Unicode 理由 ',30)."\nAction taken: Payload retained.\nResult: Pending guarded verification.\nNext step: Automatic retry.\n";
$big.="\n[Monitor] Late critical fault\nStatus: CRITICAL\nFinding: Required storage unavailable.\nAction taken: Protected work stopped.\nResult: Critical fault remains open.\nNext step: Check the missing mount.\n";
$bounded=ur_outcome_report('media_health_monitor',$big,'/fixture/reports/');
expect(strlen($bounded)<=921600&&preg_match('//u',$bounded),'hard byte cap and valid UTF-8');
expect(str_contains($bounded,'Late critical fault')&&strpos($bounded,'Late critical fault')<strpos($bounded,'番組 0'),'critical work prioritized regardless of source order');
expect(preg_match('/Omitted: [1-9][0-9]*/',$bounded)&&str_contains($bounded,'Full local detail:'),'overflow count and location');
expect(str_contains($bounded,'Next step: Check the missing mount.'),'complete critical entry');
$long=ur_outcome_report('media_health_monitor',"[Radarr] Large evidence\nFinding: ".str_repeat('あ',5000)."\nResult: Unverified.\n");
expect(str_contains($long,'shortened; full detail local')&&preg_match('//u',$long),'long facts are explicitly summarized at UTF-8 boundaries');
$coverage=ur_outcome_report('media_stack_report',"COVERAGE UNVERIFIED\nCoverage: partial; producer missing.\n\n[MetaFusion] Item\nFinding: Not rechecked.\nResult: Unverified.\n");
expect(str_contains($coverage,'Coverage: partial; producer missing.'),'coverage limitations visible');
$gpu=ur_outcome_report('media_integrity_audit',"Needs attention: Intel GPU unavailable; CPU sampling continues.\n");
expect(str_contains($gpu,'Intel GPU unavailable'),'inline operational attention is not mistaken for a section');
$episodes=ur_outcome_report('media_health_monitor',"- [Sonarr] Parent A\n  S01E01 — Needs attention\n  Finding: Native reason one\n  Action taken: Payload retained.\n\n  S01E02 — Needs attention\n  Finding: Native reason two\n  Action taken: Payload retained.\n\n- [Sonarr] Parent B\n  S01E01 — Needs attention\n  Finding: Other native reason\n");
foreach(['Parent A','Parent B','Episodes: S01E01, S01E02','Native reason one','Native reason two'] as $v)expect(str_contains($episodes,$v),'episode scope retained');
expect(substr_count($episodes,'[Sonarr] Parent A')===1,'series episodes share one parent entry');
$mixed=ur_outcome_report('media_cleanup',"[Sonarr] Same series\nEntity reference: series:1\nFinding: Prior stage finished.\nResult: COMPLETED\nNext step: No further action stated.\n\n[Sonarr] Same series\nEntity reference: series:1\nFinding: Storage unavailable.\nResult: CRITICAL; unresolved.\nNext step: Restore the mount.\n");
expect(str_contains($mixed,'Mixed outcomes')&&str_contains($mixed,'Restore the mount.')&&!str_contains($mixed,'Next step: No further'),'a closed sub-stage cannot hide an unresolved critical finding');
$scoped=ur_outcome_report('media_health_monitor',"[Sonarr] Parent title | Needs attention — 2 records\nRecommended next step: Review native imports.\nAffected items (individual evidence):\n- S01E01\n  Finding: Import held.\n- S01E02\n  Finding: Import held.\n");
expect(substr_count($scoped,'[Sonarr] Parent title')===1&&str_contains($scoped,'Episodes: S01E01, S01E02')&&!str_contains($scoped,'[Sonarr] S01E01'),'scoped children retain their explicit series parent');
echo 'Outcome entries, exact entity grouping, truthful unknowns, critical priority, 900 KiB overflow disclosure, UTF-8 summaries and coverage passed'."\n";

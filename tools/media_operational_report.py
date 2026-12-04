# Reporting adapters consume bounded producer JSON only. No APIs, library walks
# or producer-state writes. Every count retains its observation scope.
def media_operational_reviews(data, now, cutoff, saved, safe, stamp):
    from collections import defaultdict
    blocks=[]; summary=[]; active=resolved=warnings=0; states={}
    history=dict(saved.get('cleanupObservedRuns',{})) if isinstance(saved.get('cleanupObservedRuns',{}),dict) else {}
    history={k:v for k,v in history.items() if isinstance(v,dict) and isinstance(v.get('epoch'),(int,float)) and now-14*86400<=v['epoch']<=now+300}
    producers=data.get('mediaProducers',{})
    if not isinstance(producers,dict): producers={}
    def number(v): return isinstance(v,(int,float)) and not isinstance(v,bool) and v>=0
    def integer(v): return str(int(v)) if number(v) else 'unknown'
    def count(obj,key): return integer(obj.get(key))
    def coverage(label, reason):
        nonlocal warnings
        warnings+=1; states[label]=False
        blocks.append(['',f'[{label}] COVERAGE UNVERIFIED',safe(reason,650),
                       'Next action: review the producer execution and published evidence. No clean result or recovery is inferred.'])
    def group_rows(label, rows, scope, kind='issue'):
        grouped=defaultdict(list)
        for row in rows:
            entity=row.get('entity') if isinstance(row.get('entity'),dict) else {}
            app=safe(entity.get('app',row.get('app','Monitor')),60)
            title=safe(row.get('title','not identified'),180)
            if app=='Sonarr': title=re.sub(r' - [Ss][0-9]+[Ee][0-9]+.*$', '', title)
            entity=row.get('entity') if isinstance(row.get('entity'),dict) else {}
            identity=(app,str(entity.get('id'))) if isinstance(entity.get('id'),(int,float)) and entity['id']>0 else (app,title)
            grouped[identity].append((title,row))
        for identity,entries in sorted(grouped.items()):
            app=identity[0];items=[r for _,r in entries]
            current=[r for r in items if r.get('active') is True]
            closed=[r for r in items if r.get('active') is False]
            block=['',f'[{label}] {app} | {entries[0][0]}',f'Current findings: {len(current)}; cleared/administratively closed this period: {len(closed)}.']
            reasons=defaultdict(list)
            for row in items:
                status='Pending' if row.get('active') is True and row.get('severity') not in ('WARNING','ERROR','CRITICAL') else 'Review' if row.get('active') is True else 'Closed'
                reasons[(status,safe(row.get('classification','previous warning'),100))].append(row)
            for (status,reason),matches in sorted(reasons.items()):
                block.append(f'- {status}: {reason}; {len(matches)} related record(s).')
                for row in matches[:3]:
                    block.append('  '+safe(row.get('title','not identified'),180)+'; '+safe(row.get('message') if row.get('active') is True else row.get('resolutionReason') or row.get('resolutionKind') or 'Producer marked the warning inactive; import is not inferred.',500)+'; reference: '+safe(row.get('ackId') or 'not recorded',40))
                if len(matches)>3:block.append(f'  Additional matching records: {len(matches)-3}; retained in the producer state.')
            if app in ('Sonarr','Radarr') and str(identity[1]).isdigit():
                block.append('Entity key: '+('sonarr:series:' if app=='Sonarr' else 'radarr:movie:')+str(identity[1]))
            block.append('Action taken: '+('Monitoring/reporting only here; corrective actions remain owned by the producing script. ' if current else 'Producer lifecycle closure recorded. ')+'A cleared warning does not resolve another download or prove import/replacement.')
            block.append('Next step: '+('Await guarded automation for pending work; review the specific manual/storage/policy blockers above.' if current else 'No further action for these closed reporting records; administrative closure is not verified recovery.'))
            blocks.append(block)
    for key,label,max_age in (('health','Media health',1200),('integrity','Media integrity',8*86400),('cleanup','Media cleanup',2*86400)):
        if key not in producers: continue # Older renderer fixtures/contracts remain supported.
        wrapper=producers[key]
        if not isinstance(wrapper,dict) or wrapper.get('status')!='available' or not isinstance(wrapper.get('snapshot'),dict):
            coverage(label,wrapper.get('status','invalid evidence wrapper') if isinstance(wrapper,dict) else 'invalid evidence wrapper');continue
        try:
            obj=wrapper['snapshot'];at=obj.get('epoch')
            if not number(at) or at<=0 or at>now+300:
                coverage(label,'Missing/invalid/future producer observation timestamp.');continue
            if now-at>max_age:
                coverage(label,'Last producer observation '+stamp(at)+' is stale; retained findings below are historical, not current. No recovery is inferred.')
            else: states[label]=True
            summary.append(f'{label}: status={safe(obj.get("status","unknown"),30)}; observed {stamp(at)}'+(' (historical)' if not states[label] else '')+'.')
            if key=='health':
                if obj.get('version')!=17 or not isinstance(obj.get('issues'),list) or not isinstance(obj.get('collectionCoverage'),dict):
                    coverage(label,'Unsupported health state version or missing lifecycle/collection coverage.');continue
                bad=[name for name,c in obj['collectionCoverage'].items() if not isinstance(c,dict) or (c.get('enabled',True) and (c.get('complete') is not True or not number(c.get('checkedAt')) or not now-1200<=c['checkedAt']<=now+300))]
                if bad or not obj['collectionCoverage']: coverage(label,'Collectors not currently proven complete: '+', '.join(map(str,bad[:10])) if bad else 'No collection coverage published.')
                rows=[r for r in obj['issues'] if isinstance(r,dict)]
                current=[r for r in rows if r.get('active') is True]
                attention=[r for r in current if r.get('severity') in ('ERROR','CRITICAL','WARNING')]
                informational=[r for r in current if r.get('severity') not in ('ERROR','CRITICAL','WARNING')]
                acknowledged=sum(bool(r.get('acknowledged')) for r in attention)
                changes=[r for r in rows if r.get('active') is False and number(r.get('resolvedAt')) and max(cutoff,saved.get('lastReportAt',0)+1)<=r['resolvedAt']<=now]
                administrative=[r for r in changes if re.search(r'archiv|dismiss|acknowledg|manual',str(r.get('resolutionKind','')),re.I)]
                recovered=[r for r in changes if r not in administrative]
                active+=len(attention);resolved+=len(recovered)
                summary.append(f'Media health current issues: attention={len(attention)}; acknowledged within attention={acknowledged}; informational/deferred={len(informational)}. Recorded lifecycle resolutions this period={len(recovered)}; administrative closures={len(administrative)} (not recoveries).')
                archived=[r for r in obj.get('archivedThisWeek',[]) if isinstance(r,dict) and number(r.get('archivedAt')) and max(cutoff,saved.get('lastReportAt',0)+1)<=r['archivedAt']<=now and not r.get('reopenedAt')]
                reconciled=[r for r in obj.get('reconciledThisWeek',[]) if isinstance(r,dict) and number(r.get('arrReconciledAt')) and max(cutoff,saved.get('lastReportAt',0)+1)<=r['arrReconciledAt']<=now]
                summary.append(f'Media health actions this period: exact-target reconciliations={len(reconciled)}; archived unknown attempts={len(archived)}. Archival does not prove import or cancellation.')
                group_rows(label,attention+recovered,'Current and recent media outcomes')
            elif key=='integrity':
                if obj.get('schema')!=1 or obj.get('evidenceSchema')!=2 or not isinstance(obj.get('coverage'),dict):
                    coverage(label,'Unsupported integrity receipt/coverage schema.');continue
                cov=obj['coverage'];stats=obj.get('stats',{});progress=obj.get('progress',{})
                attention=obj.get('actionableFindings');candidate=obj.get('replacementCandidates');recoveries=obj.get('recoveries')
                if 'sampledCurrent' in cov:
                    summary.append('Integrity sampling: current='+count(cov,'sampledCurrent')+'; awaiting samples='+count(cov,'sampleRemaining')+'; fully decoded='+count(cov,'fullyVerified')+'. Sample checks do not certify unchecked positions.')
                else:
                    summary.append('Integrity coverage: known='+count(cov,'knownFiles')+'; fully verified='+count(cov,'fullyVerified')+'; pending verification='+count(cov,'pendingVerification')+'. Incomplete coverage is not proof of corruption.')
                active+=int(attention) if number(attention) else 0
                summary.append('Integrity current findings='+integer(attention)+'; eligible replacement candidates='+integer(candidate)+'; producer-retained recovered actions='+integer(recoveries)+' (not weekly totals).')
                lines=['',f'[{label}] VERIFICATION AND REPLACEMENT',
                    'Finding: '+integer(attention)+' actionable check(s); '+integer(candidate)+' eligible replacement candidate(s); '+count(obj,'recoveryAttention')+' recovery blocker(s).',
                    'Recorded replacement policy at '+stamp(at)+': '+('ENABLED' if obj.get('recoveryEnabled') is True else 'DISABLED; original files retained')+'.',
                    'Latest observation: '+stamp(at)+'; last real scan: '+stamp(obj.get('lastRealScanAt',0))+'; last decode progress: '+stamp(obj.get('lastDecodeProgressAt',0))+'.',
                    'Latest run checks: files passing samples='+count(stats,'sampleFilesPassed')+'; sample ranges='+count(stats,'sampleRangesPassed')+'; deep ranges='+count(stats,'segmentsPassed')+'; full cycles='+count(stats,'cyclesCompleted')+'.',
                    'Decoder: GPU='+safe(stats.get('gpuStatus','not recorded'))+'; GPU sample ranges='+count(stats,'gpuSamplesPassed')+'; CPU sample ranges='+count(stats,'cpuSamplesPassed')+'; GPU-to-CPU retries='+count(stats,'gpuFallbacks')+'.',
                    'Recovery attention='+count(obj,'recoveryAttention')+'; candidate eligibility comes only from the integrity producer. No replacement is initiated by reporting.']
                if isinstance(progress,dict):
                    for library in progress.get('libraries',[])[:6]:
                        if isinstance(library,dict):
                            c=library.get('counts',{});lines.append('- '+safe(library.get('name','unknown'),80)+': verified='+count(c,'verified')+' / '+count(c,'total')+'; pending='+count(c,'awaitingVerification'))
                # Receipt contains a bounded native findings display, not the full media inventory.
                native=str(obj.get('body','')).split('Current actionable findings',1)
                if len(native)==2:
                    lines.extend('Finding example: '+safe(line[2:],400) for line in native[1].splitlines() if line.startswith('- '))
                lines.append('Next action: '+('Review producer replacement/storage evidence; audit limitations and recoverable defects do not authorize replacement.' if (number(attention) and attention>0) else 'Allow the scheduled verification cycle to continue; no corruption is inferred from pending coverage.'))
                blocks.append(lines)
            else:
                if obj.get('schema')!=1 or not isinstance(obj.get('modules'),list) or obj.get('dryRun') is not False or obj.get('mode') not in ('all','--execute'):
                    coverage(label,'A complete-scope production cleanup receipt is unavailable; previews/manual module runs are not completion evidence.');continue
                if obj.get('status') in ('RUNNING','STARTING'):
                    coverage(label,'Latest full-scope cleanup is still running; incomplete counters are not treated as a completed run.');continue
                run_id=obj.get('runId')
                if not isinstance(run_id,str) or not run_id or len(run_id)>160:
                    coverage(label,'Cleanup run identity is missing or invalid.');continue
                retained=[]
                for module in obj['modules'][:8]:
                    if not isinstance(module,dict):continue
                    metrics=module.get('metrics',{})
                    if not isinstance(metrics,dict):continue
                    counts=('retired','sidecarsQuarantined','foldersRemoved','quarantined','purgedFiles','purgedBytes','routineBackupsExpired')
                    compact={k:metrics[k] for k in counts if number(metrics.get(k))}
                    if isinstance(metrics.get('applications'),list):
                        compact['applications']=[{k:app[k] for k in counts if number(app.get(k))} for app in metrics['applications'][:8] if isinstance(app,dict)]
                    retained.append({'module':str(module.get('module','unknown'))[:40],'metrics':compact})
                history[run_id]={'epoch':at,'modules':retained}
                for module in obj['modules']:
                    if not isinstance(module,dict): coverage(label,'Invalid module result');continue
                    name=module.get('module','unknown');status=module.get('status','unknown');m=module.get('metrics',{})
                    lines=['',f'[{label}] {safe(name,40).upper()} | {safe(status,30)}',
                        'Latest production run: '+safe(run_id,100)+'; observed '+stamp(at)+'.',
                        'Reason: '+safe(module.get('reason','No reason published'),500)]
                    if status in ('FAILED','WARNING'):active+=1
                    if name=='arr':
                        for app in m.get('applications',[]):
                            lines.append('- '+safe(app.get('application','unknown'),30)+': episodes unmonitored='+count(app,'episodeActions')+'; seasons='+count(app,'seasonActions')+'; series='+count(app,'seriesActions')+'; entries retired='+count(app,'retired')+'; sidecars quarantined='+count(app,'sidecarsQuarantined')+'; empty folders removed='+count(app,'foldersRemoved')+'; pending folders='+count(app,'pendingFolderCleanup')+'; recorded errors='+count(app,'errors')+'.')
                    elif name=='sab':
                        lines.append('Payloads quarantined='+count(m,'quarantined')+'; expired application/NZB backups removed='+count(m,'routineBackupsExpired')+'; destination unverified/preserved='+count(m,'destinationUnverified')+'; active queue protected='+count(m,'protectedByQueue')+'; recorded errors='+count(m,'errors')+'.')
                    elif name=='quarantine':
                        lines.append('Purged runs='+count(m,'purgedRuns')+'; purged files='+count(m,'purgedFiles')+'; purged bytes='+count(m,'purgedBytes')+'; expired runs remaining='+count(m,'remainingExpiredRuns')+'; scan errors='+count(m,'scanErrors')+'.')
                    lines.append('Next action: '+('No intervention indicated by this module receipt.' if status=='COMPLETED' else 'The owning cleanup workflow retains pending checkpoints and rechecks next run; review the recorded reason for failed/manual cases. Budget or maintenance deferral is not a failed deletion.'))
                    blocks.append(lines)
        except (TypeError,ValueError,KeyError,AttributeError,OverflowError):
            coverage(label,"Malformed producer fields; remaining producers continue independently; no clean result inferred.")
    history=dict(sorted(history.items(),key=lambda item:item[1]['epoch'])[-64:])
    observed=[r for r in history.values() if cutoff<=r['epoch']<=now]
    totals={'retired':0,'sidecarsQuarantined':0,'foldersRemoved':0,'quarantined':0,'purgedFiles':0,'purgedBytes':0,'routineBackupsExpired':0}
    for run in observed:
        for module in run.get('modules',[]):
            metrics=module.get('metrics',{})
            for m in (metrics.get('applications',[]) if module.get('module')=='arr' else [metrics]):
                for key in totals:
                    if number(m.get(key)):totals[key]+=m[key]
    if 'cleanup' in producers:
        summary.append('Cleanup sampled seven-day known-counter totals ('+str(len(observed))+' distinct observed production run(s); missed runs are not reconstructed): retired='+integer(totals['retired'])+'; sidecars quarantined='+integer(totals['sidecarsQuarantined'])+'; empty folders removed='+integer(totals['foldersRemoved'])+'; SAB payloads quarantined='+integer(totals['quarantined'])+'; metadata-bin files purged='+integer(totals['purgedFiles'])+'; purged bytes='+integer(totals['purgedBytes'])+'.')
    notify=bool(active or resolved or warnings or any(totals.values()))
    return blocks,summary,active,resolved,warnings,states,history,notify

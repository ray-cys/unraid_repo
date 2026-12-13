# Read-only maintenance, protection and update adapters. Do not follow paths
# supplied by receipts, invoke apps, wake ISS or independently rehash payloads.
def media_protection_reviews(data, now, cutoff, saved, safe, stamp):
    from collections import defaultdict
    wrappers=data.get('protectionProducers',{})
    if not isinstance(wrappers,dict):wrappers={}
    blocks=[];summary=[];states={};active=warnings=completed=0;operated=False
    def number(v):return isinstance(v,(int,float)) and not isinstance(v,bool) and v>=0
    def moment(v):return number(v) and 0<v<=now+300
    def problem(label,reason):
        nonlocal warnings
        warnings+=1;states[label]=False
        blocks.append(['',f'[{label}] COVERAGE UNVERIFIED',safe(reason,650),
                       'Next action: review the owning producer receipt/execution; reporting did not rerun maintenance, wake ISS or change applications.'])
    def read(key,label):
        if key not in wrappers:return None
        w=wrappers[key]
        if not isinstance(w,dict) or w.get('status')!='available' or not isinstance(w.get('snapshot'),dict):
            problem(label,w.get('status','Invalid producer wrapper') if isinstance(w,dict) else 'Invalid producer wrapper');return None
        return w['snapshot']
    def timestamp(label,obj,age,key='epoch'):
        at=obj.get(key)
        if not moment(at):problem(label,'Missing/invalid/future producer timestamp.');return False
        states.setdefault(label,True)
        if now-at>age:problem(label,'Last evidence '+stamp(at)+' exceeds the configured freshness allowance; retained results are historical. No successful new operation is inferred.')
        return True
    def status_attention(status):return status in ('WARNING','ATTENTION','FAILED','ERROR','CRITICAL')
    def count(obj,key):return str(int(obj[key])) if number(obj.get(key)) else 'unknown'
    limits=data.get('protectionLimits',{})
    def age_limit(key,default):
        value=limits.get(key,default) if isinstance(limits,dict) else default
        return value if number(value) and 3600<=value<=366*86400 else default
    outcomes=data['weeklyBackupOutcomes']={}
    def backup_outcome(key,label,obj,running,pending_ack=False):
        section='history';title='Verified';facts=[];step=''
        copy_ok=obj.get('copy')=='OK' and obj.get('verification')==('rsync_transfer_verified' if key=='mediaBackup' else 'sha256_verified')
        sample=obj.get('mediaRestore',{}).get('status','unknown') if key=='mediaBackup' and isinstance(obj.get('mediaRestore'),dict) else obj.get('restoreDrill','unknown')
        sample=str(sample).upper()
        pending=sample in ('UNKNOWN','UNVERIFIED','NOT_STARTED','NOT_EXPORTED','PENDING','DEFERRED')
        native=data.get('scheduleConflicts',{}).get('nextRuns',{}).get(obj['name'],{})
        next_at=native.get('nextAt');next_valid=number(next_at) and now<next_at<=now+604800;previous=native.get('lastEligibleAt');grace=native.get('finishGrace')
        # A vault poll is not a promised transfer or restore attempt. Only periodic
        # media copies and standalone drills can become overdue on their own slot.
        overdue=(key in ('mediaBackup','restore') and moment(previous) and number(grace)
            and previous>obj['epoch']+60 and now>previous+grace)
        retry=(' Waiting for the next scheduled backup retry'+(' at '+stamp(next_at) if next_valid else '')+'.') if key=='mediaBackup' else ' Waiting for the next eligible ISS backup retry.'
        if running:
            section='progress';title='Retry running';facts=['A newer backup retry is running. Its copy and verification results are not yet confirmed.'];step='No action needed while the retry is running.'
        elif key=='restore':
            if obj['status']=='OK':
                facts=['Selected restore checks passed. This is a sample, not a complete recovery test.']
                cov=obj.get('restoreCoverage',{})
                if isinstance(cov,dict) and isinstance(cov.get('applications'),list):facts.append('Checked: '+', '.join(safe(a,80) for a in cov['applications'][:8] if isinstance(a,str))+'.')
                if isinstance(obj.get('databases'),dict):facts.append('Databases: '+str(obj['databases'].get('passed',0))+' passed; '+str(obj['databases'].get('unverified',0))+' unverified.')
            elif obj['status'] in ('DEFERRED','PENDING','UNVERIFIED'):
                section='progress';title='Restore check pending';facts=['The restore sample is incomplete; existing backups are retained.'];step='Waiting for the next scheduled restore drill'+(' at '+stamp(next_at) if next_valid else '')+'. No action needed now.'
            else:
                section='attention';title='Restore check needs review';facts=['The selected restore checks did not pass; existing backups are retained.'];step='Review the failed restore check in the attached report before relying on that sample.'
        elif not copy_ok:
            section='attention';title='Copy needs review'
            if obj.get('copy')=='OK':facts=['The copy completed, but its transfer verification was not confirmed.']
            elif obj.get('copy') in ('not_started','NOT_STARTED'):facts=['The backup copy did not start; preflight or readiness checks did not complete.']
            else:facts=['The latest backup copy did not complete successfully.']
            step='Review the failed backup check in the attached report; scheduled checks continue.'
        else:
            facts=['Backup copied to ISS and '+('transfer verification passed.' if key=='mediaBackup' else 'SHA-256 verification passed.')]
            blockers=[]
            if obj.get('lastError'):blockers.append('The backup producer recorded another error; review its diagnostic evidence.')
            if obj.get('retention') in ('FAILED','WARNING','ERROR'):blockers.append('Backup retention cleanup needs review; the verified copy is retained.')
            if obj.get('shutdown')=='offline_observed':facts.append('ISS shutdown confirmed.')
            elif obj.get('shutdown') in ('requested_still_reachable','FAILED'):blockers.append('ISS shutdown was not confirmed.')
            if sample in ('FAILED','ERROR','CRITICAL','WARNING','ATTENTION'):blockers.append('The restore sample reported a failure or warning.')
            elif pending:
                section='progress';title='Restore check pending';facts.append('The restore sample was not completed.');step=retry.strip()+' No action needed now.'
            if pending_ack:
                facts[0]='The previous backup copy to ISS passed SHA-256 verification.'
                facts.append('The latest local backup is waiting for ISS transfer confirmation.')
                request=wrappers.get('vaultRequest',{}).get('snapshot',{})
                cadence=native.get('cadenceSeconds');due=request.get('completedAt')
                delivery_grace=max(900,grace) if number(grace) else 1800
                if moment(due) and number(cadence) and cadence>0 and now-due>2*cadence+delivery_grace:
                    blockers.append('ISS delivery has not been confirmed after two scheduled checks and their finish allowance.')
                else:
                    section='progress';title='ISS transfer pending';step='Waiting for the next eligible ISS backup check. No action needed now.'
            if blockers:
                section='attention';title='Follow-up needs review';facts+=blockers;step='Review the affected check in the attached report; the verified copy remains available.'
            elif key=='mediaBackup' and sample=='OK' and obj.get('mediaRestore',{}).get('resolvedPreviousUnverified') is True and obj['mediaRestore'].get('opportunistic') is True and bool(obj['mediaRestore'].get('sourceRunId')) and wrappers.get('mediaSuccess',{}).get('snapshot',{}).get('schema')==2 and obj['mediaRestore'].get('sourceRunId')==wrappers.get('mediaSuccess',{}).get('snapshot',{}).get('runId') and obj['mediaRestore'].get('policySha256')==wrappers.get('mediaSuccess',{}).get('snapshot',{}).get('policySha256') and moment(obj['mediaRestore'].get('epoch')):
                section='completed';title='Restore retry verified';facts.append('The pending restore sample passed during an owned ISS backup session.');step='No action needed for this sample. The original copy time is unchanged.'
            elif section=='history' and obj['status'] in ('WARNING','FAILED','ATTENTION','ERROR','CRITICAL'):
                if obj.get('notification')=='failed':section='progress';title='Delivery retry pending';facts.append('Notification delivery is pending.');step='Automatic notification retry remains pending; no action needed now.'
                else:section='attention';title='Producer warning';facts.append('The backup producer recorded another warning.');step='Review the producer warning in the attached report.'
        if overdue and (key=='mediaBackup' and pending or key=='restore' and section=='progress') and not running:
            section='attention';title='Restore retry overdue';facts.append('A scheduled retry and its finish allowance have passed without a new completed result.');step='Review why the scheduled backup or restore retry did not complete.'
        outcomes[label]={'section':section,'title':'['+label+'] '+title,'finding':' '.join(facts),'step':step}
        return section=='attention'
    for key,label,default in [('plex','Plex database maintenance',8*86400),('mediaBackup','Media backup',8*86400),('vaultBackup','Vault backup',3*86400),('restore','Restore drill',35*86400)]:
        try:
            obj=read(key,label)
            if obj is None:continue
            expected={'plex':'media_plex_dbrepair','mediaBackup':'backup_media_remote','vaultBackup':'backup_vault_remote','restore':'backup_restore_drill'}[key]
            if obj.get('name')!=expected or not isinstance(obj.get('status'),str):problem(label,'Producer identity/status mismatch.');continue
            if not timestamp(label,obj,age_limit(key,default)):continue
            pending_ack=False
            status=obj['status'];reason=safe(obj.get('summary','No producer summary supplied'),900)
            execution=obj.get('currentExecution',{})
            running=(key in ('mediaBackup','vaultBackup') and isinstance(execution,dict)
                and execution.get('schema')==1 and execution.get('name')==expected
                and execution.get('liveProof') is True and execution.get('executionStatus')=='RUNNING'
                and execution.get('finishedAt') is None and moment(execution.get('startedAt'))
                and execution['startedAt']>obj['epoch'])
            if running: status='RUNNING'
            operated=operated or (max(cutoff,saved.get('lastReportAt',0)+1)<=obj['epoch']<=now and status in ('OK','WARNING'))
            if status_attention(status) and key=='plex':active+=1
            summary.append(f'{label}: recorded status={safe(status,30)}; observed {stamp(obj["epoch"])}'+(' (historical)' if not states[label] else '')+'.')
            lines=['',f'[{label}] {safe(status,30)}','Observed: '+stamp(obj['epoch'])+'; runtime seconds='+count(obj,'duration_seconds')+'.',('Previous attempt: ' if running else 'Recorded outcome: ')+reason]
            if running:
                lines.append('Current execution: Newer backup retry is running since '+stamp(execution['startedAt'])+'; the previous attempt '+obj['status'].lower()+'. Completion and new protection remain unverified.')
            if key=='plex':
                if isinstance(obj.get('details'),str) and obj['details']:
                    lines.append('Producer findings and actions: '+safe(obj['details'],3500))
                # The native receipt currently supplies aggregate operational counters.
                counters=dict(re.findall(r'\b(processed|successful|failed|repaired|healthy|warnings|errors|recovered)=(\d+)\b',str(obj.get('summary',''))))
                if counters:lines.append('Latest maintenance counts: '+'; '.join(name+'='+value for name,value in counters.items())+'.')
                lines.append('Scope: latest recorded DBRepair run across its configured Plex instances; no new database check was performed by reporting.')
            elif key in ('mediaBackup','vaultBackup'):
                lines.append(('Previous completed attempt: copy=' if running else 'Latest execution: copy=')+safe(obj.get('copy','unverified'),40)+'; verification='+safe(obj.get('verification','unverified'),80)+'; phase='+safe(obj.get('phase','unknown'),40)+'; shutdown='+safe(obj.get('shutdown','not recorded'),40)+'.')
                if key=='mediaBackup':
                    success=read('mediaSuccess',label)
                    if success is not None:
                        jobs=success.get('jobs')
                        if success.get('schema')!=2 or success.get('name')!='backup_media_remote' or success.get('status')!='OK' or success.get('copy')!='OK' or success.get('verification')!='rsync_transfer_verified' or not isinstance(success.get('runId'),str) or not success.get('runId') or not re.fullmatch(r'[a-f0-9]{64}',str(success.get('policySha256',''))) or not isinstance(jobs,list) or not jobs or not all(isinstance(j,dict) and type(j.get('exitCode')) is int and j['exitCode']==0 for j in jobs):
                            problem(label,'Media last-success receipt does not prove complete successful rsync jobs.')
                        elif timestamp(label,success,age_limit(key,default)):
                            lines.append('Last proven media copy: '+stamp(success['epoch'])+'; successful jobs='+str(len(jobs))+'; shares='+', '.join(safe(j.get('name','unknown'),60) for j in jobs[:8])+'.')
                            lines.append('Verification scope: rsync transferred-data verification; unchanged files use size/mtime. This is not a full mirror rehash or full restore test.')
                    sample=obj.get('mediaRestore')
                    if isinstance(sample,dict):lines.append('Transfer-linked restore sample: '+safe(sample.get('status','unknown'),40)+'; '+safe(sample.get('summary','No sample detail recorded'),650))
                    else:lines.append('Transfer-linked restore sample: not exported by this backup receipt; no successful sample is inferred.')
                else:
                    ack=read('vaultAck',label);request=read('vaultRequest',label)
                    if ack is not None:
                        if ack.get('schema')!=1 or ack.get('verification')!='sha256' or not isinstance(ack.get('requestId'),str) or not ack.get('requestId'):
                            problem(label,'ISS acknowledgement identity/SHA verification is invalid.')
                        elif timestamp(label,ack,age_limit(key,default),'verifiedAt'):
                            lines.append('Last ISS SHA-verified generation: '+safe(ack.get('source','not recorded'),220)+'; verified '+stamp(ack['verifiedAt'])+'.')
                            if request is not None:
                                if request.get('schema')!=1 or not isinstance(request.get('generation'),str) or not re.fullmatch(r'[a-f0-9]{64}',str(request.get('manifestSha256',''))) or not moment(request.get('completedAt')):
                                    problem(label,'Current vault completion request is invalid; delivery currency is unknown.')
                                else:
                                    expected_id=request['generation'].rstrip('/').split('/')[-1]+':'+request['manifestSha256']
                                    if ack['requestId']!=expected_id or ack.get('source')!=request['generation']:
                                        pending_ack=True;lines.append('Pending ISS protection: the latest completed local generation has not been acknowledged by this receipt. The owning backup consumer handles delivery.')
                                    else:lines.append('Latest completed local generation matches the delivered request identity.')
                    lines.append('Vault-linked restore sample: '+safe(obj.get('restoreDrill','not exported'),40)+'; recorded sample time='+stamp(obj.get('restoreDrillEpoch',0))+'. A not-due/skipped sample is not a newly passed test.')
            else:
                coverage=obj.get('restoreCoverage',{})
                db=obj.get('databases',{})
                if isinstance(coverage,dict) and isinstance(coverage.get('applications'),list):
                    apps=', '.join(safe(a,80) for a in coverage['applications'][:12] if isinstance(a,str))
                    facts='Applications checked: '+(apps or 'none')+'.'
                    if isinstance(db,dict):facts+=' Database checks: passed='+str(db.get('passed',0))+'; failed='+str(db.get('failed',0))+'; unverified='+str(db.get('unverified',0))+'.'
                    lines.append(facts)
                lines.append('Scope: only the producer-selected restore sample. A passed sample does not prove every app, media file or boot recovery path.')
            if key!='plex':active+=int(backup_outcome(key,label,obj,running,pending_ack))
            if key!='plex':next_action=outcomes[label]['step'] or 'No intervention indicated by this recorded result.'
            else:next_action='Review the native Plex maintenance finding.' if status_attention(status) else 'No new maintenance action was performed by reporting.'
            lines.append('Next action: '+next_action)
            blocks.append(lines)
        except (TypeError,ValueError,KeyError,AttributeError,OverflowError):problem(label,'Malformed producer fields; other sections continue independently.')
    label='Media container updates'
    try:
        obj=read('updates',label)
        if obj is not None:
            if obj.get('schema')!=1 or not isinstance(obj.get('items'),list) or not isinstance(obj.get('jobs'),list):
                problem(label,'Unsupported update journal or item/job structure.')
            elif timestamp(label,obj,3600):
                def media(row):
                    return isinstance(row,dict) and row.get('kind')=='docker' and bool(re.search(r'sonarr|radarr|sabnzbd|prowlarr|qbittorrent|recyclarr|bazarr|plex|kometa|metafusion|imagemaid|tautulli|seerr|lumunarr',str(row.get('name',''))+' '+str(row.get('identity','')),re.I))
                jobs=[r for r in obj['jobs'] if media(r)]
                pending=[r for r in jobs if r.get('status') in ('INTENT','VERIFYING','ATTENTION')]
                installed=[r for r in jobs if r.get('status')=='COMPLETED' and moment(r.get('verifiedAt')) and max(cutoff,saved.get('lastReportAt',0)+1)<=r['verifiedAt']<=now]
                invalid=[r for r in jobs if r.get('status')=='COMPLETED' and not moment(r.get('verifiedAt'))]
                if invalid:problem(label,'Completed update entries lack a valid verification timestamp; they are not counted as installed.')
                candidates=[r for r in obj['items'] if media(r) and r.get('available') is True and r.get('missingScans')==0]
                active+=sum(r.get('status')=='ATTENTION' for r in pending)
                completed+=len(installed)
                summary.append(f'Media-container updates: verified installations this period={len(installed)}; unresolved verification={len(pending)}; available candidates={len(candidates)}. Unchanged/up-to-date apps are omitted.')
                for status,rows in [('VERIFIED INSTALLED',installed),('VERIFICATION PENDING',pending)]:
                    if not rows:continue
                    lines=['',f'[{label}] {status} | {len(rows)} update(s)']
                    for r in rows[:4]:
                        lines.append('- '+safe(r.get('name','unknown'),80)+'; job='+safe(r.get('id','not recorded'),100)+'; state='+safe(r.get('status','unknown'),30)+'; verified='+stamp(r.get('verifiedAt',0)))
                        if status=='VERIFICATION PENDING':lines.append('  Evidence: '+safe(r.get('verificationDetail') or r.get('reason') or 'Native installation/readiness verification remains unresolved; native exit zero alone is not proof of success.',500))
                    if len(rows)>4:lines.append('Additional matching updates: '+str(len(rows)-4)+'; exact jobs remain in the update journal.')
                    if status=='VERIFICATION PENDING':lines.append('Review required outcomes: '+str(sum(r.get('status')=='ATTENTION' for r in rows))+'.')
                    lines.append('Next action: '+('No reinstall or rollback was performed; the coordinator verified the installed identity/configuration/readiness.' if status=='VERIFIED INSTALLED' else 'Allow scheduled verification to reconcile. Review ATTENTION outcomes using the coordinator recovery evidence; this report never forces an update or rollback.'))
                    blocks.append(lines)
                groups=defaultdict(list)
                for r in candidates:
                    since=r.get('candidateSeenAt');holds=r.get('holds',{})
                    code='CANDIDATE';why='Eligible candidate awaiting coordinator checks/maintenance slot; no hold evidence supplied.'
                    if r.get('checkStatus')!='VERIFIED':code='CHECK UNVERIFIED';why='Candidate check is not currently verified; no installation inferred.'
                    elif isinstance(holds,dict) and holds.get('reasons'):
                        reasons=holds['reasons']
                        if not isinstance(reasons,list) or not all(isinstance(h,dict) for h in reasons):raise ValueError('Invalid holds')
                        code=', '.join(sorted({safe(h.get('code','unknown'),60) for h in reasons}))
                        why='; '.join(safe(h.get('reason','No reason supplied'),250) for h in reasons[:3])
                        if not moment(holds.get('at')) or now-holds['at']>3600:why+=' [Hold assessment is stale/unverified; no continuing lock is inferred.]'
                    if not moment(r.get('checkedAt')) or now-r['checkedAt']>86400:
                        why+=' [Candidate check is older than 24 hours or unavailable; current availability is unverified.]'
                    prolonged=moment(since) and now-since>=age_limit('updateHold',48*3600)
                    if prolonged:active+=1
                    groups[('PROLONGED CANDIDATE' if prolonged else 'CANDIDATE',code)].append((r,why))
                for (state,code),rows in sorted(groups.items()):
                    lines=['',f'[{label}] {state} | {len(rows)} app(s) | {code}']
                    for r,why in rows[:3]:
                        lines.append('- '+safe(r.get('name','unknown'),80)+'; first candidate observed='+stamp(r.get('candidateSeenAt',0))+'; last checked='+stamp(r.get('checkedAt',0)))
                        lines.append('  Recorded hold: '+why)
                    if len(rows)>3:lines.append('Additional matching candidates: '+str(len(rows)-3)+'.')
                    lines.append('Next action: the coordinator retries in its eligible windows. Candidate age is not continuous-lock duration; no app or lock was changed by reporting.')
                    blocks.append(lines)
    except (TypeError,ValueError,KeyError,AttributeError,OverflowError):problem(label,'Malformed update journal fields; verified installation is not inferred and other report sections remain available.')
    notify=bool(active or warnings or completed or operated)
    return blocks,summary,active,warnings,states,completed,notify

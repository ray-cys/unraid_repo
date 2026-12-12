"""Read-only weekly effectiveness from exact producer lifecycle records, not guesses."""
def automation_effectiveness(data, now, cutoff):
    def obj(v):return v if isinstance(v,dict) else {}
    def seq(v):return v if isinstance(v,list) else []
    def epoch(v):return isinstance(v,(int,float)) and not isinstance(v,bool) and 0<v<=now
    health=obj(obj(data.get('mediaProducers')).get('health'))
    issues=seq(health.get('issues'))
    if not issues: issues=seq(obj(health.get('snapshot')).get('issues'))
    automatic=[r for r in issues if isinstance(r,dict) and r.get('active') is False and epoch(r.get('resolvedAt')) and r['resolvedAt']>=cutoff and r.get('resolutionKind') in ('automatic','auto_reconciled','reconciled','import_verified','cleanup_verified')]
    reconciled=seq(health.get('reconciledThisWeek'))
    exact_reconciled={(r.get('app'),r.get('id'),r.get('arrReconciledAt')) for r in reconciled if isinstance(r,dict) and epoch(r.get('arrReconciledAt')) and r['arrReconciledAt']>=cutoff}
    # Different counters remain separate: lifecycle closures can refer to the
    # same exact download as a reconciliation; never add them into one total.
    work=obj(data.get('operationalWork'));fresh=work.get('schema')==1 and epoch(work.get('observedAt')) and now-work['observedAt']<=7200
    rows=[r for r in seq(work.get('work')) if isinstance(r,dict) and isinstance(r.get('missedEligibleOpportunities',0),int) and not isinstance(r.get('missedEligibleOpportunities'),bool) and r.get('missedEligibleOpportunities',0)>=0] if fresh else []
    progressing=[r for r in rows if r.get('pending') is True and not r.get('sourceUnverified') and r.get('missedEligibleOpportunities',0)<2]
    stalled=[r for r in rows if r.get('pending') is True and r.get('scheduled') is True and not r.get('sourceUnverified') and r.get('missedEligibleOpportunities',0)>=2]
    oldest=min((r for r in stalled if epoch(r.get('blockedSince'))),key=lambda r:r['blockedSince'],default=None)
    lines=['AUTOMATION EFFECTIVENESS',f'Exact download reconciliations this week: {len(exact_reconciled)}; explicitly automatic issue closures: {len(automatic)} (overlap possible; not added).']
    import statistics
    administrative=[r for r in issues if isinstance(r,dict) and r.get('active') is False and epoch(r.get('resolvedAt')) and r['resolvedAt']>=cutoff and any(x in str(r.get('resolutionKind','')).lower() for x in ('manual','operator','dismiss','archiv'))]
    durations=[r['resolvedAt']-r['firstSeen'] for r in automatic if epoch(r.get('firstSeen')) and r['resolvedAt']>=r['firstSeen']]
    median=(f"{statistics.median(durations)/60:.0f} min ({len(durations)} recorded samples)" if durations else 'not established from verified records')
    lines.append(f'Verified automatic resolution time: median {median}; user/administrative closures: {len(administrative)} (not automatic recoveries).')
    from collections import Counter
    blockers=Counter(str(r.get('classification','Unknown')).replace('_',' ').lower() for r in issues if isinstance(r,dict) and r.get('active') is True and r.get('severity') in ('WARNING','ERROR') and r.get('stage')!='awaiting-archival')
    if blockers: lines.append('Top current blocker groups: '+ '; '.join(f'{k}: {v}' for k,v in blockers.most_common(3))+'. Exact items/actions remain in their owner groups.')
    if fresh:
        lines.append(f'Pending workflows: {len(progressing)} without repeated eligible misses; {len(stalled)} repeatedly deferred despite eligible opportunities.')
        if oldest:
            import re
            reason=re.sub(r'(api[_-]?key|token|password)=([^\s&;]+)',r'\1=redacted',str(oldest.get('blocker','Owner evidence requires review')),flags=re.I)
            reason=re.sub(r'/(?:mnt|boot|run)/[^\s;]+','recorded path',reason).replace('\n',' ')[:180]
            lines.append('Oldest repeatedly blocked owner: '+str(oldest.get('name','unknown'))+' — '+reason+'. Saved --explain evidence gives the next retry.')
    else:lines.append('Pending-work coverage unavailable/stale; no healthy backlog result inferred.')
    handoffs=[r for r in seq(data.get('handoffSummary')) if isinstance(r,dict)]
    verified=sum(r.get('stage')=='verified' and epoch(r.get('verifiedAt')) and r['verifiedAt']>=cutoff for r in handoffs)
    repeated=sum(isinstance(r.get('missedEligibleOpportunities'),int) and r['missedEligibleOpportunities']>=2 and r.get('stage')!='verified' for r in handoffs)
    if handoffs:lines.append(f'Cleanup handoffs: {verified} verified this week; {repeated} repeatedly deferred after explicit admission. Accepted requests are not completed cleanup.')
    for record in seq(data.get('spaceHeadroom')):
        if not isinstance(record,dict) or record.get('schema')!=1 or not epoch(record.get('epoch')) or now-record['epoch']>7*86400:continue
        if record.get('status')=='SHORTFALL':lines.append(str(record.get('owner','Producer'))+': last admitted-space check lacked '+str(record.get('shortfallBytes',0))+' bytes; protected backups/recovery retained. This is recorded preflight evidence, not current free space.')
    return lines

"""Action-focused presentation of validated weekly producer blocks.

Adapters retain native identities and proof. This reducer changes reporting only:
no title-based cross-producer joins, absence-based recovery or corrective actions.
"""
def weekly_presentation(families, issues, latest_start, data, now, cutoff, safe, stamp,
                        advice, maximum, completed_updates, summaries):
    from collections import defaultdict
    import re, datetime
    buckets={name:{} for name in ('attention','progress','completed','history')}
    def add(section,key,title,finding,action='',step='',detail=()):
        group=buckets[section].setdefault(key,dict(title=title,findings=[],actions=[],steps=[],details=[]))
        for field,value in (('findings',finding),('actions',action),('steps',step)):
            if value and value not in group[field]:group[field].append(value)
        for line in detail:
            line=safe(line,4000)
            if line and line not in group['details']:group['details'].append(line)
    def value(block,prefixes):
        return next((line.split(':',1)[1].strip() for line in block[2:] if line.startswith(prefixes)), '')
    def compact_reason(text):
        text=re.sub(r'; reference: .*$', '',text)
        text=re.sub(r'(?:\(redacted\)|https?://\S+)?/library/sections/\S*\?\S+', 'Plex bulk request',text)
        text=re.sub(r'(?<![A-Za-z0-9])/(?:mnt|boot|run|config)/[^\s;]+', 'recorded path',text)
        return safe(text,300)
    def human_bytes(size):
        for scale,unit in ((1073741824,'GiB'),(1048576,'MiB'),(1024,'KiB')):
            if size>=scale:return str(round(size/scale,2))+' '+unit
        return str(size)+' B'
    def update_hold(text):
        labels=[]
        for pattern,label in (
            (r'observation hold|stability hold','Candidate stability period'),
            (r'protected scheduled|finish-by buffer','Scheduled work must finish first'),
            (r'outside.*window|next.*window','Approved update window'),
            (r'daily.*limit','Daily update limit'),
            (r'backup.*(required|overdue|unverified)|verified backup required','Verified backup required'),
            (r'producer|active.*job|transcod|application.*busy','Application work must finish first'),
            (r'unverified|unavailable|invalid','Update evidence needs review')):
            if re.search(pattern,text,re.I):labels.append(label)
        if labels:return '; '.join(labels[:3])+'.'
        clause=compact_reason(text.split(';',1)[0]).strip()
        return clause if len(clause)<=140 else clause[:140].rsplit(' ',1)[0]+'…'
    # Current native parent IDs are the only cross-producer join key. A title
    # remains local to its producer when no such proof is available.
    pipeline_ids={}
    for family,blocks in families.items():
        for block in blocks:
            if len(block)<2:continue
            heading=re.sub(r'^\d+\. ', '',block[1]);owner=heading.split(']',1)[0].lstrip('[')
            entity=value(block,('Entity key:',))
            title=heading.split('] ',1)[-1].split(' | ')[0]
            key=('entity',entity) if entity else (family,owner) if family=='protection' and owner in ('Media backup','Vault backup','Restore drill') else (family,heading)
            if family=='pipeline' and entity:pipeline_ids[entity]=heading.split(' | ')[0]
            if entity in pipeline_ids: title=pipeline_ids[entity]
            else:title=heading.split(' | ')[0] if family!='health' else heading
            details=[line for line in block[2:] if not line.startswith(('Entity key:','Action taken:','Next action:','Next step:','Recommended next step:'))]
            step=value(block,('Recommended next step:','Next step:','Next action:','Recommended action:'))
            if 'COVERAGE UNVERIFIED' in heading:
                add('attention',key,'['+owner+'] Evidence unavailable',compact_reason(value(block,('Finding:',)) or ' '.join(details)),step='Check the affected producer and its current evidence in the attachment.',detail=details);continue
            if family=='health':
                # Shorten release labels for display only. Identity keys above
                # remain exact native IDs or the original producer heading.
                if entity not in pipeline_ids:
                    display=heading.split(' | ',1)[-1]
                    match=re.match(r'^(.*?)[. _-]+(S[0-9]{1,2}(?:E[0-9]{1,3})?)(?:[. _-]|$)',display,re.I)
                    if match:title='['+owner+'] '+match[1].replace('.',' ')+' — '+match[2].upper()
                counts=re.search(r'Current findings: (\d+);.*?: (\d+)', '\n'.join(block))
                current=int(counts[1]) if counts else 0
                if not current:
                    # Lifecycle closure alone does not establish successful import.
                    add('history',key,title,'Producer closed reporting records; import/recovery is not inferred.',detail=details);continue
                reasons=[]
                for line in block:
                    m=re.match(r'- Review: (.*?); (\d+) related record',line)
                    if m:reasons.append(m[1].replace('_',' ').lower()+' ('+m[2]+')')
                evidence=next((compact_reason(line.strip()) for line in block if line.startswith('  ') and not line.lstrip().startswith('Additional')), '')
                add('attention',key,title,'; '.join(reasons) or str(current)+' current warning(s)',
                    '',
                    'Review the release-to-series/movie match in Arr before importing.' if any('manual' in r or 'pack' in r for r in reasons) else 'Confirm the historical import/cancellation before dismissing the attempt.' if any('download flow review required' in reason for reason in reasons) else 'Check the current library file/path; guarded cleanup retries automatically.' if any('sab stranded media' in reason for reason in reasons) else 'Review the native import/storage blocker shown above.',detail=details)
                if any('manual' in reason for reason in reasons) and 'matching series via grab history' in evidence:
                    evidence='Sonarr matched grab history, but release identity did not meet its automatic-import rules.'
                elif any('sab stranded media' in reason for reason in reasons):
                    evidence=('Last cleanup blocker: '+evidence.split('Cleanup preserved:',1)[1].strip()) if 'Cleanup preserved:' in evidence else 'Completed payload remains on disk; current import/destination proof remains unverified.'
                elif any('download flow review required' in reason for reason in reasons):
                    evidence='Download is absent from current queues/history; import or cancellation remains unverified.'
                if any('sab stranded media' in reason for reason in reasons):
                    buckets['attention'][key]['findings']=[]
                    evidence='Completed download retained because its current library destination is not verified.'
                if any('manual' in reason for reason in reasons) and evidence:
                    buckets['attention'][key]['findings']=[]
                    evidence=str(current)+' import warning(s): '+evidence
                if evidence:add('attention',key,title,evidence)
                continue
            if family=='pipeline':
                facts=[line for line in block[2:] if line and not line.startswith(('Entity key:','Pipeline stages:','Action taken:','Next step:','Recommended next step:'))]
                # Missing monitored media and subtitle waits belong to native
                # acquisition. Promote only explicit failed/error evidence.
                failure=any(re.search(r'\bfailed\b|\bunreachable\b|\berror\b',line,re.I) for line in facts)
                section='attention' if failure else 'progress'
                if key in buckets['attention']:section='attention'
                add(section,key,title,' '.join(facts),'',step if failure else '',detail=details);continue
            if family=='metafusion':
                codes=value(block,('Related native findings:',))
                finding=value(block,('Finding:',)) or 'Native processing requires review.'
                if 'episode_layout_conflict' in codes:finding='Episode layout conflicts with the expected ordering.';step="Review this series' episode layout in MetaFusion."
                elif 'episode_order_unresolved' in codes:finding='Episode ordering could not be resolved safely.';step="Review this series' ordering in MetaFusion; do not force a mapping."
                elif 'different' in codes:finding='Plex metadata/artwork differs from the intended output.';step='Review the remaining output mismatch in MetaFusion.'
                elif codes:
                    finding+=' Native reason: '+codes.split('; ',1)[-1]+'.'
                if 'Additional actionable' in title:
                    finding=re.sub(r' findings exceed the producer example limit\.', ' additional findings are available in MetaFusion.',finding)
                    step='Review the remaining queue in MetaFusion; these titles were not included in its export.'
                add('attention',key,title,finding,step=step,detail=details);continue
            if family=='jobs':
                terminal=bool(re.search(r'\] (?:RESOLVED|RECOVERED|COMPLETED|OK)\b',heading))
                section='completed' if terminal else 'attention'
                finding=value(block,('Message:','Reason:','Finding:','Condition:')) or 'Native job evidence needs review.'
                if terminal:finding=value(block,('Verified resolved:',)) or 'Native recovery was verified for the earlier job finding.'
                add(section,key,'['+owner+'] '+('Recovery recorded' if terminal else 'Job needs review'),compact_reason(finding),step=step if not terminal else '',detail=details);continue
            if family=='media':
                if owner=='Media integrity':
                    native=data.get('mediaProducers',{}).get('integrity',{}).get('snapshot',{})
                    actionable=any(type(native.get(k)) is int and native[k]>0 for k in ('actionableFindings','replacementCandidates','recoveryAttention')) or native.get('status')=='FAILED'
                    if not actionable:
                        add('history',key,'[Media integrity] Coverage',value(block,('Finding:',)),detail=details);continue
                    counts=[str(native[k])+' '+label for k,label in (('replacementCandidates','replacement candidate(s)'),('actionableFindings','check finding(s)'),('recoveryAttention','recovery blocker(s)')) if type(native.get(k)) is int and native[k]>0]
                    add('attention',key,'[Media integrity] Verification/replacement',('; '.join(counts)+'.') if counts else 'Audit/verifier evidence needs review; corruption is not established.',step='Review the affected verification or recovery blocker in the attachment; only confirmed corruption can qualify for replacement.',detail=details);continue
                if owner=='Media cleanup':
                    section='attention' if re.search(r'\bFAILED\b|\bWARNING\b',heading) else 'progress' if re.search(r'\bDEFERRED\b|\bRUNNING\b',heading) else 'completed'
                    if section=='completed':continue # Seven-day proven counters below.
                    add(section,key,title,value(block,('Reason:',)) or 'Cleanup has pending work.',step='Scheduled cleanup retries pending work.' if section=='progress' else 'Review the failed cleanup check in the attachment; completed work remains retained.',detail=details);continue
            if family=='protection':
                if owner=='Media container updates':
                    if 'VERIFIED INSTALLED' in heading:continue # One verified total, no job dump.
                    if 'CANDIDATE' in heading:
                        unknown='CHECK UNVERIFIED' in heading or any('stale/unverified' in x or 'older than 24 hours' in x for x in block)
                        prolonged='PROLONGED CANDIDATE' in heading and not re.search(r'\| (?:window|schedule|observation|stability)(?:,|$)',heading,re.I)
                        section='attention' if unknown or prolonged else 'progress'
                        # Age alone is not a continuous lock or failed update.
                        candidates=[]
                        for line in details:
                            if line.startswith('- '):candidates.append([line[2:].split(';',1)[0],'Awaiting the next eligible check.'])
                            elif line.strip().startswith('Recorded hold:') and candidates:candidates[-1][1]=update_hold(line.split(':',1)[1].strip())
                        finding=' '.join(name+': '+reason for name,reason in candidates[:3])
                        if len(candidates)>3:finding+=' '+str(len(candidates)-3)+' additional candidates in the attachment.'
                        add(section,(owner,'candidates',section),'[Media container updates] Waiting candidates',
                            finding or 'Update candidate evidence requires review.',
                            step='Review the recorded hold if it persists; the coordinator retries automatically.' if section=='attention' else 'Waiting for the next eligible maintenance check; no action needed now.',detail=details);continue
                    needs_review=any(re.match(r'Review required outcomes: [1-9][0-9]*\.',line) for line in block)
                    add('attention' if needs_review else 'progress',key,title,
                        'Installed update verification needs review. '+compact_reason(value(block,('  Evidence:','Evidence:'))) if needs_review else 'Update installed; follow-up verification is pending.',step='Review the coordinator verification check in the attachment.' if needs_review else 'Automatic verification continues; no action needed now.',detail=details);continue
                outcome=data.get('weeklyBackupOutcomes',{}).get(owner)
                if owner in ('Media backup','Vault backup','Restore drill') and isinstance(outcome,dict):
                    add(outcome['section'],key,outcome['title'],outcome['finding'],step=outcome['step'],detail=details)
                    continue
                if owner in ('Media backup','Vault backup','Restore drill'):
                    add('attention',key,'['+owner+'] Evidence unavailable','Current backup outcome could not be validated.',step='Review the producer receipt in the attached report.',detail=details)
                    continue
                if owner=='Plex database maintenance':
                    counts=dict(re.findall(r'\b(processed|successful|failed|repaired|healthy|warnings|errors|recovered)=([0-9]+)\b',' '.join(details)))
                    failed=bool(re.search(r'\bFAILED\b|\bWARNING\b|\bATTENTION\b|\bERROR\b',heading))
                    if failed:
                        finding='Plex database maintenance reported '+', '.join(v+' '+k for k,v in counts.items() if k in ('failed','warnings','errors') and int(v))+'.' if any(int(counts.get(k,0)) for k in ('failed','warnings','errors')) else 'Plex database maintenance recorded a warning or failure.'
                        add('attention',key,'[Plex database maintenance] Review needed',finding,step='Review the affected Plex instance and database check in the attachment.',detail=details)
                    elif any(int(counts.get(k,0)) for k in ('repaired','recovered')):
                        add('completed',key,'[Plex database maintenance] Repair/recovery completed','; '.join(v+' '+k for k,v in counts.items() if k in ('repaired','recovered') and int(v))+'.',detail=details)
                    else:add('history',key,title,'Latest recorded database maintenance evidence.',detail=details)
                else:add('attention',key,title,compact_reason(value(block,('Finding:','Recorded outcome:')) or 'Current producer outcome needs review.'),step=step,detail=details)
                continue
            add('attention',key,title,' '.join(details[:2]),step=step,detail=details)
    # Merge pending pipeline facts into a current blocker for the same proven ID.
    for key in list(buckets['progress']):
        if key in buckets['attention']:
            pending=buckets['progress'].pop(key);target=buckets['attention'][key]
            for field in ('findings','actions','steps','details'):
                target[field].extend(x for x in pending[field] if x not in target[field])
    for issue in issues:
        context=issue.get('context') or {};category,step,_=advice(issue.get('message',''),context)
        current=bool(latest_start and latest_start in issue.get('affectedRuns',[]))
        resolved=bool(issue.get('resolvedAt'))
        section='completed' if resolved else 'attention' if current else 'history'
        library=context.get('library') or 'Library not identified';item=context.get('item') or ''
        key=('kometa',library,item,category)
        title='[Kometa] '+library+' — '+category
        message='Earlier '+category.lower()+' finding cleared in two completed runs.' if resolved else compact_reason(str(issue.get('message','')))
        add(section,key,title,message,
            'Two completed runs checked the same scope without this finding.' if resolved else '',
            step if current and not resolved else '',
            ['Message: '+str(issue.get('message','')),'Last observed: '+stamp(issue.get('lastSeen',0)),
             'Reference: '+str(issue.get('id','not recorded')),
             'Status: '+('verified resolved' if resolved else 'observed in latest recorded run' if current else 'historical; not re-observed, resolution unverified')])
    if completed_updates:
        add('completed',('updates','verified'),'[Media container updates]',str(completed_updates)+' Docker update(s) installed and verified.')
    for summary in summaries:
        if summary.startswith('Media health actions this period:'):
            count=re.search(r'exact-target reconciliations=([0-9]+)',summary)
            if count and int(count[1]):add('completed',('health','reconciliations'),'[Media health]',count[1]+' download issue(s) automatically reconciled.',detail=[summary])
        if summary.startswith('Cleanup sampled seven-day'):
            measures=dict(re.findall(r'([A-Za-z -]+)=([0-9]+)',summary.split('):',1)[-1]))
            phrases=[]
            for field,label in (('retired','Arr entries retired'),('sidecars moved','sidecars sent to the recycle bin'),('empty folders removed','empty folders removed'),('SAB payloads quarantined','SAB payloads quarantined')):
                value_count=measures.get(field) or measures.get(' '+field)
                if value_count and int(value_count):phrases.append(value_count+' '+label)
            purged=measures.get(' SAB quarantine bytes purged') or measures.get('SAB quarantine bytes purged')
            if purged and int(purged):phrases.append(human_bytes(int(purged))+' of expired SAB quarantine removed')
            if phrases:add('completed',('cleanup','counters'),'[Media cleanup] Observed actions','; '.join(phrases)+'.',detail=[summary])
    invalid_movement=next((line for line in summaries if line.startswith('Movement receipt invalid')), '')
    if invalid_movement:add('attention',('torrent','evidence'),'[Torrent transfers] Evidence unavailable','Movement receipt invalid; totals unverified.',step='Review the torrent movement receipt; existing media remains unchanged.',detail=[invalid_movement])
    movement=next((line for line in summaries if line.startswith('Completed transfers:')), '')
    if movement and not re.search(r'^Completed transfers: 0 file\(s\), 0\.00 GiB',movement):
        growth=next((line for line in summaries if line.startswith('Logical destination change:')), '')
        partial=any(line.startswith('Coverage is partial:') for line in summaries)
        add('completed',('torrent','movement'),'[Torrent transfers]',movement+' '+growth+(' Coverage is partial; confirmed transfers only.' if partial else ''),detail=[line for line in summaries if line.startswith(('Completed transfers:','Logical destination change:','Coverage is partial:'))])
    archive_waits=defaultdict(list)
    for row in data.get('mediaProducers',{}).get('health',{}).get('snapshot',{}).get('issues',[]):
        if row.get('active') is True and row.get('stage')=='awaiting-archival':
            archive_waits[row.get('app','Arr')].append(row)
    for app,rows in archive_waits.items():
        add('progress',('archive-wait',app),'[Media health] Historical attempts awaiting archival',
            str(len(rows))+' '+app+' historical download record(s) await guarded automatic archival; original outcomes remain unverified.',
            step='No acknowledgement required; automatic checks continue.',detail=[str(r) for r in rows])
    retirement=data.get('retirementReview',{})
    if retirement.get('available') is True:
        stages=defaultdict(list)
        removed=[];cancelled=[]
        def retirement_epoch(value):
            try:
                parsed=datetime.datetime.fromisoformat(str(value).replace('Z','+00:00'))
                return int(parsed.timestamp()) if parsed.tzinfo is not None else 0
            except (ValueError,TypeError,OverflowError):return 0
        native=data.get('pipelineSnapshot',{})
        current_series={r.get('id'):r for r in native.get('series',[])}
        current_movies={r.get('id'):r for r in native.get('movies',[])}
        for row in retirement.get('rows',[]):
            if row.get('stage')=='removed':
                if cutoff<=retirement_epoch(row.get('removedAt'))<=now:removed.append(row)
                continue
            if cutoff<=retirement_epoch(row.get('cancelledAt'))<=now:cancelled.append(row)
            current=(current_series if row.get('app')=='Sonarr' else current_movies).get(row.get('id'))
            if current is not None:
                labels=current.get('tagLabels',[])
                row=dict(row,title=current.get('title',row.get('title')))
                if 'keep-in-arr' in labels:
                    row['stage']='protected';row['reason']='Current native keep-in-arr override; catalogue entry retained.'
                elif row.get('stage')=='approval' and ('retire-series' in labels or current.get('status')=='ended'):continue
                elif row.get('stage')=='protected':continue
                elif row.get('app')=='Sonarr' and row.get('stage')=='holding' and current.get('status')!='ended' and 'retire-series' not in labels:
                    row['stage']='approval';row['reason']='Current retire-series permission absent; pending hold cancellation on next cleanup.'
            if row.get('stage') in ('approval','protected','blocked'):stages[row['stage']].append(row)
        for stage,rows in stages.items():
            title={'approval':'[Media retirement] Continuing-series approvals','protected':'[Media retirement] Protected catalogue entries','blocked':'[Media retirement] Retirement blockers'}[stage]
            add('attention' if stage=='approval' else 'progress',('retirement',stage),title,
                str(len(rows))+' item(s): '+ '; '.join(str(r.get('title','Unknown title')) for r in rows[:4])+(' (more in attachment)' if len(rows)>4 else '')+'.',
                'Arr entries retained.',
                'Add retire-series only if you want future episodes abandoned and the series retired; keep-in-arr always prevents retirement.' if stage=='approval' else 'No action needed if protection is intentional; otherwise review the retirement blocker in the attachment.',
                detail=[str(r) for r in rows])
        if removed or cancelled:
            cleanup=buckets['completed'].get(('cleanup','counters'))
            # These are parallel summaries from the same cleanup owner. Keep the
            # retirement detail with its matching weekly count, not a second card.
            if cleanup and any(re.search(r'(?<![0-9])'+str(len(removed))+r' Arr entries retired(?:;|\.)',fact) for fact in cleanup['findings']):
                cleanup['actions'].append('Retirement removed Arr entries; library files were not deleted.')
                if cancelled:cleanup['findings'].append(str(len(cancelled))+' retirement hold cancellation(s) recorded.')
                cleanup['details'].extend(str(r) for r in removed+cancelled)
            else:
                add('completed',('retirement','outcomes'),'[Media retirement] Verified catalogue outcomes',
                    str(len(removed))+' entries removed; '+str(len(cancelled))+' hold cancellations recorded this week.',
                    'Removed entries from Arr; library files were not deleted by retirement.',
                    detail=[str(r) for r in removed+cancelled])
    conflicts=data.get('scheduleConflicts',{})
    for protected in (False,True):
        rows=[r for r in conflicts.get('risks',[]) if r.get('protected') is protected]
        if not rows:continue
        descriptions=[r['source']+' → '+r['target']+': next '+stamp(r['nextAt'])+'; measured maximum '+str(round(r['runtimeSeconds']/60,1))+'m from '+str(r['samples'])+' completed runs; projected overlap up to '+str(round(r['overlapSeconds']/60,1))+'m ('+str(r['occurrences'])+' slot(s)/7 days)' for r in rows]
        add('progress' if protected else 'attention',('schedule-conflicts',protected),
            '[Scheduling] Maintenance-protected waits' if protected else '[Scheduling] Potential run overlaps',
            '; '.join(r['source']+' may overlap '+r['target']+' at '+stamp(r['nextAt'])+' by up to '+str(round(r['overlapSeconds']/60,1))+' minutes' for r in rows[:3])+'.',
            'Forecast only; no observed failure or schedule change.',
            'Maintenance guards handle these waits; no action needed unless they are disruptive.' if protected else 'Review the timing gap if runs repeatedly overlap; schedules were not changed.',
            detail=descriptions)
    if conflicts.get('coverage'):
        add('history',('schedule-coverage',),'[Scheduling] Evidence limits',
            '; '.join(conflicts['coverage']),
            'No overlap is inferred where native timing or three recent completed runtimes are unavailable.',
            'Runtime samples accumulate on the existing report schedule; no additional job is installed.')
    if 'schedulePolicy' in data and data.get('schedulePolicy',{}).get('valid') is not True:
        add('attention',('schedule','unverified'),'[Weekly schedule] Native timing unverified','Read-only native schedule could not be validated; existing report deadline retained.','No cron entries changed.','Review the enabled User Scripts schedule.')
    attention=list(buckets['attention'].values());progress=list(buckets['progress'].values());completed=list(buckets['completed'].values());history=list(buckets['history'].values())
    attention.sort(key=lambda x:(not bool(re.search(r'backup|Evidence unavailable|Restore|verification',x['title'],re.I)),x['title']))
    def email_groups(groups):
        grouped={}
        for group in groups:
            owner=group['title'].split(']',1)[0]+']'
            signature=(owner,tuple(group['findings']),tuple(group['actions']),tuple(group['steps']))
            if signature not in grouped:grouped[signature]=dict(group,members=[])
            grouped[signature]['members'].append(group['title'])
        result=[]
        for group in grouped.values():
            if len(group['members'])>1:
                owner=group['title'].split(']',1)[0]+']'
                group['title']=owner+' '+str(len(group['members']))+' affected items'
            result.append(group)
        return result
    def render(group,detailed=False):
        facts=group['findings'] if detailed else group['findings'][:3]
        rows=['',group['title'],'Finding: '+safe(' '.join(facts),1800 if detailed else 500)]
        if not detailed and len(group.get('members',[]))>1:
            names=[title.split('] ',1)[-1] for title in group['members']]
            rows.append('Affected: '+safe('; '.join(names[:3]),240)+(' (others in attachment)' if len(names)>3 else ''))
        if group['actions']:rows.append('Action: '+safe(' '.join(group['actions']),900 if detailed else 220))
        if group['steps']:rows.append('Next step: '+safe(' '.join(group['steps']),900 if detailed else 260))
        if detailed:rows+=['Evidence:']+group['details']
        return rows
    limit=min(8,max(1,maximum));email=['MEDIA STACK WEEKLY REVIEW',
        'Period: '+stamp(cutoff)+' to '+stamp(now),str(len(attention))+' tracked issue group(s) need attention.']
    email_attention=email_groups(attention);selected=[];seen_owners=set()
    for group in email_attention:
        owner=group['title'].split(']',1)[0]
        if owner not in seen_owners and len(selected)<limit:selected.append(group);seen_owners.add(owner)
    for group in email_attention:
        if len(selected)>=limit:break
        if group not in selected:selected.append(group)
    if selected:
        email+=['','NEEDS YOUR ATTENTION']
        for group in email_attention:
            if group in selected:email+=render(group)
        if len(email_attention)>limit:email+=['',str(len(email_attention)-limit)+' additional review group(s) are in the attachment.']
    else:email+=['No action needed from you based on the available evidence.']
    native_waits=[g for g in progress if g['title'].startswith('[Media pipeline]')]
    others=email_groups([g for g in progress if g not in native_waits])
    if progress:
        email+=['','AUTOMATION IN PROGRESS']
        for group in others[:4]:email+=render(group)
        if len(others)>4:email.append(str(len(others)-4)+' additional in-progress group(s) are in the attachment.')
        if native_waits:email.append(str(len(native_waits))+' title group(s) await native acquisition/import/subtitles; no action needed for waiting alone.')
    if completed:
        email+=['','COMPLETED THIS WEEK']
        done=email_groups(completed)
        for group in done[:5]:email+=render(group)
        if len(done)>5:email.append(str(len(done)-5)+' additional completed action group(s) are in the attachment.')
    # One compact effectiveness view; per-item decisions remain in their owner groups.
    effectiveness=automation_effectiveness(data,now,cutoff)
    email+=['']+effectiveness
    detailed=['USER SCRIPT OUTCOME REPORT v1','Media Stack Weekly Review','Period: '+stamp(cutoff)+' to '+stamp(now)]
    for heading,groups in [('NEEDS YOUR ATTENTION',attention),('AUTOMATION IN PROGRESS',progress),('COMPLETED THIS WEEK',completed),('HISTORICAL / RECOVERY UNVERIFIED',history)]:
        detailed+=['',heading]
        for group in groups:detailed+=render(group,True)
    detailed+=['']+effectiveness
    detailed+=['','EVIDENCE COUNTS AND LIMITS']+list(dict.fromkeys(summaries))
    # Leave room below the attachment limit; omit whole evidence lines, never
    # truncate a Unicode character or mislabel a partial export as complete.
    bounded=[];used=0
    for line in detailed:
        size=len(line.encode('utf-8'))+1
        if used+size>880000:
            bounded+=['','Report size limit reached; remaining native detail stays in producer state.'];break
        bounded.append(line);used+=size
    detailed=bounded
    return {'body':'\n'.join(email),'fullBody':'\n'.join(detailed),'actionable':len(attention),
            'actionGroups':len(attention),'progressGroups':len(progress),'completedGroups':len(completed),
            'historicalGroups':len(history)}

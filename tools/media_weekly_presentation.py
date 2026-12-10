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
        return safe(text,480)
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
                add('attention',key,'['+owner+'] Evidence unavailable',value(block,('Finding:',)) or ' '.join(details),step=step,detail=details);continue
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
                    'Producer retained the finding; no verified corrective outcome is recorded.',
                    'Check the native import identity/mapping.' if any('manual' in r or 'pack' in r for r in reasons) else 'Confirm the historical import/cancellation before dismissing the attempt.' if any('download flow review required' in reason for reason in reasons) else 'Review the exact library-file identity or path blocker; guarded cleanup retries automatically.' if any('sab stranded media' in reason for reason in reasons) else 'Review the native import/storage blocker shown above.',detail=details)
                if any('manual' in reason for reason in reasons) and 'matching series via grab history' in evidence:
                    evidence='Sonarr matched grab history, but release identity did not meet its automatic-import rules.'
                elif any('sab stranded media' in reason for reason in reasons):
                    evidence=('Last cleanup blocker: '+evidence.split('Cleanup preserved:',1)[1].strip()) if 'Cleanup preserved:' in evidence else 'Completed payload remains on disk; current import/destination proof remains unverified.'
                elif any('download flow review required' in reason for reason in reasons):
                    evidence='Download is absent from current queues/history; import or cancellation remains unverified.'
                if evidence:add('attention',key,title,evidence)
                continue
            if family=='pipeline':
                facts=[line for line in block[2:] if line and not line.startswith(('Entity key:','Pipeline stages:','Action taken:','Next step:','Recommended next step:'))]
                # Missing monitored media and subtitle waits belong to native
                # acquisition. Promote only explicit failed/error evidence.
                failure=any(re.search(r'\bfailed\b|\bunreachable\b|\berror\b',line,re.I) for line in facts)
                section='attention' if failure else 'progress'
                if key in buckets['attention']:section='attention'
                add(section,key,title,' '.join(facts),'Native acquisition/import/subtitle automation owns the next action.',step if failure else '',detail=details);continue
            if family=='metafusion':
                add('attention',key,title,(value(block,('Finding:',)) or ' '.join(details))+(' '+value(block,('Related native findings:',)).split(';',1)[0]+' related native findings.' if 'episode_order_unresolved' in value(block,('Related native findings:',)) else ' '+value(block,('Related native findings:',))),
                    'MetaFusion retained the finding for its own processing.',step,details);continue
            if family=='jobs':
                terminal=bool(re.search(r'\] (?:RESOLVED|RECOVERED|COMPLETED|OK)\b',heading))
                section='completed' if terminal else 'attention'
                add(section,key,title,value(block,('Reason:','Finding:','Condition:')) or ' '.join(details[:2]),step=step,detail=details);continue
            if family=='media':
                if owner=='Media integrity':
                    native=data.get('mediaProducers',{}).get('integrity',{}).get('snapshot',{})
                    actionable=any(type(native.get(k)) is int and native[k]>0 for k in ('actionableFindings','replacementCandidates','recoveryAttention'))
                    if not actionable:
                        add('history',key,'[Media integrity] Coverage',value(block,('Finding:',)),detail=details);continue
                    add('attention',key,'[Media integrity] Verification/replacement',value(block,('Finding:',)),step=step,detail=details);continue
                if owner=='Media cleanup':
                    section='attention' if re.search(r'\bFAILED\b|\bWARNING\b',heading) else 'progress' if re.search(r'\bDEFERRED\b|\bRUNNING\b',heading) else 'completed'
                    if section=='completed':continue # Seven-day proven counters below.
                    add(section,key,title,value(block,('Reason:',)) or ' '.join(details),step=step,detail=details);continue
            if family=='protection':
                if owner=='Media container updates':
                    if 'VERIFIED INSTALLED' in heading:continue # One verified total, no job dump.
                    if 'CANDIDATE' in heading:
                        unknown='CHECK UNVERIFIED' in heading or any('stale/unverified' in x or 'older than 24 hours' in x for x in block)
                        prolonged='PROLONGED CANDIDATE' in heading and not re.search(r'\| (?:window|schedule|observation|stability)(?:,|$)',heading,re.I)
                        section='attention' if unknown or prolonged else 'progress'
                        # Age alone is not a continuous lock or failed update.
                        add(section,(owner,'candidates'),'[Media container updates] Waiting candidates',
                            ', '.join(line[2:].split(';',1)[0] for line in details if line.startswith('- ')),
                            'Coordinator will reassess available candidates in its maintenance windows.',detail=details);continue
                    needs_review=any(re.match(r'Review required outcomes: [1-9][0-9]*\.',line) for line in block)
                    add('attention' if needs_review else 'progress',key,title,
                        'Installed update verification needs review.' if needs_review else 'Installation recorded; follow-up verification is pending.',step=step if needs_review else '',detail=details);continue
                outcome=data.get('weeklyBackupOutcomes',{}).get(owner)
                if owner in ('Media backup','Vault backup','Restore drill') and isinstance(outcome,dict):
                    add(outcome['section'],key,outcome['title'],outcome['finding'],step=outcome['step'],detail=details)
                    continue
                if owner in ('Media backup','Vault backup','Restore drill'):
                    add('attention',key,'['+owner+'] Evidence unavailable','Current backup outcome could not be validated.',step='Review the producer receipt in the attached report.',detail=details)
                    continue
                running='RUNNING' in heading
                if running:
                    add('progress',key,title,value(block,('Current execution:',)) or 'Backup retry is running; completion remains unverified.',detail=details);continue
                failed=bool(re.search(r'\bFAILED\b|\bWARNING\b|\bATTENTION\b|\bERROR\b',heading))
                if failed:add('attention',key,title,value(block,('Recorded outcome:','Finding:')) or ' '.join(details[:2]),step='Review the native maintenance finding in the attached report.',detail=details)
                elif owner=='Plex database maintenance' and any(re.search(r'(?:repaired|recovered)=[1-9]',line) for line in details):
                    add('completed',key,title,value(block,('Latest maintenance counts:',)) or 'Native repair/recovery completed.',detail=details)
                else:add('history',key,title,'Latest recorded protection evidence.',detail=details)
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
        message=compact_reason(str(issue.get('message','')))
        add(section,key,title,message,
            'Two completed runs checked the same scope without this finding.' if resolved else '',
            step if current and not resolved else '',
            ['Message: '+str(issue.get('message','')),'Last observed: '+stamp(issue.get('lastSeen',0)),
             'Reference: '+str(issue.get('id','not recorded')),
             'Status: '+('verified resolved' if resolved else 'observed in latest recorded run' if current else 'historical; not re-observed, resolution unverified')])
    if completed_updates:
        add('completed',('updates','verified'),'[Media container updates]',str(completed_updates)+' installation(s) verified; no unresolved outcome is counted as successful.')
    for summary in summaries:
        if summary.startswith('Media health actions this period:'):
            count=re.search(r'exact-target reconciliations=([0-9]+)',summary)
            if count and int(count[1]):add('completed',('health','reconciliations'),'[Media health]',count[1]+' exact-target reconciliation(s) recorded.',detail=[summary])
        if summary.startswith('Cleanup sampled seven-day') and re.search(r'(?:retired|quarantined|removed|purged|purged bytes)=[1-9]',summary):
            add('completed',('cleanup','counters'),'[Media cleanup]',summary.replace('Cleanup sampled seven-day known-counter totals','Observed seven-day actions'))
    archive_waits=defaultdict(list)
    for row in data.get('mediaProducers',{}).get('health',{}).get('snapshot',{}).get('issues',[]):
        if row.get('active') is True and row.get('stage')=='awaiting-archival':
            archive_waits[(row.get('app','Arr'),row.get('title','Historical attempts'))].append(row)
    for key,rows in archive_waits.items():
        add('progress',('archive-wait',)+key,'[Media health] Historical attempts awaiting archival',
            str(len(rows))+' retained attempt(s). '+safe(rows[0].get('message',''),500),
            'Original outcome remains unknown; no file deletion or import success is inferred.',
            'No acknowledgement required while guarded automatic archival checks are pending.',detail=[str(r) for r in rows])
    retirement=data.get('retirementReview',{})
    if retirement.get('available') is True:
        stages=defaultdict(list)
        removed=[];cancelled=[];holding=0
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
            if row.get('stage')=='holding':holding+=1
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
            examples=['%s: %s (%s)'%(r.get('app'),r.get('title'),r.get('reason')) for r in rows[:4]]
            add('attention' if stage=='approval' else 'progress',('retirement',stage),title,
                str(len(rows))+' item(s); '+ '; '.join(examples),
                'Arr entries retained; this report performs no tag or media changes.',
                'Apply retire-series only to continuing series whose future episodes should be abandoned; keep-in-arr overrides.' if stage=='approval' else 'No action while protection is intentional; scheduled cleanup reevaluates other blockers.',
                detail=[str(r) for r in rows])
        if removed or cancelled:
            add('completed',('retirement','outcomes'),'[Media retirement] Verified catalogue outcomes',
                str(len(removed))+' entries removed; '+str(len(cancelled))+' hold cancellations recorded this week.',
                'Native catalogue removal does not delete library media; import-list exclusions follow the cleanup receipt.',
                detail=[str(r) for r in removed+cancelled])
    conflicts=data.get('scheduleConflicts',{})
    for protected in (False,True):
        rows=[r for r in conflicts.get('risks',[]) if r.get('protected') is protected]
        if not rows:continue
        descriptions=[r['source']+' → '+r['target']+': next '+stamp(r['nextAt'])+'; measured maximum '+str(round(r['runtimeSeconds']/60,1))+'m from '+str(r['samples'])+' completed runs; projected overlap up to '+str(round(r['overlapSeconds']/60,1))+'m ('+str(r['occurrences'])+' slot(s)/7 days)' for r in rows]
        add('progress' if protected else 'attention',('schedule-conflicts',protected),
            '[Scheduling] Maintenance-protected waits' if protected else '[Scheduling] Potential run overlaps',
            '; '.join(descriptions[:3]),
            'Read-only projection; no observed failure or schedule change is inferred. Existing coordination guards retain ownership.',
            'Allow maintenance guards to defer work; review timing only if these waits are disruptive.' if protected else 'Review the stated timing gap against recent runtimes; no automatic schedule change is made.',
            detail=descriptions)
    if conflicts.get('coverage'):
        add('history',('schedule-coverage',),'[Scheduling] Evidence limits',
            '; '.join(conflicts['coverage']),
            'No overlap is inferred where native timing or three recent completed runtimes are unavailable.',
            'Runtime samples accumulate on the existing report schedule; no additional job is installed.')
    if 'schedulePolicy' in data and data.get('schedulePolicy',{}).get('valid') is not True:
        add('attention',('schedule','unverified'),'[Weekly schedule] Native timing unverified','Read-only native schedule could not be validated; existing report deadline retained.','No cron entries changed.','Review the enabled User Scripts schedule.')
    attention=list(buckets['attention'].values());progress=list(buckets['progress'].values());completed=list(buckets['completed'].values());history=list(buckets['history'].values())
    # Prioritize protection/collector failures, then current content blockers.
    attention.sort(key=lambda x:(not bool(re.search(r'backup|Evidence unavailable|Restore|verification',x['title'],re.I)),x['title']))
    limit=min(8,max(1,maximum));email=['MEDIA STACK WEEKLY REVIEW',
        'Period: '+stamp(cutoff)+' to '+stamp(now),
        str(len(attention))+' action group(s) need attention. Counts group related reasons, not raw warning records.','', 'NEEDS YOUR ATTENTION']
    def render(group,detailed=False):
        facts=group['findings'] if detailed else group['findings'][:3]
        rows=['',group['title'],'Finding: '+safe(' '.join(facts),1800 if detailed else 650)]
        if group['actions']:rows.append('Action: '+safe(' '.join(group['actions']),900 if detailed else 250))
        if group['steps']:rows.append('Next step: '+safe(' '.join(group['steps']),900 if detailed else 350))
        if detailed:
            rows+=['Evidence:']+group['details']
        return rows
    selected=[];seen_owners=set()
    for group in attention:
        owner=group['title'].split(']',1)[0]
        if owner not in seen_owners and len(selected)<limit:
            selected.append(group);seen_owners.add(owner)
    for group in attention:
        if len(selected)>=limit:break
        if group not in selected:selected.append(group)
    # Priority ordering stays stable; reserve visibility for each affected owner.
    for group in attention:
        if group in selected:email+=render(group)
    if not attention:email+=['No current blocker reported by the available producer evidence.']
    if len(attention)>limit:email+=['',str(len(attention)-limit)+' additional action group(s) are in the attachment.']
    email+=['','AUTOMATION IN PROGRESS']
    # Keep ordinary acquisition waits compact, while naming non-routine retries.
    native_waits=[g for g in progress if g['title'].startswith('[Media pipeline]')]
    others=[g for g in progress if g not in native_waits]
    for group in others[:4]:email+=render(group)
    if len(others)>4:email.append(str(len(others)-4)+' additional in-progress group(s) are in the attachment.')
    if native_waits:email.append(str(len(native_waits))+' title group(s) have pending native acquisition/import/subtitle work; waiting alone is not a failure.')
    if not progress:email.append('No additional in-progress workflow reported.')
    email+=['','COMPLETED THIS WEEK']
    for group in completed[:4]:email+=render(group)
    if len(completed)>4:email.append(str(len(completed)-4)+' additional verified/completed action group(s) are in the attachment.')
    if not completed:email.append('No verified completed action recorded in this reporting period.')
    email+=['','Historical warnings and lifecycle closures are listed separately in the attachment; they are not counted as current blockers or proven imports.']
    detailed=['USER SCRIPT OUTCOME REPORT v1','Media Stack Weekly Review','Period: '+stamp(cutoff)+' to '+stamp(now)]
    for heading,groups in [('NEEDS YOUR ATTENTION',attention),('AUTOMATION IN PROGRESS',progress),('COMPLETED THIS WEEK',completed),('HISTORICAL / RECOVERY UNVERIFIED',history)]:
        detailed+=['',heading]
        for group in groups:detailed+=render(group,True)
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

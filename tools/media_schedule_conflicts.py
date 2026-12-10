"""Bounded read-only seven-day projection using native schedules and completed run times."""
def media_schedule_conflicts(snapshot, saved, now):
    import datetime, re
    from zoneinfo import ZoneInfo
    coverage=list(snapshot.get('coverage',[]))[:32];history={};jobs={};risks={}
    def field(text,lo,hi,value,dow=False):
        if not re.fullmatch(r'[0-9*,/\-]+',text):raise ValueError('Unsupported cron')
        matched=False
        for part in text.split(','):
            pieces=part.split('/')
            if len(pieces)>2:raise ValueError('Cron step')
            step=int(pieces[1]) if len(pieces)==2 else 1
            base=pieces[0]
            if base=='*':a,b=lo,hi
            elif re.fullmatch(r'\d+-\d+',base):a,b=map(int,base.split('-'))
            elif base.isdigit():a=int(base);b=hi if len(pieces)==2 else a
            else:raise ValueError('Cron range')
            if step<1 or not lo<=a<=b<=hi:raise ValueError('Cron bounds')
            matched=matched or any(a<=v<=b and (v-a)%step==0 for v in ([0,7] if dow and value==0 else [value]))
        return matched
    def slots(events,anchor=now):
        result=set()
        if not isinstance(events,list) or len(events)>128:raise ValueError('Event limit')
        for event in events:
            parts=event['cron'].split();zone=ZoneInfo(event['timezone'])
            if len(parts)!=5:raise ValueError('Cron count')
            for i,lo,hi in [(0,0,59),(1,0,23),(2,1,31),(3,1,12),(4,0,7)]:field(parts[i],lo,hi,lo,i==4)
            # A day/time lookup avoids scanning every minute for every event.
            start=anchor//60*60
            for day in range(9):
                date=datetime.datetime.fromtimestamp(start,zone).date()+datetime.timedelta(days=day)
                dom=field(parts[2],1,31,date.day);dow=field(parts[4],0,7,(date.weekday()+1)%7,True)
                valid=(dom or dow) if parts[2]!='*' and parts[4]!='*' else dom and dow
                if not valid or not field(parts[3],1,12,date.month):continue
                for hour in range(24):
                    if not field(parts[1],0,23,hour):continue
                    for minute in range(60):
                        if not field(parts[0],0,59,minute):continue
                        dt=datetime.datetime.combine(date,datetime.time(hour,minute),zone)
                        for fold in (0,1):
                            t=int(dt.replace(fold=fold).timestamp())
                            back=datetime.datetime.fromtimestamp(t,zone)
                            if (back.hour,back.minute)==(hour,minute) and anchor<=t<anchor+604800:result.add(t)
        return sorted(result)
    def integer(v):return isinstance(v,int) and not isinstance(v,bool)
    raw=snapshot.get('jobs',{})
    if not isinstance(raw,dict) or len(raw)>48:return {'risks':[],'coverage':['Schedule inventory invalid/oversized'],'history':{},'checked':0}
    for key,row in raw.items():
        if not isinstance(row,dict):continue
        try:
            identity=row['identity'];profile=row['profile'];events=slots(row['events'])
            if not events:raise ValueError('No slot within seven days')
            prior=saved.get(key,{}) if isinstance(saved,dict) else {}
            old=prior.get('samples',[]) if prior.get('identity')==identity else []
            samples={}
            for r in (old+row.get('samples',[]))[-384:]:
                a,b=r.get('started'),r.get('finished')
                if r.get('complete') is True and integer(a) and integer(b) and now-1209600<=b<=now and 0<b-a<=172800:samples[(a,b)]={'started':a,'finished':b,'complete':True}
            samples=sorted(samples.values(),key=lambda r:r['finished'])[-64:]
            history[key]={'identity':identity,'samples':samples}
            # A lone result is retained for enrollment, never treated as a reliable maximum.
            measured=max((r['finished']-r['started'] for r in samples),default=0)
            if len(samples)<3:coverage.append(row['name']+': '+str(len(samples))+'/3 recent completed runtimes');
            past=slots(row['events'],now-604800)
            cadence=sorted(set(past+events));gaps=[b-a for a,b in zip(cadence,cadence[1:])]
            jobs[key]=dict(row,slots=events,seconds=measured,sampleCount=len(samples),gapSeconds=max(gaps,default=0),lastDue=max(past,default=0),pastSlots=past)
        except (ValueError,KeyError,TypeError,AttributeError):coverage.append(str(row.get('name',key))+': timing evidence unverified')
    def risk(a,b,at,end,slot,protected,rule):
        if a['sampleCount']<3:return
        key=(a['id'],b['id'],rule)
        item=risks.setdefault(key,{'source':a['name'],'target':b['name'],'rule':rule,'protected':protected,'occurrences':0,'nextAt':slot,'sourceAt':at,'overlapSeconds':0,'runtimeSeconds':a['seconds'],'samples':a['sampleCount']})
        item['occurrences']+=1;item['overlapSeconds']=max(item['overlapSeconds'],end-slot)
    for key,a in jobs.items():
        if not a['seconds']:continue
        # Native slots are projections, not proof that guarded work actually ran.
        for at,next_at in zip(a['slots'],a['slots'][1:]):
            if at+a['seconds']>next_at:risk(a,a,at,at+a['seconds'],next_at,False,'runtime exceeds next invocation gap')
        for other,b in jobs.items():
            if key==other:continue
            protected=a['profile'] in ('backup_cache_appdata','media_plex_dbrepair') and b['profile'] in ('kometa','metafusion','imagemaid')
            sequence=a['profile']=='metafusion' and b['profile']=='kometa'
            if not (protected or sequence):continue
            for at in a['slots']:
                # Check only downstream starts during this measured duration.
                for slot in b['slots']:
                    if slot<at:continue
                    if slot>=at+a['seconds']:break
                    risk(a,b,at,at+a['seconds'],slot,protected,'maintenance may defer application run' if protected else 'MetaFusion may still be running when Kometa starts')
    limits={}
    for key,row in jobs.items():
        if row['sampleCount']>=3 and row['gapSeconds']>0:
            limits[row['name']]={'maxAgeSeconds':row['gapSeconds']+row['seconds']+max(900,min(7200,row['seconds']//4)),
                                'cadenceSeconds':row['gapSeconds'],'runtimeSeconds':row['seconds'],'samples':row['sampleCount']}
    report=jobs.get('script/media_stack_report',{})
    validity=min(86400,max(900,report.get('gapSeconds',14400)+1800))
    policy={'schema':1,'valid':bool(snapshot.get('jobs')) and not any(any(term in str(v).lower() for term in ('unverified','unavailable','unsupported')) for v in snapshot.get('coverage',[])),'observedAt':now,'validUntil':now+validity,'freshness':limits,
            'protectedSlots':[{'name':row['name'],'at':at} for row in jobs.values() if row['profile'] in ('backup_cache_appdata','media_plex_dbrepair') for at in row['slots']]}
    next_runs={}
    for row in jobs.values():
        if row.get('kind')!='script':continue
        grace=max(900,min(43200,int(row['seconds']*1.3)+30))
        next_runs[row['name']]={'nextAt':min(row['slots']),'previousAt':row['lastDue'],
            'lastEligibleAt':max((at for at in row['pastSlots'] if at<=now-grace),default=0),
            'cadenceSeconds':row['gapSeconds'],'finishGrace':grace}
    return {'nextRuns':next_runs,'dynamicPolicy':policy,'risks':sorted(risks.values(),key=lambda r:r['nextAt'])[:16], 'coverage':list(dict.fromkeys(coverage))[:32], 'history':history,'checked':len(jobs),'observedAt':snapshot.get('observedAt',0)}

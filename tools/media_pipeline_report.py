# Native IDs join request, Arr, subtitles and primary Plex evidence. No API writes.
# Event counts are observed native records, never reconstructed from queue totals.
def media_pipeline_review(data, now, cutoff, saved, safe, stamp):
    try:
        return media_pipeline_reduce(data,now,cutoff,saved,safe,stamp)
    except (TypeError,ValueError,KeyError,AttributeError,OverflowError):
        return [['','[Media pipeline] COVERAGE UNVERIFIED','Finding: Native pipeline fields are malformed; other producer reports remain independent.','Recommended next step: Review the affected collector/API contract; no import, request completion or subtitle recovery was inferred.']],[],0,1,(saved.get('pipeline',{}) if isinstance(saved.get('pipeline'),dict) else {}),True

def media_pipeline_reduce(data, now, cutoff, saved, safe, stamp):
    from collections import defaultdict
    native=data.get('pipelineSnapshot')
    if native is None:
        return [],[],0,0,{},False
    old=saved.get('pipeline',{}) if isinstance(saved.get('pipeline'),dict) else {}
    if old and old.get('schema')!=1:raise ValueError('Unsupported pipeline state; previous evidence retained')
    observations=old.get('observations',{}) if isinstance(old.get('observations'),dict) else {}
    events={k:v for k,v in (old.get('events',{}) if isinstance(old.get('events'),dict) else {}).items() if isinstance(v,dict) and isinstance(v.get('at'),(int,float)) and cutoff<=v['at']<=now}
    groups={};warnings=[];history_notes=[];attention=0;activity=False
    request_state=old.get('requests',{}) if isinstance(old.get('requests'),dict) else {}
    def number(v):return type(v) is int and v>0
    def epoch(v):
        try:
            if isinstance(v,(int,float)) and not isinstance(v,bool):return int(v)
            return int(datetime.datetime.fromisoformat(str(v).replace('Z','+00:00')).timestamp())
        except (ValueError,TypeError,OverflowError):return 0
    def observe(key,identity=None):
        row=observations.get(key,{})
        if identity is not None and row.get('identity')!=identity:row={}
        first=row.get('first',now);last=row.get('last',0);scans=row.get('scans',0)
        row={'first':first if isinstance(first,int) and 0<first<=now else now,'last':now,'scans':min(1000,scans+int(now>last))}
        if identity is not None:row['identity']=identity
        observations[key]=row;return row
    def add(key,title,status,line,step,entity=None):
        nonlocal attention
        row=groups.setdefault(key,{'title':safe(title,180),'status':status,'lines':[],'steps':[],'entity':entity})
        if status=='review':row['status']='review';attention+=1
        if line not in row['lines']:row['lines'].append(line)
        if step not in row['steps']:row['steps'].append(step)
    if (not isinstance(native,dict) or native.get('schema')!=1 or not isinstance(native.get('coverage'),dict)
            or not isinstance(native.get('apps'),dict) or not isinstance(native.get('observedAt'),int)
            or not now-8*3600<=native['observedAt']<=now+300):
        return [['','[Media pipeline] COVERAGE UNVERIFIED','Finding: Native pipeline evidence is missing, invalid or stale.','Recommended next step: Check the reporting collector; no missing media, successful request or subtitle recovery was inferred.']],[],0,1,old,True
    if any(key in native and not isinstance(native[key],list) for key in ('movies','series','requests','events','subtitleWanted','subtitleHealth')) or not isinstance(native.get('episodes',{}),dict) or not isinstance(native.get('plex',{}),dict):
        raise ValueError('Invalid native pipeline collections')
    apps=native['apps'];coverage=native['coverage']
    for owner,value in coverage.items():
        if not isinstance(value,dict) or value.get('complete') is not True:
            # Playback statistics are optional; their absence is not pipeline failure.
            if owner=='tautulli':continue
            if owner in ('sonarrHistory','radarrHistory') and isinstance(value,dict) and value.get('limited') is True:
                history_notes.append(owner.removesuffix('History').capitalize());continue
            warnings.append(safe(owner,60)+': '+safe(value.get('detail','Evidence unavailable') if isinstance(value,dict) else 'Invalid evidence',220))
    movies={r['id']:r for r in native.get('movies',[]) if isinstance(r,dict) and number(r.get('id'))}
    shows={r['id']:r for r in native.get('series',[]) if isinstance(r,dict) and number(r.get('id'))}
    by_tmdb=defaultdict(list);by_tvdb=defaultdict(list)
    for row in movies.values():
        if number(row.get('tmdbId')):by_tmdb[row['tmdbId']].append(row)
    for row in shows.values():
        if number(row.get('tvdbId')):by_tvdb[row['tvdbId']].append(row)
    plex=native.get('plex',{});plex_ids=defaultdict(list)
    for row in plex.get('items',[]):
        if isinstance(row,dict):
            for guid in row.get('guids',[]):
                if isinstance(guid,str):plex_ids[(row.get('type'),guid)].append(row)
    # Retain only small native event identities/timestamps; repeated scans deduplicate.
    for event in native.get('events',[]):
        if not isinstance(event,dict) or not isinstance(event.get('id'),str) or len(event['id'])>180:continue
        at=event.get('at')
        if type(at) is int and cutoff<=at<=now+300:
            events[event['id']]={k:event.get(k) for k in ('at','event','action','parentId','targetId','reason','downloadId')}
            events[event['id']]['source']=event['id'].split(':',1)[0]
    if len(events)>10000:
        events=dict(sorted(events.items(),key=lambda item:item[1]['at'],reverse=True)[:10000]);warnings.append('Event history limit reached; weekly counts are observed lower bounds')
    health=data.get('mediaProducers',{}).get('health',{}).get('snapshot',{})
    for job in health.get('sabCompletions',[]):
        if isinstance(job,dict) and isinstance(job.get('id'),str) and type(job.get('at')) is int and cutoff<=job['at']<=now:
            events['sab:'+job['id']]={'at':job['at'],'event':'sab-completed'}
    imports=[v for k,v in events.items() if k.startswith(('sonarr:','radarr:')) and v.get('event')=='downloadFolderImported']
    upgrades=defaultdict(list)
    for event in events.values():
        if event.get('event') in ('movieFileDeleted','episodeFileDeleted') and event.get('reason')=='Upgrade':
            upgrades[(event.get('source'),event.get('parentId'),event.get('targetId'))].append(event['at'])
    replacements=sum(number(imp.get('targetId')) and any(0<=imp['at']-at<=3600 for at in upgrades.get((imp.get('source'),imp.get('parentId'),imp.get('targetId')),[])) for imp in imports)
    subtitle_downloads=sum(v.get('event')=='subtitle-action' and v.get('action') in (1,2) for v in events.values())
    for req in native.get('requests',[]):
        if not isinstance(req,dict) or not number(req.get('id')):continue
        media=req.get('media',{});kind=req.get('type') or media.get('mediaType');status=req.get('status')
        if kind not in ('movie','tv') or status not in (2,4,5):continue
        matches=(by_tmdb if kind=='movie' else by_tvdb).get(media.get('tmdbId' if kind=='movie' else 'tvdbId'),[])
        if len(matches)!=1:
            if status==4 and media.get('status4k' if req.get('is4k') else 'status')!=5:add('request:'+str(req['id']),'Seerr request '+str(req['id']),'review','Request: native Seerr request failed; exact Arr title identity unavailable.','Review this failed request in Seerr; no title-based match or retry was attempted.')
            continue
        target=matches[0]
        if target.get('monitored') is not True or any(tag in ('retirement-pending','plex-deleted-series','automation-hold','automation-protected') or (kind=='movie' and tag=='plex-deleted') for tag in target.get('tagLabels',[])):continue
        key=('radarr:movie:' if kind=='movie' else 'sonarr:series:')+str(target['id']);title=target.get('title') or 'Native ID '+str(target['id'])
        created=epoch(req.get('createdAt'));request_at=epoch(req.get('updatedAt'))
        available=media.get('status4k' if req.get('is4k') else 'status')==5
        request_key=str(req['id']);identity=str(kind)+':'+str(media.get('tmdbId'))+':'+str(media.get('tvdbId'))+':'+str(bool(req.get('is4k')))
        previous=request_state.get(request_key,{})
        if available and previous.get('available') is False and previous.get('identity')==identity:
            events['request:'+request_key]={'at':now,'event':'request-available'}
        request_state[request_key]={'available':available,'identity':identity,'seen':now}
        expected_guid=('tmdb://' if kind=='movie' else 'tvdb://')+str(target.get('tmdbId' if kind=='movie' else 'tvdbId'))
        positive_plex=bool(plex_ids.get(('movie' if kind=='movie' else 'show',expected_guid)))
        stats=target.get('statistics') or {}
        has_current=(target.get('hasFile') is True and number(target.get('movieFileId') or target.get('fileId'))) if kind=='movie' else (type(stats.get('episodeCount')) is int and stats.get('episodeCount',0)>0 and stats.get('episodeFileCount',0)>=stats['episodeCount'])
        if status==4 and not (available and positive_plex and has_current):add(key,title,'review','Request: Seerr recorded a failed request.','Review the native Seerr failure and matching Arr connection/request outcome.',key)
        if kind=='movie':
            if target.get('isAvailable') is not True:continue
            # A future disc date does not veto a legitimately available digital release.
            released=[epoch(target.get(k)) for k in ('digitalRelease','physicalRelease') if 0<epoch(target.get(k))<=now]
            eligible=max(created,min(released)) if released and target.get('status')=='released' else 0
            has_file=target.get('hasFile') is True and number(target.get('movieFileId') or target.get('fileId'))
            if not has_file and eligible>0 and now-eligible>=7*86400:
                add(key,title,'waiting','Arr: native Radarr release evidence is past its grace period, but the monitored movie has no recorded media file.','Automatic acquisition remains owned by Radarr; review only a persistent download/profile blocker.',key)
        else:
            seasons={s['seasonNumber'] for s in req.get('seasons',[]) if isinstance(s,dict) and type(s.get('seasonNumber')) is int}
            monitored={s['seasonNumber'] for s in target.get('seasons',[]) if isinstance(s,dict) and s.get('monitored') is True}
            eps=native.get('episodes',{}).get(str(target['id']))
            if isinstance(eps,list):
                missing=[e for e in eps if isinstance(e,dict) and e.get('monitored') is True and (not seasons or e.get('seasonNumber') in seasons) and e.get('seasonNumber') in monitored and 0<epoch(e.get('airDateUtc'))<=now-7*86400 and (e.get('hasFile') is not True or not number(e.get('episodeFileId')))]
                if missing:add(key,title,'waiting','Arr: '+str(len(missing))+' released, monitored requested episode(s) remain missing.','Sonarr retains acquisition ownership; future episodes and unmonitored seasons are excluded.',key)
        # Check primary Plex visibility without asserting episode completeness or disk readability.
        guid=('tmdb://' if kind=='movie' else 'tvdb://')+str(target.get('tmdbId' if kind=='movie' else 'tvdbId'))
        visible=bool(plex_ids.get(('movie' if kind=='movie' else 'show',guid)))
        absent_key='plex-absent:'+key
        if visible or not has_current or not available:observations.pop(absent_key,None)
        elif available and has_current and native.get('seerrServerId') and native.get('seerrServerId')==plex.get('machineId') and plex.get('complete') is True and ('movie' if kind=='movie' else 'show') not in plex.get('unknownGuidTypes',[]) and coverage.get('plex',{}).get('complete') is True:
            obs=observe(absent_key,str(target.get('movieFileId') or target.get('fileId')) if kind=='movie' else 'complete-series:'+str(stats.get('episodeFileCount')))
            if now-obs['first']>=24*3600 and obs['scans']>=2:
                add(key,title,'review','Plex: Seerr marks this available, but its exact external ID remains absent from the primary server catalogue.','Review Plex library visibility or intentional deletion. No library scan, metadata write or media deletion was triggered.',key)
    wanted_count=0
    for wanted in native.get('subtitleWanted',[]):
        if not isinstance(wanted,dict):continue
        movie=wanted.get('kind')=='movies';parent=wanted.get('radarrId' if movie else 'sonarrSeriesId');target=(movies if movie else shows).get(parent)
        if not target or target.get('monitored') is not True:continue
        key=('radarr:movie:' if movie else 'sonarr:series:')+str(parent);suffix=str(wanted.get('sonarrEpisodeId') or parent)
        langs=wanted.get('missing_subtitles',[])
        if not isinstance(langs,list) or not langs:continue
        wanted_count+=1;obs=observe('subtitle:'+key+':'+suffix)
        # Native wanted list describes the enabled language profile, not optional languages.
        if now-obs['first']>=7*86400:
            names=', '.join(sorted({safe(l.get('name') or l.get('code2') or 'configured language',50) for l in langs if isinstance(l,dict)}))
            add(key,target.get('title') or 'Native ID '+str(parent),'waiting','Subtitles: '+names+' still wanted'+(' for '+safe(wanted.get('episode_number',''),30) if not movie else '')+'.','Bazarr continues native searches; missing provider availability alone is not a processing failure.',key)
    for issue in native.get('subtitleHealth',[]):
        if isinstance(issue,dict):message=issue.get('issue') or issue.get('message') or issue.get('description')
        else:message=issue if isinstance(issue,str) else None
        if message:add('subtitle-service','Pipeline subtitle service','review','Subtitles: '+safe(message,600),'Review the native subtitle health finding; existing media and language profiles were not changed.')
    # Import-only visibility checks catch additions outside Seerr too, bounded to this week.
    for imp in imports:
        if imp.get('source')!='radarr':continue
        parent=imp.get('parentId');target=movies.get(parent)
        if not target or target.get('monitored') is not True or target.get('hasFile') is not True:continue
        key='radarr:movie:'+str(parent);guid='tmdb://'+str(target.get('tmdbId'))
        if plex_ids.get(('movie',guid)) or plex.get('complete') is not True or 'movie' in plex.get('unknownGuidTypes',[]):continue
        if now-imp['at']>=24*3600 and now-observe('plex-absent:'+key,str(target.get('movieFileId') or target.get('fileId')))['first']>=24*3600:
            add(key,target.get('title','Movie'),'review','Plex: native movie import recorded, but exact TMDb identity remains absent from the primary library.','Check scan history or intentional deletion; no scan was forced.',key)
    observations={k:v for k,v in observations.items() if isinstance(v,dict) and v.get('last',0)>=now-14*86400}
    observations=dict(sorted(observations.items(),key=lambda item:item[1]['last'],reverse=True)[:5000])
    available_count=sum(v.get('event')=='request-available' for v in events.values())
    sab_completed=sum(v.get('event')=='sab-completed' for v in events.values())
    sums=['Compact pipeline (observed seven days): SAB completions='+str(sab_completed)+'; imports='+str(len(imports))+'; native upgrade/import pairs='+str(replacements)+'; requests marked available='+str(available_count)+'; subtitle download/upgrade events='+str(subtitle_downloads)+'.',
          'Pipeline current state: '+str(len(groups))+' title/service group(s); required subtitle items awaiting search='+str(wanted_count)+'. Intentional native SAB post-processing waits are not failures.']
    playback=native.get('playback')
    if isinstance(playback,dict):
        sums.append('Optional playback history (Tautulli): '+str(playback.get('observed','unknown'))+' recorded session(s); history coverage '+('complete' if playback.get('complete') is True else 'partial')+'. Session counts do not certify error-free playback or identify the primary server independently.')
    blocks=[]
    if history_notes:sums.append('Weekly native history partially captured: '+', '.join(history_notes)+'. Activity counts are observed lower bounds; current workflow checks remain available.')
    if warnings:blocks.append(['','[Media pipeline] COVERAGE UNVERIFIED','Finding: '+'; '.join(warnings[:8]),'Recommended next step: Review the affected API/configuration or capture limit. Partial history is not a complete weekly total.'])
    for key,row in sorted(groups.items(),key=lambda kv:(kv[1]['status']!='review',kv[1]['title'])):
        block=['','[Media pipeline] '+row['title']+' | '+('NEEDS ATTENTION' if row['status']=='review' else 'AUTOMATION PENDING'),'Pipeline stages:']
        if row['entity']:block.append('Entity key: '+row['entity'])
        block+=row['lines'][:8]+['Action taken: Read-only verification; acquisition, subtitle searches, imports and cleanup remain owned by their applications.','Recommended next step: '+' '.join(row['steps'][:2])]
        blocks.append(block)
    # Keep ordinary old acquisition/subtitle waits compact in email; full rows stay in fullBody.
    activity=bool(imports or available_count or subtitle_downloads)
    state={'schema':1,'observedAt':native['observedAt'],'primaryPlexMachineId':native.get('plex',{}).get('machineId') or old.get('primaryPlexMachineId',''),'episodeOffset':native.get('episodeOffset',0),'trackingSince':old.get('trackingSince',now),'events':events,'observations':observations,'requests':dict(sorted(((k,v) for k,v in request_state.items() if isinstance(v,dict) and v.get('seen',0)>=now-31*86400),key=lambda pair:pair[1]['seen'],reverse=True)[:2000])}
    if state['trackingSince']>cutoff:sums.append('Pipeline observation began during this week. Native retained history may backfill imports/subtitles; unavailable earlier request transitions are not reconstructed.')
    return blocks,sums,attention,int(bool(warnings)),state,bool(groups or warnings or activity)

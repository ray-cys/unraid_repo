"""Read-only exact-ID pipeline grouping, grace periods and truthful weekly counts."""
from pathlib import Path
import datetime,copy
ns={'datetime':datetime}
exec((Path(__file__).resolve().parents[1]/'tools/media_pipeline_report.py').read_text(),ns)
now=1800000000;cutoff=now-7*86400
safe=lambda v,n=500:str(v)[:n]
stamp=lambda v:str(v)
def run(snapshot,saved=None):return ns['media_pipeline_review']({'pipelineSnapshot':snapshot},now,cutoff,saved or {},safe,stamp)
base={'schema':1,'observedAt':now,'apps':{'seerr':'seerr','sonarr':'sonarr','radarr':'radarr','bazarr':'bazarr','plex':'plex-media-server'},'coverage':{k:{'complete':True} for k in ['seerr','sonarr','radarr','bazarr','plex']},'movies':[{'id':1,'tmdbId':10,'title':'Movie','monitored':True,'hasFile':True,'movieFileId':111,'isAvailable':True}],
 'series':[{'id':2,'tvdbId':20,'title':'Show','monitored':True,'seasons':[{'seasonNumber':1,'monitored':True}]}],
 'requests':[{'id':5,'status':5,'type':'movie','createdAt':now-10*86400,'updatedAt':now-10,'media':{'tmdbId':10,'status':5}}],
 'seerrServerId':'server-A','plex':{'machineId':'server-A','complete':True,'items':[{'type':'movie','guids':['tmdb://10']}]},'subtitleWanted':[],'subtitleHealth':[],'events':[],'episodes':{}}
r=run(base);assert r[2]==0 and not r[5] and not any('request-available'==v['event'] for v in r[4]['events'].values())
# A native available request is not a newly observed fulfilment on first enrollment.
x=copy.deepcopy(base);x['requests'][0]['media']['status']=3
prior=run(x)[4]
r=run(base,{'pipeline':prior});assert sum(v['event']=='request-available' for v in r[4]['events'].values())==1
r2=run(base,{'pipeline':r[4]});assert len(r2[4]['events'])==1
# Exact external ID, never title matching; manual retirement is respected.
x=copy.deepcopy(base);x['requests'][0]['status']=4
x['requests'][0]['media']['status']=3
assert run(x)[2]==1
x['movies'][0]['monitored']=False;assert run(x)[2]==0
x=copy.deepcopy(base);x['movies'][0]['tmdbId']=999;x['requests'][0]['status']=4;x['requests'][0]['media']['status']=3
r=run(x);assert r[2]==1 and 'exact Arr title identity unavailable' in str(r[0])
# Missing Plex evidence needs >=24h and two independent observations, not a scan trigger.
x=copy.deepcopy(base);x['plex']['items']=[]
r=run(x);assert r[2]==0
prior=r[4];prior['observations']['plex-absent:radarr:movie:1']['first']=now-90000;prior['observations']['plex-absent:radarr:movie:1']['last']=now-3600
assert run(x,{'pipeline':prior})[2]==1
x['plex']['complete']=False;assert run(x,{'pipeline':prior})[2]==0
# Required missing subtitles join the same native parent; provider waiting is not failure.
x=copy.deepcopy(base);x['subtitleWanted']=[{'kind':'movies','radarrId':1,'missing_subtitles':[{'name':'English'}]}]
r=run(x);assert not r[0]
prior=r[4];prior['observations']['subtitle:radarr:movie:1:1']['first']=now-8*86400
r=run(x,{'pipeline':prior});assert r[2]==0 and 'Subtitles: English' in str(r[0]) and 'Entity key: radarr:movie:1' in str(r[0])
x['requests'][0]['status']=4;x['requests'][0]['media']['status']=3;r=run(x,{'pipeline':prior});assert len(r[0])==1 and r[2]==1 and 'Subtitles:' in str(r[0])
# Aired/requested/monitored season rules exclude future or intentionally ignored episodes.
x=copy.deepcopy(base);x['requests']=[{'id':6,'status':2,'type':'tv','createdAt':now-30*86400,'seasons':[{'seasonNumber':1}],'media':{'tvdbId':20,'status':3}}]
episode={'id':7,'seriesId':2,'seasonNumber':1,'episodeNumber':1,'monitored':True,'hasFile':False,'episodeFileId':0,'airDateUtc':datetime.datetime.fromtimestamp(now-10*86400,datetime.timezone.utc).isoformat()}
x['episodes']={'2':[episode]};r=run(x);assert 'requested episode(s) remain missing' in str(r[0])
x['episodes']['2'][0]['monitored']=False;assert not run(x)[0]
x['episodes']['2'][0]['monitored']=True;x['episodes']['2'][0]['airDateUtc']=datetime.datetime.fromtimestamp(now+86400,datetime.timezone.utc).isoformat();assert not run(x)[0]
# Native event IDs deduplicate overlapping windows; upgrade removal must pair with an import.
x=copy.deepcopy(base);x['events']=[{'id':'radarr:1','at':now-100,'event':'downloadFolderImported','parentId':1,'targetId':1},{'id':'radarr:2','at':now-110,'event':'movieFileDeleted','reason':'Upgrade','parentId':1,'targetId':1}]
r=run(x);assert 'imports=1; native upgrade/import pairs=1' in str(r[1])
r=run(x,{'pipeline':r[4]});assert len(r[4]['events'])==2
x['events'][1]['targetId']=999;assert 'pairs=0' in str(run(x)[1])
# Malformed/removed/partial collectors never imply healthy source or hide other sections.
x=copy.deepcopy(base);x['coverage']['seerr']={'complete':False,'detail':'Page budget'};assert run(x)[3]==1
assert run({'schema':1})[3]==1
x=copy.deepcopy(base);x['movies']='bad';assert run(x)[3]==1
x=copy.deepcopy(base);x.update(apps={},requests=[],movies=[],series=[],coverage={},subtitleWanted=[]);assert not run(x)[5]
print('Exact identities, passive waits, required subtitles, retired/unreleased exclusions, two-observation Plex grace, truthful request transitions and native event pairing passed')

# Native numeric IDs can overlap between applications; they must never cross-pair.
x=copy.deepcopy(base);x['events']=[{'id':'radarr:one','at':now-100,'event':'downloadFolderImported','parentId':1,'targetId':1},{'id':'sonarr:two','at':now-110,'event':'episodeFileDeleted','reason':'Upgrade','parentId':1,'targetId':1}]
assert 'pairs=0' in str(run(x)[1])
print('Cross-application numeric ID collisions cannot create replacement proof')

# A historical failed request is not a current fault after positive native availability.
x=copy.deepcopy(base);x['requests'][0]['status']=4
assert run(x)[2]==0
print('Superseded request failure is quiet only with current exact file and Plex availability evidence')

# A request for another Plex server cannot establish a missing-primary-library fault.
x=copy.deepcopy(base);x['plex']['items']=[];r=run(x);prior=r[4]
prior['observations']['plex-absent:radarr:movie:1']['first']=now-90000;prior['observations']['plex-absent:radarr:movie:1']['last']=now-3600
x['seerrServerId']='other-server';assert run(x,{'pipeline':prior})[2]==0
future={'schema':99,'sentinel':'retained'};assert run(base,{'pipeline':future})[4]==future
print('Request/Plex server identity and unsupported-state preservation passed')

# Radarr's 'announced' availability policy is not proof of a released movie.
x=copy.deepcopy(base);x['movies'][0].update(hasFile=False,movieFileId=0,isAvailable=True,status='announced',minimumAvailability='announced',digitalRelease=datetime.datetime.fromtimestamp(now+86400,datetime.timezone.utc).isoformat());x['requests'][0]['status']=2;x['requests'][0]['media']['status']=3
assert not run(x)[0]
x['movies'][0]['digitalRelease']=datetime.datetime.fromtimestamp(now-10*86400,datetime.timezone.utc).isoformat();x['movies'][0]['status']='released'
assert 'native Radarr release evidence' in str(run(x)[0])
print('Announced/unreleased movies do not become overdue because native minimum availability is permissive')

# Missing upstream media is not a separate Plex visibility fault; changing files restarts grace.
x=copy.deepcopy(base);x['plex']['items']=[];r=run(x);prior=r[4]
prior['observations']['plex-absent:radarr:movie:1'].update(first=now-90000,last=now-3600)
x['movies'][0].update(hasFile=False,movieFileId=0)
assert run(x,{'pipeline':prior})[2]==0
x['movies'][0].update(hasFile=True,movieFileId=222)
assert run(x,{'pipeline':prior})[2]==0
print('Plex visibility requires current upstream files and restarts grace when native file identity changes')
# A bounded history subset remains usable evidence, not an application failure.
x=copy.deepcopy(base);x['coverage']['sonarrHistory']={'complete':False,'limited':True,'detail':'Collection budget'}
r=run(x);assert r[3]==0 and 'Weekly native history partially captured: Sonarr' in str(r[1]) and 'COVERAGE UNVERIFIED' not in str(r[0])
x['coverage']['sonarrHistory']={'complete':False,'detail':'Native API unavailable'}
r=run(x);assert r[3]==1 and 'Native API unavailable' in str(r[0])
print('Bounded observed history is distinguished from unavailable API evidence')

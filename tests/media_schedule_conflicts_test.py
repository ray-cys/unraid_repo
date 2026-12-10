"""Schedule warnings require native timing and measured complete run evidence."""
import importlib.util,datetime
from pathlib import Path
root=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('conflicts',root/'tools/media_schedule_conflicts.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
now=int(datetime.datetime(2026,12,10,0,0,tzinfo=datetime.timezone.utc).timestamp())
def row(name,profile,cron,duration=2400,count=3,zone='Asia/Singapore'):
 return {'id':name,'name':name,'profile':profile,'identity':name+':image','events':[{'cron':cron,'timezone':zone}],'samples':[{'started':now-(i+1)*86400,'finished':now-(i+1)*86400+duration,'complete':True} for i in range(count)]}
def run(jobs,saved=None):return m.media_schedule_conflicts({'jobs':{r['id']:r for r in jobs}},saved or {},now)
a=row('meta','metafusion','0 */2 * * *');b=row('kometa','kometa','30 */2 * * *')
r=run([a,b]);assert len(r['risks'])==1 and r['risks'][0]['overlapSeconds']==600 and r['risks'][0]['occurrences']==84
assert r['risks'][0]['samples']==3 and not r['risks'][0]['protected']
a['samples']=a['samples'][:1];r=run([a,b]);assert not r['risks'] and '1/3' in str(r['coverage'])
# Collection resumes across existing weekly report invocations, exact repeats do not inflate samples.
a=row('meta','metafusion','0 */2 * * *',count=1);r=run([a,b]);old=r['history'];a['samples']=[{'started':now-5000,'finished':now-2600,'complete':True}];r=run([a,b],old);assert len(r['history']['meta']['samples'])==2
assert len(run([a,b],r['history'])['history']['meta']['samples'])==2
# Retired IDs disappear; a new application identity does not inherit old measurements.
assert 'meta' not in run([b],old)['history']
a['identity']='new-image';assert len(run([a,b],old)['history']['meta']['samples'])==1
# Long protected maintenance becomes a waiting group, never an observed app failure.
a=row('backup','backup_cache_appdata','38 5 * * 2,4,6',duration=5400)
r=run([a,b]);assert r['risks'] and all(r['protected'] for r in r['risks'])
# Non-overlapping, boundary equality and unmeasured/future/incomplete samples produce no risks.
a=row('meta','metafusion','0 */2 * * *',duration=1800);assert not run([a,b])['risks']
for sample in [{'started':now+1,'finished':now+3000,'complete':True},{'started':now-2000000,'finished':now-1997600,'complete':True},{'started':now-4000,'finished':now-2000,'complete':False}]:
 a['samples']=[sample]*4;assert not run([a,b])['risks']
a=row('self','media_cleanup','*/5 * * * *',duration=480);r=run([a]);assert r['risks'][0]['source']==r['risks'][0]['target'] and r['risks'][0]['overlapSeconds']==180
# Invalid cron suffixes never get ignored after a matching prefix.
a['events'][0]['cron']='0,garbage * * * *';assert not run([a])['risks'] and 'unverified' in str(run([a])['coverage'])
# Convert each app's native zone before comparison (UTC midnight == 08:00 SGT).
a=row('meta','metafusion','0 0 * * *',zone='UTC');b=row('kometa','kometa','30 8 * * *');assert run([a,b])['risks']
print('Measured overlaps, protected waits, native zones, sample enrollment, retired identities and unsafe-evidence rejection passed')
# Native cadence/runtime-derived freshness is additive, and unknown timing cannot grant a horizon.
a=row('media_cleanup','media_cleanup','15 22 * * *',duration=1800)
r=run([a]);fresh=r['dynamicPolicy']['freshness']['media_cleanup']
assert fresh['cadenceSeconds']==86400 and fresh['maxAgeSeconds']==86400+1800+900
r=m.media_schedule_conflicts({'schema':1,'jobs':{'a':a},'coverage':['User Scripts schedule unavailable']},{},now)
assert r['dynamicPolicy']['valid'] is False
print('Native cadence plus measured duration/grace and unverified-horizon protection passed')

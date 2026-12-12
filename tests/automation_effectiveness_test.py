"""Offline evidence failures never become successful automation or current capacity claims."""
import importlib.util
from pathlib import Path
p=Path(__file__).resolve().parents[1]/'tools/media_weekly_presentation.py'
spec=importlib.util.spec_from_file_location('effectiveness',p);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
now=2000000
base={'mediaProducers':{'health':{'issues':[{'active':False,'resolvedAt':now-10,'resolutionKind':'archived_unknown'}],
'reconciledThisWeek':[{'app':'Sonarr','id':'same','arrReconciledAt':now-5},{'app':'Sonarr','id':'same','arrReconciledAt':now-5}]}}}
r='\n'.join(m.automation_effectiveness(base,now,now-604800));assert 'reconciliations this week: 1' in r and 'closures: 0' in r and 'unavailable/stale' in r
base['operationalWork']={'schema':1,'observedAt':now-5,'work':[{'name':'media_cleanup','pending':True,'scheduled':True,'blockedSince':now-1000,'missedEligibleOpportunities':2}]}
r='\n'.join(m.automation_effectiveness(base,now,now-604800));assert '1 repeatedly deferred' in r and 'media_cleanup' in r
base['operationalWork']['observedAt']=now+300
assert 'unavailable/stale' in '\n'.join(m.automation_effectiveness(base,now,now-604800))
print('Exact reconciliation counts, administrative closures, stale/future evidence and genuine missed work passed')
base['mediaProducers']['health']['issues'] += [
 {'active':False,'resolvedAt':now-10,'firstSeen':now-130,'resolutionKind':'automatic'},
 {'active':True,'classification':'IDENTITY_CONFLICT','severity':'WARNING'},
 {'active':True,'classification':'IDENTITY_CONFLICT','severity':'WARNING'}]
r='\n'.join(m.automation_effectiveness(base,now,now-604800))
assert 'median 2 min (1 recorded samples)' in r and 'identity conflict: 2' in r and 'administrative closures: 1' in r
print('Verified resolution median, administrative separation and compact top blocker groups passed')

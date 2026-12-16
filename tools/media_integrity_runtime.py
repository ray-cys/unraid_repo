# Read-only decoder policy. One parent commits state; parallel children inspect
# isolated files and return evidence, never native Arr actions or checkpoints.
import collections, copy, heapq, multiprocessing


def investigation_required(entry):
    return any((entry.get(slot) or {}).get('kind') in ('decode_error','read_error','intermittent_error','unverified_prior_decoder_evidence') for slot in ('issue','auditIssue'))

def sample_lane(cfg,path,entry):
    return (cfg.get('sampling',False) and (not cfg.get('targeted') or path in cfg.get('newImports',{}))
            and not (cfg.get('formula1Followups',{}).get(path,0)>entry.get('verifiedAt',0))
            and path not in cfg.get('deepPriority',cfg.get('recoveryPriority',[]))
            and path not in cfg.get('evidencePaths',[]) and not entry.get('replacementPending')
            and not investigation_required(entry))


def gpu_video_diagnostics(text,codecs):
    # A video-only hardware command still probes unmapped audio headers. Its
    # expected probing advisories cannot invalidate independently checked video;
    # all selected audio is verified separately. Unknown/error lines stay intact.
    return '\n'.join(line for line in selected_diagnostics(text,codecs).splitlines()
        if not re.search(r'\[aist#[^]\n]+\] \[warning\] Guessed Channel Layout: [^\n]+$|\[warning\] Could not find codec parameters for stream \d+ \(Audio: [^\n]*\): unspecified sample format$',line))


def decoder_memory_failure(result):
    return (not result.get('stop') and bool(re.search(
        r'out of memory|cannot allocate memory|(?:thread_)?get_buffer\(\) failed',
        result.get('err',''),re.I)))

def decoder_retry_headroom(memory_mib):
    try:
        available=int(next(v.split()[1] for v in open('/proc/meminfo') if v.startswith('MemAvailable:')))*1024
        for limit,usage in (('/sys/fs/cgroup/memory.max','/sys/fs/cgroup/memory.current'),('/sys/fs/cgroup/memory/memory.limit_in_bytes','/sys/fs/cgroup/memory/memory.usage_in_bytes')):
            if not os.path.isfile(limit):continue
            value=open(limit).read().strip()
            if value!='max':available=min(available,int(value)-int(open(usage).read().strip()))
            break
        return available>=(memory_mib+2048)*1024**2
    except (OSError,StopIteration,ValueError):return False

def retry_decoder_memory(audit,args,fd,seconds,result):
    if args[0]!='ffmpeg' or not decoder_memory_failure(result):return result
    end=time.monotonic()+max(0,seconds-result.get('wall',0));wall=result.get('wall',0)
    original=identity(os.fstat(fd));attempts=[]
    command=list(args)
    for flag in ('-threads','-threads:v','-threads:a','-filter_threads','-filter_complex_threads'):
        if flag in command:command[command.index(flag)+1]='1'
    for memory in (4096,8192):
        if memory<=audit.cfg['memoryMiB']:continue
        if not audit.wait_slot() or (GPU_ACTIVE and not GPU_ALLOWED):break
        remaining=min(end-time.monotonic(),audit.remaining()-2,
            audit.file_deadline-time.monotonic() if audit.file_deadline else seconds)
        if remaining<5 or not decoder_retry_headroom(memory):break
        if identity(os.fstat(fd))!=original:break
        current=run_process(command,fd,remaining,audit.beat,memory)
        wall+=current.get('wall',0)
        attempts.append({'memoryMiB':memory,'threads':1,'exit':current.get('code'),'stop':current.get('stop','')})
        audit.stats['memoryRetryAttempts']=audit.stats.get('memoryRetryAttempts',0)+1
        if identity(os.fstat(fd))!=original:
            current=dict(current,code=1,stop='changed',err='Source identity changed during resource retry; no verification credit')
        result=current
        if not decoder_memory_failure(result):
            if result.get('code')==0 and not result.get('stop'):
                audit.stats['memoryRetriesSucceeded']=audit.stats.get('memoryRetriesSucceeded',0)+1
            break
    return dict(result,wall=wall,memoryRetries=attempts)

class IntegrityQueues:
    """Build once; requeue only the file just changed. Sleepers retain deadlines."""
    def __init__(self,audit):
        self.audit=audit;self.heaps=collections.defaultdict(list);self.sleepers=[];self.serial=0
        self.spent=collections.Counter();self.library_cursor=audit.state.get('decodeLibraryCursor')
        for path in audit.found:self.put(path)
        audit.stats['queueBuilds']=audit.stats.get('queueBuilds',0)+1
    def classify(self,path):
        a=self.audit;e=a.state['files'][path];now=time.time()
        if path in a.cfg.get('evidencePaths',[]):return None
        if a.formula1_followup(path,e):return 'replacement'
        if path in a.cfg.get('deepPriority',a.cfg.get('recoveryPriority',[])):
            return None if e.get('verifiedAt',0)>0 and not e.get('issue') and not e.get('auditIssue') else 'replacement'
        if path in a.cfg.get('formula1Followups',{}):return None
        if sample_lane(a.cfg,path,e):
            passed=(e.get('sample') or {}).get('verifiedAt',0)
            imported=a.cfg.get('newImports',{}).get(path)
            if imported and ((e.get('importSource') or {}).get('fileId')!=imported.get('fileId') or e.get('importSampleVerifiedAt',0)<imported.get('importedAt',0)):return 'imports'
            if passed and now-passed<a.cfg['recheckDays']*86400:return None
            if path in a.cfg.get('newImports',{}):return 'imports'
            return 'imports' if not passed and now-e.get('observedAt',0)<=2*86400 else 'baseline'
        if investigation_required(e):return 'investigation'
        if e.get('verifiedAt') and now-e['verifiedAt']<a.cfg['recheckDays']*86400:return None
        return 'baseline'
    def put(self,path):
        lane=self.classify(path)
        if lane is None:return
        a=self.audit;e=a.state['files'][path];self.serial+=1
        ready=e.get('notBefore',0)
        if ready>time.time():heapq.heappush(self.sleepers,(ready,self.serial,path));return
        library=next(s for s in a.cfg['libraries'] if path.startswith(s+'/'))
        deadline=a.cfg.get('priorityDeadlines',{}).get(path,0) or float('inf')
        key=(deadline if lane=='replacement' else e.get('lastAttemptAt',0),self.serial,path)
        heapq.heappush(self.heaps[(lane,library)],key)
    def pop(self):
        while self.sleepers and self.sleepers[0][0]<=time.time():self.put(heapq.heappop(self.sleepers)[2])
        available={lane for (lane,lib),q in self.heaps.items() if q}
        if not available:return None,None
        # Earliest replacement deadline first. Otherwise weighted service keeps
        # investigations <=20% while reserving baseline work against import bursts.
        total=max(.001,sum(self.spent.values()))
        urgent=any(q and q[0][0]<=time.time()+600 for (k,lib),q in self.heaps.items() if k=='replacement')
        if 'replacement' in available and (urgent or len(available)==1 or self.spent['replacement']<=max(10,.65*total)):lane='replacement'
        else:
            total=max(.001,sum(self.spent.values()))
            choices=(available-{'replacement'})-({'investigation'} if self.spent['investigation']>=max(10,.2*self.audit.cfg.get('budgetSeconds',7200)) else set())
            if not choices:
                if 'replacement' in available:choices={'replacement'}
                else:return None,None
            weights={'imports':.6,'baseline':.25,'investigation':.15,'replacement':.65}
            lane=min(choices,key=lambda k:(self.spent[k]/weights[k],{'replacement':0,'imports':1,'baseline':2,'investigation':3}[k]))
        libs=self.audit.cfg['libraries'];start=(libs.index(self.library_cursor)+1)%len(libs) if self.library_cursor in libs else 0
        lib=next(libs[(start+i)%len(libs)] for i in range(len(libs)) if self.heaps[(lane,libs[(start+i)%len(libs)])])
        self.library_cursor=lib;self.audit.state['decodeLibraryCursor']=lib
        return heapq.heappop(self.heaps[(lane,lib)])[2],lane

def import_priority_counts(state,cfg,now):
    pending=[(p,r) for p,r in cfg.get('newImports',{}).items() if (state['files'].get(p,{}).get('sample') or {}).get('verifiedAt',0)<r.get('importedAt',0)]
    summary=cfg.get('importQueueSummary') or {}
    return {'pending':summary.get('pending',len(pending)),'currentBatch':len(pending),'oldestAgeSeconds':max(0,now-summary['oldestAt']) if summary.get('oldestAt') else max([max(0,now-r['importedAt']) for p,r in pending] or [0])}

def gpu_summary(stats):
    successes=stats.get('gpuVideoRangesPassed',0)
    stats['gpuRunSummary']={'hardwareVideoRanges':successes,'softwareFallbacks':stats.get('gpuFallbacks',0),
        'unsupported':stats.get('gpuUnsupported',0),'yielded':stats.get('gpuYields',0),'fallbackReasons':stats.get('gpuFallbackReasons',{}),
        'status':'working_with_fallbacks' if successes and stats.get('gpuFallbacks') else 'working' if successes else stats.get('gpuStatus','not_checked')}
    if successes and stats.get('gpuStatus')=='not_checked':stats.update(gpuStatus='available',gpuReason='Hardware video decoding verified by isolated sample readers')
    if successes and stats.get('gpuStatus')=='unverified_acceleration':
        stats['gpuLastFileStatus']=stats['gpuStatus'];stats['gpuStatus']='available_with_fallbacks'
        stats['gpuReason']='Hardware decoding succeeded during this run; individual limitations used software or deferred checks'

def replacement_circuit(state,now):
    groups=collections.defaultdict(list)
    for path,e in state['files'].items():
        i=e.get('issue') or {}
        if i.get('kind')!='decode_error' or i.get('identity')!=e.get('identity') or i.get('lastSeen',0)<now-86400:continue
        # Stream addresses/paths vary; failure_signature removes presentation
        # noise. The new toolchain requires human review for a burst of failures.
        signature=failure_signature(i.get('evidence',''))
        if signature:groups[signature].append(path)
    burst=next((v for v in groups.values() if len({p.split('/')[1] for p in v})>=3),[])
    changed=state.get('toolchainChangedAt',0)
    previous=state.get('replacementCircuit') or {}
    retained=[p for p in previous.get('paths',[]) if (state['files'].get(p,{}).get('issue') or {}).get('kind')=='decode_error']
    active=bool((burst and changed and now-changed<7*86400) or (previous.get('active') and retained))
    if not burst and active:burst=retained
    return {'active':active,'reason':'Matching primary-video failures across unrelated files after a toolchain change; new replacement admissions paused' if active else '',
        'affectedFiles':len(burst),'paths':burst[:32],'toolchainChangedAt':changed}

def sample_child(conn,cfg,state,path):
    global STOP,ACTIVE
    STOP='';ACTIVE=None
    # Linux parent-death signalling prevents readers surviving a killed parent.
    import ctypes
    parent_pid=os.getppid();ctypes.CDLL(None).prctl(1,signal.SIGTERM)
    if os.getppid()!=parent_pid:return
    signal.signal(signal.SIGTERM,stop_handler);signal.signal(signal.SIGINT,stop_handler)
    try:
        audit=Audit(cfg,state);audit.checkpoint=lambda *a,**k:None;audit.beat=audit.read_control
        audit.work(path);audit.progress_counts()
        conn.send({'path':path,'entry':audit.state['files'][path],'stats':audit.stats,'activity':audit.state.get('lastActivity',{}),
                   'paths':{k:list(v) for k,v in audit.run_paths.items()}})
    except BaseException as exc:
        conn.send({'path':path,'error':type(exc).__name__})
    finally:kill_child(ACTIVE);conn.close()

def isolated_samples(audit,paths,merge=True):
    """At most two readers; termination is forwarded so FFmpeg is reaped."""
    context=multiprocessing.get_context('fork');children=[];results=[];start=time.monotonic()
    try:
        for path in paths[:2]:
            parent,child=context.Pipe(False);cfg=dict(audit.cfg,budgetSeconds=max(1,audit.remaining()-2),invocationId=None)
            state={'schema':1,'hostRoot':cfg['hostRoot'],'libraries':cfg['libraries'],'toolset':cfg['toolset'],'files':{path:copy.deepcopy(audit.state['files'][path])}}
            proc=context.Process(target=sample_child,args=(child,cfg,state,path));proc.start();child.close();children.append((proc,parent,path))
        while children:
            audit.beat()
            for proc,pipe,path in children[:]:
                if pipe.poll():
                    try:result=pipe.recv()
                    except EOFError:result={'path':path,'error':'worker_exit'}
                    proc.join(1);results.append(result);pipe.close();children.remove((proc,pipe,path))
                elif not proc.is_alive():results.append({'path':path,'error':'worker_exit'});pipe.close();children.remove((proc,pipe,path))
            if audit.stopped():break
            if children:time.sleep(.05)
    finally:
        for proc,pipe,path in children:
            if proc.is_alive():proc.terminate()
            proc.join(4)
            if proc.is_alive():proc.kill();proc.join(2)
            pipe.close()
    if merge:
        for result in results:
            path=result['path'];old=audit.state['files'][path];entry=result.get('entry')
            if not entry:
                old['notBefore']=int(time.time())+300;old['deferredReason']='Isolated sample worker unavailable; no corruption inferred';continue
            validate_state({'schema':1,'files':{path:entry}},audit.cfg)
            try:unchanged=identity(os.stat(os.path.join(audit.cfg['root'],path),follow_symlinks=False))==entry['identity']==old['identity']
            except OSError:unchanged=False
            if not unchanged:old['notBefore']=int(time.time())+300;continue
            audit.state['files'][path]=entry
            for k,v in result['stats'].items():
                if k in ('sampleRangesPassed','decodeWallSeconds','mediaSecondsDecoded','gpuSamplesPassed','cpuSamplesPassed','gpuVideoRangesPassed','cpuAudioRangesPassed','gpuFallbacks','gpuYields','gpuUnsupported','gpuProbeSeconds','memoryRetryAttempts','memoryRetriesSucceeded'):
                    audit.stats[k]=audit.stats.get(k,0)+v
            for reason,count in result['stats'].get('gpuFallbackReasons',{}).items():
                reasons=audit.stats.setdefault('gpuFallbackReasons',{});reasons[reason]=reasons.get(reason,0)+count
            if result['stats'].get('gpuStatus')=='unavailable':
                audit.stats.update(gpuStatus='unavailable',gpuReason=result['stats'].get('gpuReason','Device check failed in an isolated reader'))
            for phase,seconds in result['stats'].get('phaseWallSeconds',{}).items():
                profile=audit.stats.setdefault('phaseWallSeconds',{});profile[phase]=profile.get(phase,0)+seconds
            audit.stats['decoderStartupWallSeconds']=audit.stats.get('decoderStartupWallSeconds',0)+result['stats'].get('decoderStartupWallSeconds',0)
            for k,values in result['paths'].items():audit.run_paths[k].update(values)
            if result.get('activity'):audit.state['lastActivity']=result['activity']
            audit.dirty=True
    return results,time.monotonic()-start

def selected_workers(cfg,state):
    profile=state.get('workerBenchmark') or {};now=time.time()
    if not isinstance(profile,dict):return 1
    try:free=int(next(line.split()[1] for line in open('/proc/meminfo') if line.startswith('MemAvailable:')))*1024
    except (OSError,StopIteration,ValueError):return 1
    # Host MemAvailable alone can overstate a memory-limited Docker container.
    for maximum,current in (('/sys/fs/cgroup/memory.max','/sys/fs/cgroup/memory.current'),('/sys/fs/cgroup/memory/memory.limit_in_bytes','/sys/fs/cgroup/memory/memory.usage_in_bytes')):
        if not os.path.isfile(maximum):continue
        try:
            value=open(maximum).read().strip()
            if value!='max':
                headroom=int(value)-int(open(current).read().strip())
                if headroom<max(6*1024**3,(2*int(cfg.get('memoryMiB',2048))+1024)*1024**2):return 1
        except (OSError,ValueError):return 1
        break
    phases=profile.get('phases') or []
    measured=(profile.get('complete') is True and isinstance(profile.get('speedup'),(int,float)) and math.isfinite(profile['speedup']) and profile['speedup']>=1.15
              and isinstance(phases,list) and len(phases)==4 and [r.get('workers') for r in phases if isinstance(r,dict)]==[1,2,2,1]
              and profile.get('files',0)>=4 and all(r.get('files')==profile['files'] for r in phases))
    return 2 if (measured and profile.get('approvedWorkers')==2 and profile.get('fingerprint')==cfg.get('benchmarkFingerprint')
        and now-30*86400<profile.get('at',0)<=now and free>=8*1024**3 and CONTROL_MODE=='run' and GPU_ALLOWED) else 1

def benchmark_workers(audit,publish=True):
    """ABBA order balances warm-cache effects. Benchmark grants no file credit."""
    candidates=[]
    for path,e in sorted(audit.state['files'].items()):
        if e.get('issue') or e.get('auditIssue') or not e.get('probeAt') or not e.get('duration',0)>60:continue
        if not any(path.startswith(s+'/') for s in audit.cfg['libraries']):continue
        candidates.append(path)
    # Distinct libraries/codecs/sizes where recorded; all paths are reopened with
    # the normal no-symlink/unchanged-file guards in isolated readers.
    proven=[p for p in candidates if (audit.state['files'][p].get('sample') or {}).get('verifiedAt',0)>0]
    if len(proven)>=4:candidates=proven
    candidates=sorted(candidates,key=lambda p:(tuple(audit.state['files'][p].get('codecs',[])),int(audit.state['files'][p]['identity'][2])))
    if len(candidates)<4:raise ValueError('Not enough unchanged probed files for concurrency benchmark')
    picks=list(dict.fromkeys([candidates[0],candidates[len(candidates)//3],candidates[2*len(candidates)//3],candidates[-1]]))
    phases=[];warmup=None;success=True;durations={1:[],2:[]}
    for phase_index,workers in enumerate((2,1,2,2,1)):
        warming=phase_index==0
        if audit.remaining()<35:success=False;break
        phase=time.monotonic();complete=0;gpu_ranges=0;cpu_audio=0;fallbacks=0
        for offset in range(0,len(picks),workers):
            if audit.remaining()<10:success=False;break
            paths=picks[offset:offset+workers];scratch={'schema':1,'hostRoot':audit.cfg['hostRoot'],'libraries':audit.cfg['libraries'],'toolset':audit.cfg['toolset'],'files':{p:copy.deepcopy(audit.state['files'][p]) for p in paths}}
            for path in paths:
                e=scratch['files'][path];e.pop('sample',None);e.pop('importSource',None);e['notBefore']=0
            cfg=dict(audit.cfg,targeted=False,sampling=True,sampleSeconds=5,sampleFileWallSeconds=20,mode='benchmark_sample',budgetSeconds=min(45,audit.remaining()-2),invocationId=None)
            sub=Audit(cfg,scratch);sub.checkpoint=lambda *a,**k:None
            results,wall=isolated_samples(sub,paths,False)
            complete+=sum(bool((r.get('entry',{}).get('sample') or {}).get('verifiedAt')) for r in results)
            gpu_ranges+=sum(r.get('stats',{}).get('gpuVideoRangesPassed',0) for r in results)
            cpu_audio+=sum(r.get('stats',{}).get('cpuAudioRangesPassed',0) for r in results)
            fallbacks+=sum(r.get('stats',{}).get('gpuFallbacks',0) for r in results)
            if not warming and any(r.get('error') for r in results):success=False
        elapsed=time.monotonic()-phase
        measured={'workers':workers,'seconds':round(elapsed,3),'files':complete,'gpuVideoRanges':gpu_ranges,'cpuAudioRanges':cpu_audio,'gpuFallbacks':fallbacks}
        if warming:warmup=measured
        else:
            durations[workers].append(elapsed);phases.append(measured)
            if complete!=len(picks):success=False
    ratio=(sum(durations[1])/sum(durations[2])) if len(durations[1])==2 and len(durations[2])==2 and sum(durations[2])>0 else 0
    # Keep explicit budgets and a meaningful margin; noisy/incomplete results
    # never enable parallel production readers.
    approved=2 if success and ratio>=1.15 else 1
    audit.state['workerBenchmark']={'at':int(time.time()),'fingerprint':audit.cfg.get('benchmarkFingerprint'),'approvedWorkers':approved,
        'speedup':round(ratio,3),'complete':success,'warmup':warmup,'phases':phases,'files':len(picks),'policy':'Warm-up then ABBA; minimum 15 percent measured throughput improvement; runtime admission requires 8 GiB available RAM'}
    audit.stats.update(mode='benchmark',targeted=True,reason='Concurrency benchmark completed; selected '+str(approved)+' sample worker(s); no library coverage credited',benchmark=audit.state['workerBenchmark'])
    audit.dirty=True
    if publish:audit.checkpoint(True);emit({'type':'complete','stats':audit.stats})
    return audit.state['workerBenchmark']

def renew_worker_benchmark(audit):
    profile=audit.state.get('workerBenchmark') or {};now=time.time()
    if not isinstance(profile,dict):profile={}
    expired=(profile.get('fingerprint')!=audit.cfg.get('benchmarkFingerprint') or now-profile.get('at',0)>(30 if profile.get('complete') else 7)*86400)
    if not (expired and audit.cfg.get('benchmarkFingerprint') and audit.cfg.get('mode')=='scan' and not audit.cfg.get('targeted') and audit.remaining()>900
            and not audit.cfg.get('deepPriority',audit.cfg.get('recoveryPriority',[])) and not audit.cfg.get('newImports')):return
    cfg=dict(audit.cfg,budgetSeconds=min(180,audit.remaining()-120),mode='benchmark',invocationId=None)
    sub=Audit(cfg,copy.deepcopy(audit.state));sub.checkpoint=lambda *a,**k:None
    start=time.monotonic()
    try:audit.state['workerBenchmark']=benchmark_workers(sub,False)
    except (OSError,ValueError):audit.state['workerBenchmark']={'at':int(time.time()),'fingerprint':cfg['benchmarkFingerprint'],'approvedWorkers':1,'complete':False,'reason':'Renewal incomplete; one reader retained'}
    audit.stats['benchmarkWallSeconds']=time.monotonic()-start;audit.dirty=True


"""Exact optional-overlay notices stay informative; actionable failures survive."""
import ast, hashlib, json, os, pathlib, subprocess, sys, tempfile, time
root=pathlib.Path(__file__).resolve().parents[1]
source=(root/'user_script/docker_service_watchdog.sh').read_text()
reader=source.split('read_native_run_log() {',1)[1].split("program=\"$(cat <<'PY'\n",1)[1].split('\nPY\n',1)[0]
os.environ['TZ']='UTC';time.tzset();now=1796043600
notice='No Items found for Overlay File (0) FLAC'
skip='This file not scheduled to run'
with tempfile.TemporaryDirectory() as d:
    path=pathlib.Path(d)/'meta.log'
    def run(messages,saved=None,profile='kometa'):
        entries=[('INFO','Starting Run')]+messages+[('INFO','Finished Run'),('INFO','Start Time: earlier Finished: now Run Time: 0:01:00')]
        path.write_text(''.join(f'[2026-11-30 12:00:{i:02},123] [{profile}.py:499] [{level}] | {message} |\n' for i,(level,message) in enumerate(entries)))
        return json.loads(subprocess.check_output([sys.executable,'-c',reader,profile,str(path),'134217728',str(now),'fixture'],input=json.dumps(saved or {}).encode()))
    result=run([('WARNING',notice)])
    assert result['result']=='success' and not result['findings']
    cat=result['reader']['maintenance'];assert len(cat['issues'])==1
    assert next(iter(cat['issues'].values()))['severity']=='INFO'
    assert result['reader']['completed']['informational']['emptyOverlayNotices']==1
    result=run([('WARNING',skip)])
    assert result['result']=='success' and not result['findings']
    assert result['reader']['completed']['informational']['scheduledFileSkips']==1
    for level,message in [('ERROR',skip),('WARNING','This file not scheduled to run because its schedule is invalid'),('ERROR',notice),('WARNING','Plex Error: resolution: No matches found with regex pattern SD'),('WARNING','Overlay image file not found /assets/FLAC.png')]:
        result=run([('WARNING',notice),(level,message)])
        assert result['result']==('completed-errors' if level=='ERROR' else 'completed-warnings')
    # Retained exact warnings migrate even when the log has not changed.
    result=run([('WARNING',notice)]);state=result['reader'];record=next(iter(state['maintenance']['issues'].values()));record['severity']='WARNING'
    state['completed']['result']='completed-warnings';state['completed']['findings']={'warnings':{'keys':[hashlib.sha256(notice.encode()).hexdigest()[:24]],'examples':[notice]}}
    result=json.loads(subprocess.check_output([sys.executable,'-c',reader,'kometa',str(path),'134217728',str(now),'fixture'],input=json.dumps(state).encode()))
    assert result['result']=='success' and not result['findings']
    result=run([('WARNING',skip)]);state=result['reader'];record=next(iter(state['maintenance']['issues'].values()));record['severity']='WARNING'
    state['completed']['result']='completed-warnings';state['completed']['findings']={'warnings':{'keys':[hashlib.sha256(skip.encode()).hexdigest()[:24]],'examples':[skip]}}
    result=json.loads(subprocess.check_output([sys.executable,'-c',reader,'kometa',str(path),'134217728',str(now),'fixture'],input=json.dumps(state).encode()))
    assert result['result']=='success' and not result['findings']
report=(root/'user_script/media_stack_report.sh').read_text()
embedded=report.split("<<'PYWEEKLY'\n",1)[1].split('\nPYWEEKLY\n',1)[0]
fn=next(n for n in ast.parse(embedded).body if isinstance(n,ast.FunctionDef) and n.name=='informational_kometa_notice')
namespace={'re':__import__('re')};exec(compile(ast.Module(body=[fn],type_ignores=[]),'report','exec'),namespace)
check=namespace['informational_kometa_notice'];assert check({'severity':'WARNING','message':notice})
assert check({'severity':'WARNING','message':skip})
assert not check({'severity':'ERROR','message':skip})
assert not check({'severity':'ERROR','message':notice})
assert not check({'severity':'WARNING','message':'No items found for required collection'})
print('PASS: exact zero-match notices, actionable failures, retained-state migration and weekly classification')

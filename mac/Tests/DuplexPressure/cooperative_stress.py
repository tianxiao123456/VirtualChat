#!/usr/bin/env python3
"""Repeated actual e4 cooperative cancellations with unchanged PCM and no cold reload.
All outputs in a disposable temp dir; no microphone/playback/API/audio library changes.
"""
import ctypes, hashlib, json, os, pathlib, queue, statistics, subprocess, tempfile, threading, time, uuid, wave
root=pathlib.Path(__file__).resolve().parents[2]
voice=pathlib.Path.home()/'VirtualChatVoice'
helper=root/'Resources/voice-setup/call_voice_worker.py'
lib=ctypes.CDLL('/usr/lib/libproc.dylib')
lib.proc_pidinfo.argtypes=[ctypes.c_int,ctypes.c_int,ctypes.c_uint64,ctypes.c_void_p,ctypes.c_int]
lib.proc_pidinfo.restype=ctypes.c_int
class ProcTaskInfo(ctypes.Structure):
    _fields_=[(f,ctypes.c_uint64) for f in ('virtual','resident','user','system','threads_user','threads_system')]+[(f,ctypes.c_int32) for f in ('policy','faults','pageins','cow','mach_sent','mach_recv','mach_calls','unix_calls','csw','threadnum','numrunning','priority')]
def sample(pid):
    p=ProcTaskInfo()
    if lib.proc_pidinfo(pid,4,0,ctypes.byref(p),ctypes.sizeof(p))!=ctypes.sizeof(p):return None
    return {'rss_MiB':round(p.resident/1048576,1),'threads':p.threadnum,'running':p.numrunning}
def report(obj):print(json.dumps(obj,ensure_ascii=False),flush=True)
with tempfile.TemporaryDirectory(prefix='virtualchat-cooperative-stress-') as tmp:
    d=pathlib.Path(tmp);(d/'GPT-SoVITS').symlink_to(voice/'GPT-SoVITS',target_is_directory=True)
    env=dict(os.environ,PYTHONUTF8='1',PYTHONIOENCODING='utf-8',HF_HUB_OFFLINE='1',TRANSFORMERS_OFFLINE='1',HF_DATASETS_OFFLINE='1',VIRTUALCHAT_LOW_LATENCY='1',
        NLTK_DATA=str(voice/'gpt-env/nltk_data'),HF_HOME=str(voice/'cache/huggingface'),TORCH_HOME=str(voice/'cache/torch'),NUMBA_CACHE_DIR=str(voice/'cache/numba'),MPLCONFIGDIR=str(voice/'cache/matplotlib'),OMP_NUM_THREADS='4',MKL_NUM_THREADS='4',OPENBLAS_NUM_THREADS='4',TMPDIR=tmp)
    started=time.monotonic()
    p=subprocess.Popen([str(voice/'gpt-env/bin/python'),str(helper),'--root',tmp,'--epoch','4'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,env=env,text=True,encoding='utf-8')
    q=queue.Queue();read_thread=threading.Thread(target=lambda:[q.put(json.loads(line)) for line in p.stdout],daemon=True);read_thread.start()
    stopped=threading.Event();samples=[]
    def monitor():
        while not stopped.is_set():
            if s:=sample(p.pid):samples.append(s)
            stopped.wait(.05)
    def send(obj):p.stdin.write(json.dumps(obj,ensure_ascii=False)+'\n');p.stdin.flush()
    def job(text):
        ident=str(uuid.uuid4());name='.virtualchat-duplex-'+ident+'.wav'
        send({'event':'render','id':ident,'text':text,'filename':name,'fast':True})
        return ident,d/'outputs'/name
    def result(ident):
        msg=q.get(timeout=90)
        assert msg.get('id')==ident and msg.get('event') in ('done','cancelled'),msg
        return msg['event']
    def wav(f):
        with wave.open(str(f),'rb') as w:
            assert (w.getnchannels(),w.getframerate(),w.getsampwidth())==(1,32000,2) and w.getnframes()>3200
            frames=w.readframes(w.getnframes())
            return hashlib.sha256(frames).hexdigest()
    def render(text):
        t=time.monotonic();ident,f=job(text);assert result(ident)=='done'
        elapsed=(time.monotonic()-t)*1000;h=wav(f);f.unlink();return elapsed,h
    try:
        ready=q.get(timeout=120);assert ready.get('event')=='ready' and 'cancel_v1' in ready.get('capabilities',[]),ready
        report({'event':'ready','ms':round((time.monotonic()-started)*1000,1),'worker':sample(p.pid)})
        thread=threading.Thread(target=monitor,daemon=True);thread.start()
        sentence='这是一个超过二十字的固定参考句子，用于比较多次取消前后完全相同的合成波形。'
        first_ms,first_hash=render(sentence);report({'event':'baseline_wave','ms':round(first_ms,1),'sha256':first_hash})
        timings=[];new_delays=[];states=[]
        for i,delay in enumerate([.03,.15,.4,.8,1.15,.3,.05,.9,.6,.25]):
            long=f'这是第{i+1}次正在生成的旧回复，用户随时可能插话。我们先讲一个较长的合成例子，用来验证保留热声库的取消逻辑。'
            ident,f=job(long);time.sleep(delay)
            t=time.monotonic();send({'event':'cancel','id':ident})
            state=result(ident);cancel_ms=(time.monotonic()-t)*1000
            if state=='cancelled':assert not f.exists(),f
            else:assert f.exists();f.unlink()
            assert p.poll() is None
            new_ms,new_hash=render(f'第{i+1}次新回复已经开始。')
            states.append(state);timings.append(cancel_ms);new_delays.append(new_ms)
            report({'round':i+1,'request_after_ms':int(delay*1000),'terminal':state,'cancel_to_terminal_ms':round(cancel_ms,2),'next_WAV_ms':round(new_ms,2),'worker':sample(p.pid)})
        last_ms,last_hash=render(sentence)
        assert last_hash==first_hash,(first_hash,last_hash)
        assert all(s=='cancelled' for s in states),states
        assert not list((d/'outputs').glob('*.wav'))
        report({'event':'summary','cancels':len(states),'same_resident_worker':p.poll() is None,'cancel_median_ms':round(statistics.median(timings),2),'cancel_max_ms':round(max(timings),2),'new_WAV_median_ms':round(statistics.median(new_delays),1),'new_WAV_max_ms':round(max(new_delays),1),'normal_PCM_same_after_10':last_hash==first_hash,'peak_RSS_MiB':max(x['rss_MiB'] for x in samples),'peak_threads':max(x['threads'] for x in samples),'worker_after':sample(p.pid)})
        print('PASS 10 actual cancellations, no stale waveform, identical normal PCM, no model reload',flush=True)
    finally:
        stopped.set()
        if p.poll() is None:
            try:send({'event':'close'});p.wait(timeout=8)
            except (OSError,subprocess.TimeoutExpired):p.terminate();p.wait(timeout=5)

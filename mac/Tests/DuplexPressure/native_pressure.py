#!/usr/bin/env python3
"""Independent physical-resource pressure test of two native ASR roles and actual local e4 synthesis.
Synthetic 16 kHz PCM is sent on real-time deadlines. No microphone, speaker, user transcript,
paid API, or external network. The worker's own generated files stay inside a scratch directory.
This measures native scheduling/IPC, not acoustic echo, Swift UI or actual playback gaps.
"""
import array, concurrent.futures, ctypes, json, math, os, pathlib, queue, statistics, struct
import subprocess, tempfile, threading, time, uuid, wave
root=pathlib.Path(__file__).resolve().parents[2]
runtime=root/'Resources/local-asr/runtime'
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
    return {'rss':p.resident,'cpu_ns':p.user+p.system,'threads':p.threadnum,'running':p.numrunning,'pageins':p.pageins}
def vm_stats():
    p=subprocess.run(['/usr/bin/vm_stat'],capture_output=True,text=True)
    return {line.split(':')[0]:int(line.split(':')[1].strip().rstrip('.')) for line in p.stdout.splitlines() if ':' in line and line.split(':')[1].strip().rstrip('.').isdigit()}
def report(d):print(json.dumps(d,ensure_ascii=False),flush=True)
def norm(s):return ''.join(c.lower() for c in s if c.isalnum())
def pct(xs,p):
    if not xs:return 0
    return sorted(xs)[min(len(xs)-1,math.ceil(len(xs)*p)-1)]
class Worker:
    def __init__(self,mode,front=False):
        cmd=[str(runtime/'virtualchat-asr'),str(runtime/'model.int8.onnx'),str(runtime/'tokens.txt')]
        if mode=='bilingual':cmd.append(mode)
        if front:cmd.append('front')
        self.p=subprocess.Popen(cmd,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
        self.q=queue.Queue();self.events=[];self.lock=threading.Lock()
        self.reader=threading.Thread(target=self.read,daemon=True);self.reader.start()
        begin=time.monotonic();_,e=self.receive('boot',0)
        assert e['text']==('front-'+mode if front else ('bilingual' if mode=='bilingual' else '')),e
        self.boot_ms=(time.monotonic()-begin)*1000
    def read(self):
        for line in self.p.stdout:
            e=json.loads(line);t=time.monotonic()
            with self.lock:self.events.append((t,e))
            self.q.put((t,e))
    def receive(self,kind,id):
        while True:
            t,e=self.q.get(timeout=15)
            if e['id']!=id:continue
            if e['event']=='error':raise RuntimeError(e)
            if e['event']==kind:return t,e
    def send(self,op,id,pcm=()):
        packet=struct.pack('<III',op,id,len(pcm))+struct.pack('<%df'%len(pcm),*pcm)
        self.p.stdin.write(packet);self.p.stdin.flush()
    def realtime(self,id,pcm):
        self.send(1,id);self.receive('ready',id)
        begin=time.monotonic();deadlines=[];writes=[];delivered={}
        for off in range(0,len(pcm),512):
            due=begin+off/16000
            remain=due-time.monotonic()
            if remain>0:time.sleep(remain)
            t=time.monotonic();deadlines.append(max(0,(t-due)*1000))
            chunk=pcm[off:off+512]
            self.send(2,id,chunk);end=time.monotonic()
            writes.append((end-t)*1000);delivered[off+len(chunk)]=end
        fed=time.monotonic();self.send(3,id);done,e=self.receive('final',id)
        with self.lock:acks=[(t,int(m['text'])) for t,m in self.events if m['id']==id and m['event']=='ack' and m['text'].isdigit()]
        ack_delays=[(t-delivered[n])*1000 for t,n in acks if n in delivered]
        return {'text':e['text'],'deadline_p95_ms':round(pct(deadlines,.95),3),'deadline_max_ms':round(max(deadlines),3),'write_max_ms':round(max(writes),3),'ack_max_ms':round(max(ack_delays,default=0),3),'final_ms':round((done-fed)*1000,2)}
    def replay(self,id,pcm):
        begin=time.monotonic();self.send(1,id);ready,_=self.receive('ready',id)
        for off in range(0,len(pcm),4096):
            self.send(2,id,pcm[off:off+4096])
        self.send(3,id);done,e=self.receive('final',id)
        return {'text':e['text'],'ready_ms':round((ready-begin)*1000,3),'total_ms':round((done-begin)*1000,2),'rtf':round((done-begin)/(len(pcm)/16000),4)}
    def close(self):
        if self.p.poll() is None:
            self.p.stdin.close()
            try:self.p.wait(timeout=3)
            except subprocess.TimeoutExpired:self.p.terminate();self.p.wait(timeout=3)
class Voice:
    def __init__(self,scratch):
        scratch.mkdir();(scratch/'GPT-SoVITS').symlink_to(voice/'GPT-SoVITS',target_is_directory=True)
        env=dict(os.environ,PYTHONUTF8='1',PYTHONIOENCODING='utf-8',HF_HUB_OFFLINE='1',TRANSFORMERS_OFFLINE='1',HF_DATASETS_OFFLINE='1',VIRTUALCHAT_LOW_LATENCY='1',
                 NLTK_DATA=str(voice/'gpt-env/nltk_data'),HF_HOME=str(voice/'cache/huggingface'),TORCH_HOME=str(voice/'cache/torch'),NUMBA_CACHE_DIR=str(voice/'cache/numba'),MPLCONFIGDIR=str(voice/'cache/matplotlib'),OMP_NUM_THREADS='4',MKL_NUM_THREADS='4',OPENBLAS_NUM_THREADS='4',TMPDIR=str(scratch))
        self.scratch=scratch;self.p=subprocess.Popen([str(voice/'gpt-env/bin/python'),str(helper),'--root',str(scratch),'--epoch','4'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True,encoding='utf-8',env=env)
        self.q=queue.Queue(); self.reader=threading.Thread(target=lambda:[self.q.put(json.loads(x)) for x in self.p.stdout],daemon=True);self.reader.start()
        t=time.monotonic();msg=self.q.get(timeout=100);assert msg['event']=='ready',msg;self.boot_ms=(time.monotonic()-t)*1000
    def render(self,text):
        ident=str(uuid.uuid4());name=f'VirtualChat 伙伴-e4-{ident}.wav';f=self.scratch/'outputs'/name
        t=time.monotonic();self.p.stdin.write(json.dumps({'event':'render','id':ident,'text':text,'filename':name,'fast':True},ensure_ascii=False)+'\n');self.p.stdin.flush()
        msg=self.q.get(timeout=90);assert msg['event']=='done' and msg['id']==ident,msg
        elapsed=(time.monotonic()-t)*1000
        with wave.open(str(f),'rb') as w:
            assert w.getnchannels()==1 and w.getframerate()==32000 and w.getnframes()>3200
            duration=w.getnframes()/w.getframerate()
        f.unlink()
        return {'render_ms':round(elapsed,2),'audio_s':round(duration,3)}
    def close(self):
        if self.p.poll() is None:
            self.p.stdin.write('{"event":"close"}\n');self.p.stdin.flush()
            try:self.p.wait(timeout=8)
            except subprocess.TimeoutExpired:self.p.terminate();self.p.wait(timeout=5)
def monitor(pids,stop,rows):
    while not stop.is_set():
        xs={name:sample(pid) for name,pid in pids.items()}
        rows.append((time.monotonic(),{k:v for k,v in xs.items() if v}))
        stop.wait(.05)
def summary(rows):
    if not rows:return {}
    return {'sample_count':len(rows),'peak_sum_RSS_MiB':round(max(sum(x['rss'] for x in s.values()) for _,s in rows)/1048576,1),'peak_sum_threads':max(sum(x['threads'] for x in s.values()) for _,s in rows),'max_running_threads':max(sum(x['running'] for x in s.values()) for _,s in rows),'pageins_delta':sum(max(0,rows[-1][1].get(k,{}).get('pageins',0)-v['pageins']) for k,v in rows[0][1].items())}
with tempfile.TemporaryDirectory(prefix='virtualchat-duplex-pressure-') as tmp:
    d=pathlib.Path(tmp);before=vm_stats();tts=Voice(d/'tts')
    try:
        report({'tts_warm_ms':round(tts.boot_ms,1),'scope':'synthetic ASR real-time feed + actual silent local e4 synthesis; no hardware playback'})
        for mode,sv,phrase in [('zh','Tingting','你好，请帮我打开语音通话。'),('bilingual','Samantha','Hello, please open the voice call.')]:
            a=d/(mode+'.aiff');w=d/(mode+'.wav')
            subprocess.run(['/usr/bin/say','-v',sv,'-o',str(a),phrase],check=True,stdout=subprocess.DEVNULL)
            subprocess.run(['/usr/bin/afconvert','-f','WAVE','-d','LEI16@16000','-c','1',str(a),str(w)],check=True)
            with wave.open(str(w),'rb') as f:
                assert (f.getframerate(),f.getnchannels(),f.getsampwidth())==(16000,1,2)
                pcm=[x/32768 for x in array.array('h',f.readframes(f.getnframes()))]
            pcm=[0.0]*8000+pcm+[0.0]*8000
            full=Worker(mode);front=None
            try:
                base=full.replay(1,pcm)
                report({'mode':mode,'case':'warm-full-baseline','asr':base})
                front=Worker(mode,True)
                for i in range(2):
                    stop=threading.Event();rows=[]
                    monitor_thread=threading.Thread(target=monitor,args=({'front':front.p.pid,'full':full.p.pid,'tts':tts.p.pid},stop,rows),daemon=True);monitor_thread.start()
                    with concurrent.futures.ThreadPoolExecutor(max_workers=1) as lane:
                        # Real synthesis competes with front-stage PCM deadlines.
                        early=lane.submit(tts.render,f'第{i+1}次并发检查，现在我会继续说完这句话，然后等待另一位讲话结束。')
                        front_result=front.realtime(10+i*10,pcm);first=early.result(timeout=90)
                        # An in-flight speculative TTS render competes with full
                        # replay at the exact hand-off. Front has emitted final,
                        # so no second ASR decoder is processing PCM.
                        late=lane.submit(tts.render,f'第{i+1}次完整识别交接，请保持流畅输出并等待下一句回复。')
                        time.sleep(.025)
                        final=full.replay(11+i*10,pcm);tts_overlap=not late.done();second=late.result(timeout=90)
                    stop.set();monitor_thread.join(timeout=1)
                    same=norm(final['text'])==norm(base['text'])
                    report({'mode':mode,'round':i+1,'case':'dual-under-native-TTS-pressure','front':front_result,'full':final,'full_matches_warm_baseline':same,'early_TTS':first,'handoff_TTS':second,'TTS_running_at_full_finish':tts_overlap,**summary(rows)})
                    assert same and norm(front_result['text']), (base,front_result,final)
            finally:
                if front:front.close()
                full.close()
    finally:tts.close()
    after=vm_stats()
    report({'system_pageouts_delta':after.get('Pageouts',0)-before.get('Pageouts',0),'system_swapouts_delta':after.get('Swapouts',0)-before.get('Swapouts',0),'note':'system-wide counters, cannot attribute to only this app'})
print('PASS native complete recognition under concurrent TTS, no duplicate ASR decoding, no user microphone/API')

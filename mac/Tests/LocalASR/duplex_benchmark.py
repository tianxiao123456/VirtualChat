#!/usr/bin/env python3
"""Two independently warmed native ASR workers, exact sequential hand-off.
Synthetic system TTS only; no microphone, user files, network or API."""
import array,json,os,pathlib,queue,struct,subprocess,sys,tempfile,threading,time,wave
root=pathlib.Path(sys.argv[1] if len(sys.argv)>1 else 'Resources/local-asr/runtime').resolve()
def cpu_seconds(raw):return sum(float(x)*60**i for i,x in enumerate(reversed(raw.split(':'))))
def proc(p):
    vals=subprocess.check_output(['/bin/ps','-o','rss=,time=,nice=','-p',str(p.pid)],text=True).split()
    threads=subprocess.check_output(['/bin/ps','-M','-p',str(p.pid)],text=True).splitlines()
    # BSD ps -M enumerates actual Mach threads, not just requested ORT compute threads.
    return {'rss_MiB':round(int(vals[0])/1024,2),'cpu_s':cpu_seconds(vals[1]),'nice':int(vals[2]),'os_thread_rows':max(0,len(threads)-1)}
class Worker:
    def __init__(self,mode,front=False):
        cmd=[str(root/'virtualchat-asr'),str(root/'model.int8.onnx'),str(root/'tokens.txt')]
        if mode=='bilingual':cmd.append(mode)
        if front:cmd.append('front')
        self.p=subprocess.Popen(cmd,stdin=subprocess.PIPE,stdout=subprocess.PIPE)
        self.q=queue.Queue();self.started=time.monotonic();self.read_thread=threading.Thread(target=self.read,daemon=True);self.read_thread.start()
        marker=('front-'+mode) if front else ('bilingual' if mode=='bilingual' else '')
        boot,ev=self.receive('boot',0);assert ev['text']==marker,(marker,ev)
        self.boot=boot-self.started
    def read(self):
        for line in self.p.stdout:self.q.put((time.monotonic(),json.loads(line)))
    def receive(self,kind,id):
        while True:
            t,e=self.q.get(timeout=15)
            if e['id']!=id:continue
            if e['event']=='error':raise RuntimeError(e)
            if e['event']==kind:return t,e
    def send(self,op,id,pcm=()):
        self.p.stdin.write(struct.pack('<III',op,id,len(pcm))+struct.pack('<%df'%len(pcm),*pcm));self.p.stdin.flush()
    def feed(self,op,id,pcm):
        for off in range(0,len(pcm),1600):self.send(op,id,pcm[off:off+1600])
    def decode(self,id,pcm):
        begin=time.monotonic();self.send(1,id);ready,_=self.receive('ready',id)
        self.feed(2,id,pcm);fed=time.monotonic();self.send(3,id)
        done,end=self.receive('final',id)
        return {'text':end['text'],'warm_ready_ms':round((ready-begin)*1000,3),'fed_final_ms':round((done-fed)*1000,3),'rtf':round((done-ready)/(len(pcm)/16000),4)}
    def close(self):
        if self.p.returncode is not None:return 0
        self.p.stdin.close()
        _,status,res=os.wait4(self.p.pid,0);self.p.returncode=os.waitstatus_to_exitcode(status)
        assert self.p.returncode==0,self.p.returncode
        return round(res.ru_maxrss/2**20,2)
def normalize(txt):return ''.join(c for c in txt.lower() if c.isalnum())
def report(obj):print(json.dumps(obj,ensure_ascii=False),flush=True)
with tempfile.TemporaryDirectory(prefix='vc-duplex-native-') as tmp:
    d=pathlib.Path(tmp);fixtures={}
    for mode,voice,phrase in [('zh','Tingting','你好请帮我打开语音通话'),('bilingual','Samantha','Hello, please open the voice call.')]:
        a=d/f'{mode}.aiff';w=d/f'{mode}.wav'
        subprocess.run(['/usr/bin/say','-v',voice,'-o',str(a),phrase],check=True,stdout=subprocess.DEVNULL)
        subprocess.run(['/usr/bin/afconvert','-f','WAVE','-d','LEI16@16000','-c','1',str(a),str(w)],check=True)
        with wave.open(str(w),'rb') as f:
            assert (f.getnchannels(),f.getframerate(),f.getsampwidth())==(1,16000,2)
            pcm=[x/32768 for x in array.array('h',f.readframes(f.getnframes()))]
        fixtures[mode]=phrase,pcm
    for mode,(expected,pcm) in fixtures.items():
        rounds=2
        # Full-only warm comparison.
        one=Worker(mode)
        try:
            single_boot=proc(one.p);an=proc(one.p);time.sleep(1.0);bn=proc(one.p)
            outputs=[one.decode(i,pcm) for i in range(1,rounds+1)]
            assert all(normalize(x['text'])==normalize(expected) for x in outputs),outputs
            report({'mode':mode,'phase':'single-full','boot_s':round(one.boot,3),'boot':single_boot,'idle_cpu_delta_s':round(bn['cpu_s']-an['cpu_s'],3),'after':proc(one.p),'decode':outputs})
        finally:single_peak=one.close()
        full=Worker(mode);front=Worker(mode,True)
        try:
            full_idle=proc(full.p);front_idle=proc(front.p);time.sleep(1.0)
            before=proc(full.p);front_before=proc(front.p)
            assert front_before['nice']>=full_idle['nice']+5
            report({'mode':mode,'phase':'dual-warm-idle','full_boot_s':round(full.boot,3),'front_boot_s':round(front.boot,3),'full':before,'front':front_before,'sum_rss_MiB':round(before['rss_MiB']+front_before['rss_MiB'],2),'idle_cpu_full_delta':round(before['cpu_s']-full_idle['cpu_s'],3),'idle_cpu_front_delta':round(front_before['cpu_s']-front_idle['cpu_s'],3)})
            # Silence VAD while full has no active stream and no feeds.
            front.send(5,10);front.receive('ready',10)
            front.feed(6,10,[0.0]*4096);_,ack=front.receive('ack',10);assert ack['text']=='4096'
            front.feed(6,10,[0.0]*16000*10)
            front.send(8,10);front.receive('cancelled',10)
            av=proc(front.p);fv=proc(full.p)
            report({'mode':mode,'phase':'front-VAD-only','10s_silence_cpu_delta':round(av['cpu_s']-front_before['cpu_s'],3),'full_idle_cpu_delta':round(fv['cpu_s']-before['cpu_s'],3),'full':fv,'front':av})
            # Valid completed sentence at front, followed by complete final
            # decode using the exact saved PCM once. No two decoding phases overlap.
            for n in range(rounds):
                f0=proc(full.p);p0=proc(front.p)
                draft=front.decode(20+n*10,pcm)
                f1=proc(full.p);p1=proc(front.p)
                assert normalize(draft['text']),draft
                result=full.decode(21+n*10,pcm)
                f2=proc(full.p);p2=proc(front.p)
                assert normalize(result['text'])==normalize(expected),result
                assert f1['cpu_s']-f0['cpu_s']<.1,'full inferred while front active'
                assert p2['cpu_s']-p1['cpu_s']<.1,'front inferred while full active'
                report({'mode':mode,'phase':'full-sentence-handoff','draft':draft,'final':result,'full_idle_cpu_delta':round(f1['cpu_s']-f0['cpu_s'],3),'front_idle_cpu_delta':round(p2['cpu_s']-p1['cpu_s'],3),'active_cpu_front_s':round(p1['cpu_s']-p0['cpu_s'],3),'active_cpu_full_s':round(f2['cpu_s']-f1['cpu_s'],3),'full_rss':f2['rss_MiB'],'front_rss':p2['rss_MiB']})
            # Cancel in-progress preview and wait for ordered ACK *before*
            # starting full stream, replay retained prefix then remainder.
            front.send(1,60);front.receive('ready',60)
            split=4096;front.feed(2,60,pcm[:split]);_,a=front.receive('ack',60);assert a['text']=='4096',a
            t=time.monotonic();front.send(8,60);c,_=front.receive('cancelled',60)
            full.send(1,61);r,_=full.receive('ready',61)
            full.feed(2,61,pcm[:split]);_,a=full.receive('ack',61);assert a['text']=='4096',a
            full.feed(2,61,pcm[split:]);fed=time.monotonic();full.send(3,61);done,e=full.receive('final',61)
            assert normalize(e['text'])==normalize(expected),e
            # Old queued partial must never escape into the next stream.
            front.send(1,62);front.receive('ready',62);front.feed(2,62,[0.0]*4096)
            _,a=front.receive('ack',62);assert a['text']=='4096'
            front.send(3,62);_,empty=front.receive('final',62);assert empty['text']==''
            report({'mode':mode,'phase':'ordered-cancel-replay','cancel_ack_ms':round((c-t)*1000,3),'cancel_to_full_ready_ms':round((r-c)*1000,3),'final_ms':round((done-fed)*1000,3),'text':e['text'],'ACK':'4096 exact after zero prefix, no stale fragment','front_empty':True})
        finally:
            front_peak=front.close();full_peak=full.close()
            report({'mode':mode,'single_peak_MiB':single_peak,'dual_front_peak_MiB':front_peak,'dual_full_peak_MiB':full_peak,'sum_individual_peaks_MiB':round(front_peak+full_peak,2)})
print('PASS both languages: two warm workers; serial final inference; VAD and op8 sample accounting; preserved transcript and zero stale text')

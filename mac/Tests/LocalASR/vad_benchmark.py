#!/usr/bin/env python3
"""Native VAD/ASR modes: silence, synthetic voice, mode handoff, resource use.
No actual microphone, network requests, or personal data."""
import array,json,pathlib,queue,struct,subprocess,threading,time,wave,sys,math,random
root=pathlib.Path(sys.argv[1]).resolve()
fixture=pathlib.Path(sys.argv[2]).resolve()
with wave.open(str(fixture),'rb') as f:
    assert (f.getnchannels(),f.getframerate(),f.getsampwidth())==(1,16000,2)
    pcm=[x/32768 for x in array.array('h',f.readframes(f.getnframes()))]
worker=subprocess.Popen([root/'virtualchat-asr',root/'model.int8.onnx',root/'tokens.txt'],stdin=subprocess.PIPE,stdout=subprocess.PIPE)
q=queue.Queue()
def read():
    for line in worker.stdout:q.put(json.loads(line))
threading.Thread(target=read,daemon=True).start()
def recv(kind,id):
    out=[]
    while True:
        itm=q.get(timeout=12)
        if itm['id']!=id:continue
        if itm['event']=='error':raise RuntimeError(itm)
        out.append(itm)
        if itm['event']==kind:return out
def send(op,id,samples=()):
    worker.stdin.write(struct.pack('<III',op,id,len(samples))+struct.pack('<%df'%len(samples),*samples));worker.stdin.flush()
def resources():
    vals=subprocess.check_output(['/bin/ps','-o','rss=,time=','-p',str(worker.pid)],text=True).split()
    try:
        rss,cpu,threads=vals
    except ValueError:
        rss,cpu,*_=vals;threads='unknown'
    p=cpu.split(':');seconds=sum(float(v)*60**i for i,v in enumerate(reversed(p)))
    return int(rss),seconds,threads
def phase(op,id,samples):
    send(op,id)
    recv('ready',id)
    rss0,cpu0,th0=resources();beg=time.monotonic()
    chunk=2048 if op==5 else 4096
    for k in range(0,len(samples),chunk):send(6 if op==5 else 2,id,samples[k:k+chunk])
    send(7 if op==5 else 3,id)
    out=recv('final',id)
    elapsed=time.monotonic()-beg
    rss1,cpu1,th1=resources()
    print(f'mode={op} input={len(samples)/16000:.2f}s wall={elapsed:.3f}s cpu={cpu1-cpu0:.3f}s rss_before={rss0}KiB rss_after={rss1}KiB threads={th1}',flush=True)
    return out
try:
    recv('boot',0)
    print('boot resources',resources(),flush=True)
    rng=random.Random(17)
    silence=[0.0]*(16000*30)
    noise=[rng.uniform(-0.005,0.005) for _ in range(16000*3)]
    events=phase(5,1,silence)
    frames=[x['text'] for x in events if x['event']=='vad']
    assert len(frames)==len(silence)//512 and all(x.startswith('0:') for x in frames),str(frames[:20])
    assert [int(x.split(':')[1]) for x in frames]==list(range(512,1+len(frames)*512,512)), 'frame timestamps corrupted'
    assert any(x['event']=='ack' for x in events)
    noise_events=phase(5,2,noise)
    assert all(x['text'].startswith('0:') for x in noise_events if x['event']=='vad'),'noise was our speech'
    actual=phase(5,3,[0.0]*16000+pcm+[0.0]*16000)
    framed=[x['text'] for x in actual if x['event']=='vad']
    voiced=[int(x.split(':')[1]) for x in framed if x.startswith('1:')]
    assert voiced and len(voiced)>10, 'voice not detected'
    assert all(x.startswith('0:') for x in framed[-10:]),'failed to return to silence'
    print(f'first speech event={voiced[0]/16000:.3f}s (1s leading silence); voiced frames={len(voiced)}',flush=True)
    # Real recognition sees original untruncated PCM after VAD mode.
    speech=phase(1,4,pcm)
    assert speech[-1]['text'].find('语音通话')>=0,speech[-1]
    # No stale VAD state after previously detected speech, and full-ASR work
    # comparison for 30 seconds of silence (no network or microphone).
    phase(1,5,silence)
    reset=phase(5,6,[0.0]*16000)
    assert all(x['text'].startswith('0:') for x in reset if x['event']=='vad')
    print('PASS VAD silence/noise/voiced frames, sequential timestamps, ACKs, ASR handoff and reset',flush=True)
finally:
    worker.stdin.close();worker.wait(timeout=10)

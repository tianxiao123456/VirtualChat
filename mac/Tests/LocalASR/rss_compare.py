#!/usr/bin/env python3
"""Compare resident process RSS and max RSS using same synthetic input."""
import sys,pathlib,subprocess,queue,threading,json,struct,os,wave,array
r=pathlib.Path(sys.argv[1]).resolve()
with wave.open(sys.argv[2],'rb') as f:
    assert (f.getnchannels(),f.getframerate(),f.getsampwidth())==(1,16000,2)
    pcm=[x/32768 for x in array.array('h',f.readframes(f.getnframes()))]
p=subprocess.Popen([r/'virtualchat-asr',r/'model.int8.onnx',r/'tokens.txt'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
q=queue.Queue()
def reader():
    for s in p.stdout:q.put(json.loads(s))
threading.Thread(target=reader,daemon=True).start()
def wait(kind,i):
    while True:
        x=q.get(timeout=10)
        if x['id']==i and x['event']==kind:return x
def send(op,i,s=()):
    p.stdin.write(struct.pack('<III',op,i,len(s))+struct.pack('<%df'%len(s),*s));p.stdin.flush()
def rss():return int(subprocess.check_output(['/bin/ps','-o','rss=','-p',str(p.pid)],text=True).strip())*1024
def feed(begin,chunk,end,i,s):
    send(begin,i);wait('ready',i)
    for o in range(0,len(s),4096):send(chunk,i,s[o:o+4096])
    send(end,i);return wait('final',i)
try:
    wait('boot',0);boot=rss()
    if (r/'silero_vad.int8.onnx').exists():
        feed(5,6,7,1,[0.0]*16000*30)
        feed(5,6,7,2,pcm)
    for i in range(3,13):
        x=feed(1,2,3,i,pcm)
        assert '语音通话' in x['text'],x
    feed(1,2,3,13,[0.0]*16000*30)
    steady=rss();p.stdin.close()
    _,status,usage=os.wait4(p.pid,0);p.returncode=os.waitstatus_to_exitcode(status)
    assert p.returncode==0
    print(json.dumps(dict(runtime=r.name,vad=(r/'silero_vad.int8.onnx').exists(),boot_RSS_MiB=round(boot/2**20,2),steady_RSS_MiB=round(steady/2**20,2),peak_RSS_MiB=round(usage.ru_maxrss/2**20,2),cpu_s=round(usage.ru_utime+usage.ru_stime,2))))
finally:
    if p.returncode is None:
        p.kill();p.wait()

#!/usr/bin/env python3
"""Synthetic Mandarin benchmark, no microphone and no API. Run on Mac."""
import json, pathlib, subprocess, struct, time, tempfile, wave, array, unicodedata, threading, queue, sys
root=pathlib.Path(sys.argv[1] if len(sys.argv)>1 else "Resources/local-asr/runtime").resolve()
phrases=["你好请帮我打开语音通话","今天下午天气很好我们出去散步","工作模式可以使用本地文件","我们来测试一下语音识别的速度","杭州西湖今天有点冷"]
def normalize(s):
    return "".join(x.casefold() for x in s if x.isalnum())
def edits(a,b):
    d=list(range(len(b)+1))
    for i,x in enumerate(a,1):
        n=[i]
        for j,y in enumerate(b,1):n.append(min(n[-1]+1,d[j]+1,d[j-1]+(x!=y)))
        d=n
    return d[-1]
with tempfile.TemporaryDirectory(prefix="virtualchat-asr-test-") as d:
    fixtures=[]
    for i,p in enumerate(phrases):
        a=pathlib.Path(d)/f"{i}.aiff";w=pathlib.Path(d)/f"{i}.wav"
        subprocess.run(["/usr/bin/say","-v","Tingting","-o",str(a),p],check=True,stdout=subprocess.DEVNULL)
        subprocess.run(["/usr/bin/afconvert","-f","WAVE","-d","LEI16@16000","-c","1",str(a),str(w)],check=True)
        with wave.open(str(w),"rb") as wav:
            assert (wav.getnchannels(),wav.getframerate(),wav.getsampwidth())==(1,16000,2)
            pcm=array.array("h",wav.readframes(wav.getnframes()))
        fixtures.append((p,[v/32768 for v in pcm]))
    then=time.monotonic()
    worker=subprocess.Popen([str(root/"virtualchat-asr"),str(root/"model.int8.onnx"),str(root/"tokens.txt")],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
    q=queue.Queue()
    def read():
        for line in worker.stdout:q.put((time.monotonic(),json.loads(line)))
    threading.Thread(target=read,daemon=True).start()
    def await_event(kind,id,timeout=8):
        first=None
        while True:
            t,item=q.get(timeout=timeout)
            if item["id"]!=id:continue
            if item["event"]=="error":raise RuntimeError(item)
            if item["event"]=="partial" and first is None and item["text"]:first=t
            if item["event"]==kind:return t,item,first
    def send(op,id,samples=()):
        worker.stdin.write(struct.pack("<III",op,id,len(samples)))
        if samples:worker.stdin.write(struct.pack("<%df"%len(samples),*samples))
        worker.stdin.flush()
    try:
        boot=await_event("boot",0)[0]-then
        print(f"boot_seconds={boot:.3f}",flush=True)
        err=chars=0;ratios=[]
        for i,(expected,samples) in enumerate(fixtures,1):
            start=time.monotonic();send(1,i);t=await_event("ready",i)[0]
            for off in range(0,len(samples),1600):send(2,i,samples[off:off+1600])
            fed=time.monotonic();send(3,i);final,item,first=await_event("final",i)
            expected=normalize(expected);actual=normalize(item["text"])
            err+=edits(expected,actual);chars+=len(expected)
            ratio=(final-t)/(len(samples)/16000);ratios.append(ratio)
            print(json.dumps({"expected":expected,"actual":actual,"duration_s":round(len(samples)/16000,3),"start_ms":round((t-start)*1000,2),"compute_s":round(final-t,3),"first_partial_ms":round((first-t)*1000,2) if first else None,"last_feed_to_final_ms":round((final-fed)*1000,2),"rtf":round(ratio,3)},ensure_ascii=False),flush=True)
        print(f"synthetic_CER={err}/{chars}={err/chars:.4f} mean_RTF={sum(ratios)/len(ratios):.4f}",flush=True)
        assert err/chars < .25
        # Exercise empty recognition reset after real data; no stale transcript.
        send(1,99);await_event("ready",99);send(2,99,[0.0]*3200);send(3,99)
        assert await_event("final",99)[1]["text"]==""
        print("PASS resident repeated sessions and empty reset")
    finally:
        worker.stdin.close()
        worker.wait(timeout=8)

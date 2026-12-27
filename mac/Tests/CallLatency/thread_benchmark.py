"""Sequential native-Mac offline benchmark. Authorized existing voicebank,
synthetic text, unique hidden WAVs, no personal audio/API/network.
Compare same synthesis settings/seed, reject changes in PCM."""
import hashlib,json,os,pathlib,statistics,subprocess,tempfile,time,uuid,wave,sys
root=pathlib.Path.home()/"VirtualChatVoice"
helper=pathlib.Path(__file__).resolve().parents[2]/"Resources/voice-setup/call_voice_worker.py"
texts=["可以，没问题。","今天过得怎么样？","现在就开始。","好的，马上处理。","让我想一下。","这件事我明白了。"]
counts=[int(x) for x in sys.argv[1:]] or [4,6,8]
results={}
for count in counts:
    with tempfile.TemporaryDirectory(prefix="vc-thread-bench-") as scratch:
        env={"HOME":str(pathlib.Path.home()),"PATH":"/opt/homebrew/bin:/usr/bin:/bin",
             "LANG":"en_US.UTF-8","PYTHONUTF8":"1","PYTHONIOENCODING":"utf-8",
             "HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1","VIRTUALCHAT_LOW_LATENCY":"1",
             "NLTK_DATA":str(root/"gpt-env/nltk_data"),"TMPDIR":scratch,
             "OMP_NUM_THREADS":str(count),"MKL_NUM_THREADS":str(count),"OPENBLAS_NUM_THREADS":str(count),
             "HF_HOME":str(root/"cache/huggingface"),"TORCH_HOME":str(root/"cache/torch"),
             "NUMBA_CACHE_DIR":str(root/"cache/numba"),"MPLCONFIGDIR":str(root/"cache/matplotlib")}
        start=time.monotonic()
        p=subprocess.Popen([str(root/"gpt-env/bin/python"),str(helper),"--root",str(root),"--epoch","4"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True,env=env)
        files=[]
        try:
            ready=json.loads(p.stdout.readline());assert ready["event"]=="ready",ready
            print("threads",count,"warmup",round(time.monotonic()-start,3),flush=True)
            cases=[]
            for txt in texts:
                i=str(uuid.uuid4());filename=".virtualchat-duplex-"+i+".wav";out=root/"outputs"/filename;files.append(out)
                assert not out.exists()
                start=time.monotonic();p.stdin.write(json.dumps(dict(event="render",id=i,text=txt,filename=filename,fast=True),ensure_ascii=False)+"\n");p.stdin.flush()
                msg=json.loads(p.stdout.readline());elapsed=time.monotonic()-start;assert msg["event"]=="done" and msg["id"]==i,msg
                with wave.open(str(out),"rb") as wav:
                    assert wav.getframerate()==32000 and wav.getnchannels()==1
                    cases.append(dict(seconds=elapsed,frames=wav.getnframes(),hash=hashlib.sha256(wav.readframes(wav.getnframes())).hexdigest()))
                out.unlink()
            results[count]=cases
            print("RESULT",count,"median",statistics.median(x["seconds"] for x in cases),"max",max(x["seconds"] for x in cases),"exact_pcm",all(x["hash"]==y["hash"] for x,y in zip(cases,results[counts[0]])),flush=True)
        finally:
            if p.poll() is None:
                try:p.stdin.write('{"event":"close"}\n');p.stdin.flush();p.wait(timeout=5)
                except Exception:p.kill();p.wait()
            for file in files:file.unlink(missing_ok=True)
print(json.dumps(results,indent=2),flush=True)

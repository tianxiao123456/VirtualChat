"""Cold-vs-prewarmed test with the same installed weights and inference params.
Never writes or modifies the installed CLI/config. Uses synthetic text only.
"""
import json, os, subprocess, time, uuid, pathlib, tempfile, wave, hashlib, struct, shutil
root=pathlib.Path.home()/"VirtualChatVoice"
python=root/"gpt-env/bin/python"
helper=pathlib.Path(__file__).resolve().parents[2]/"Resources/voice-setup/call_voice_worker.py"
env=dict(os.environ, PYTHONUTF8="1",PYTHONIOENCODING="utf-8",HF_HUB_OFFLINE="1",TRANSFORMERS_OFFLINE="1",
    HF_HOME=str(root/"cache/huggingface"),TORCH_HOME=str(root/"cache/torch"),NUMBA_CACHE_DIR=str(root/"cache/numba"),
    MPLCONFIGDIR=str(root/"cache/matplotlib"),OMP_NUM_THREADS="4",MKL_NUM_THREADS="4",OPENBLAS_NUM_THREADS="4")
text="你好，今天也要开心。"
with tempfile.TemporaryDirectory(prefix="call-voice-benchmark-") as tmp:
    scratch=pathlib.Path(tmp)
    # Compare isolated cold initialization, without doing the warmup utterance.
    cold=scratch/"cold.py"
    companion=helper.with_name("cooperative_cancel.py")
    if companion.exists():shutil.copy2(companion,scratch/companion.name)
    source=helper.read_text(encoding="utf-8")
    assert source.count('generate("你好。")')==1
    cold.write_text(source.replace('generate("你好。")','pass'),encoding="utf-8")
    env["TMPDIR"]=tmp
    for epoch in (4,6):
        expected=None
        for mode,script,count in (("cold",cold,1),("warm",helper,2)):
            start=time.monotonic()
            p=subprocess.Popen([str(python),str(script),"--root",str(root),"--epoch",str(epoch)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True,encoding="utf8",env=env)
            files=[]
            try:
                ready=json.loads(p.stdout.readline())
                assert ready["event"]=="ready",ready
                print(f"epoch {epoch} {mode} startup {time.monotonic()-start:.3f}s",flush=True)
                for i in range(count):
                    identifier=str(uuid.uuid4())
                    name=f"VirtualChat 伙伴-e{epoch}-{identifier}.wav"
                    out=root/"outputs"/name
                    files.append(out)
                    before=time.monotonic()
                    p.stdin.write(json.dumps({"event":"render","id":identifier,"text":text,"filename":name},ensure_ascii=False)+"\n");p.stdin.flush()
                    msg=json.loads(p.stdout.readline());assert msg["event"]=="done",msg
                    elapsed=time.monotonic()-before
                    with wave.open(str(out),"rb") as w:
                        assert w.getnchannels()==1 and w.getframerate()==32000 and w.getnframes()>3200 and w.getsampwidth()==2
                        frames=w.readframes(w.getnframes());duration=w.getnframes()/w.getframerate()
                        peak=max(abs(v[0]) for v in struct.iter_unpack("<h",frames))
                        assert peak>10
                    digest=hashlib.sha256(frames).hexdigest()
                    if expected is None:expected=digest
                    print(f"epoch {epoch} {mode} turn {i+1}: request {elapsed:.3f}s, total {time.monotonic()-start:.3f}s, audio {duration:.3f}s, peak {peak}, PCM identical to cold: {digest==expected}",flush=True)
                p.stdin.write('{"event":"close"}\n');p.stdin.flush();assert p.wait(timeout=10)==0
            finally:
                if p.poll() is None:p.terminate();p.wait()
                for f in files:
                    if f.exists():f.unlink()

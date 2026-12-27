"""Opt-in actual e4/e6/custom regression (synthetic inputs, no API/microphone).
Run with the installed GPT environment. One model subprocess at a time.
"""
import hashlib
import json
import os
import pathlib
import subprocess
import tempfile
import time
import uuid
import wave

ROOT=pathlib.Path.home()/"VirtualChatVoice"
STAGE=pathlib.Path(__file__).resolve().parents[2]
BASE=ROOT/"companion-app/build/release/VirtualChat_2.6.7-before-stutter-fix/Source/Resources/voice-setup/call_voice_worker.py"
PATCH=STAGE/"Resources/voice-setup/call_voice_worker.py"
OUT=ROOT/"outputs"
CASES=[("你好 AI。",True),("我明白了。",False),
       ("今天天气不错，我们去散散步吧。走累了就找个安静的地方坐下来休息一会儿。",True)]
ENV=dict(os.environ, OMP_NUM_THREADS="4", MKL_NUM_THREADS="4", OPENBLAS_NUM_THREADS="4",
         VIRTUALCHAT_LOW_LATENCY="1", NLTK_DATA=str(ROOT/"gpt-env/nltk_data"),
         HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", PYTHONUTF8="1",
         PYTHONIOENCODING="utf-8")

def digest(path):
    with wave.open(str(path),"rb") as w:
        assert w.getframerate()==32000 and w.getnchannels()==1 and w.getsampwidth()==2
        return hashlib.sha256(w.readframes(w.getnframes())).hexdigest()

class Worker:
    def __init__(self, script, epoch, custom=False):
        self.scratch=tempfile.TemporaryDirectory(prefix="cancel-regression-")
        self.files=[]
        args=[str(ROOT/"gpt-env/bin/python"),str(script),"--root",str(ROOT),"--epoch",str(epoch)]
        if custom:
            gpt=ROOT/"GPT-SoVITS"
            ref="virtualchat_0012.wav"
            profile=dict(gptPath=str(gpt/f"GPT_weights_v2/virtualchat-e{epoch}.ckpt"),
                         sovitsPath=str(next((gpt/"SoVITS_weights_v2").glob(f"virtualchat_e{epoch}_s*.pth"))),
                         referencePath=str(gpt/"references"/ref),
                         transcript=json.loads((gpt/"references/references.json").read_text())[ref],
                         language="zh")
            file=pathlib.Path(self.scratch.name)/"profile.json"
            file.write_text(json.dumps(profile));file.chmod(0o600)
            args += ["--profile",str(file)]
        self.p=subprocess.Popen(args,env={**ENV,"TMPDIR":self.scratch.name},stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
        self.ready=self.read()
        assert self.ready["event"]=="ready",self.ready
    def send(self, obj):
        self.p.stdin.write(json.dumps(obj)+"\n");self.p.stdin.flush()
    def read(self):
        line=self.p.stdout.readline()
        assert line,("worker exited",self.p.poll())
        return json.loads(line)
    def render(self, text, fast, cancel_after=None):
        i=str(uuid.uuid4());out=OUT/f".virtualchat-duplex-{i}.wav";self.files.append(out)
        started=time.monotonic()
        self.send(dict(event="render",id=i,text=text,filename=out.name,fast=fast))
        if cancel_after is not None:
            time.sleep(cancel_after)
            self.send(dict(event="cancel",id=i))
            cancelled_at=time.monotonic()
        result=self.read();elapsed=time.monotonic()-started
        assert result.get("id")==i,result
        if cancel_after is not None:
            assert result["event"]=="cancelled",result
            assert not out.exists()
            return i,elapsed,time.monotonic()-cancelled_at
        assert result["event"]=="done",result
        h=digest(out);out.unlink()
        return i,elapsed,h
    def close(self):
        try:
            if self.p.poll() is None:
                self.send(dict(event="close"))
                self.p.wait(timeout=10)
        finally:
            if self.p.poll() is None:self.p.kill();self.p.wait()
            for f in self.files:f.unlink(missing_ok=True)
            self.scratch.cleanup()

def run(epoch, custom=False):
    label="custom" if custom else f"e{epoch}"
    p=Worker(BASE,epoch,custom)
    try:
        baseline=[]
        full_time=None
        for index,(text,fast) in enumerate(CASES):
            _,elapsed,h=p.render(text,fast)
            print(label,"baseline",index,round(elapsed,3),h,flush=True)
            baseline.append(h)
            if index==2:full_time=elapsed
    finally:p.close()
    p=Worker(PATCH,epoch,custom)
    try:
        assert p.ready.get("cancelMode")=="cooperative",p.ready
        pid=p.p.pid
        for index,(text,fast) in enumerate(CASES):
            if index==2:
                # First long result must be generated only after cancellation.
                for attempt in range(2):
                    # test both parallel and naive semantic routes
                    stale,elapsed,tail=p.render(text,attempt==0,cancel_after=0.4)
                    assert p.p.poll() is None and p.p.pid==pid
                    assert tail<full_time*0.75,(tail,full_time)
                    # stale cancel must not poison next request.
                    p.send(dict(event="cancel",id=stale))
                    print(label,"cancel",attempt,"total",round(elapsed,3),"ack",round(tail,3),"same_pid",True,flush=True)
            i,elapsed,h=p.render(text,fast)
            assert h==baseline[index],(label,index,h,baseline[index])
            # Terminal done won; subsequent cancel ignored.
            p.send(dict(event="cancel",id=i))
            print(label,"patched",index,round(elapsed,3),"pcm_equal",True,flush=True)
        assert p.p.poll() is None and p.p.pid==pid
    finally:p.close()

if __name__=="__main__":
    run(4);run(6);run(4,True)

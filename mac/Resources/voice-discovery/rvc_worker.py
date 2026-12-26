"""Prewarmed, offline RVC worker for one selected, safely loaded checkpoint."""
import os,sys,json,argparse,subprocess,tempfile,re
from pathlib import Path
_protocol=os.fdopen(os.dup(sys.stdout.fileno()),"w",encoding="utf-8",buffering=1)
with open(os.devnull,"w") as sink:
    os.dup2(sink.fileno(),sys.stdout.fileno());os.dup2(sink.fileno(),sys.stderr.fileno())
def send(event,**values):
    print(json.dumps(dict(event=event,**values)),file=_protocol,flush=True)
def main():
    p=argparse.ArgumentParser()
    p.add_argument("--root",type=Path,required=True);p.add_argument("--profile",type=Path,required=True);p.add_argument("--epoch")
    args=p.parse_args();root=args.root.resolve(strict=True)
    profile=json.loads(args.profile.read_text("utf8"));args.profile.unlink()
    model=Path(profile["rvcPath"]).resolve(strict=True)
    assert model.is_file() and model.suffix.lower()==".pth"
    def audit(event,v):
        if event in ("socket.getaddrinfo","socket.gethostbyname","socket.gethostbyaddr") or (event=="socket.connect" and len(v)>1 and isinstance(v[1],tuple)):raise OSError("offline voice")
    sys.addaudithook(audit);rvc=root/"RVC";os.chdir(rvc);sys.path.insert(0,str(rvc))
    fast=os.environ.get("VIRIDIS_LOW_LATENCY")=="1"
    os.environ["HF_HUB_OFFLINE"]="1";os.environ["TRANSFORMERS_OFFLINE"]="1"
    import torch,numpy as np
    original=torch.load
    assets={p.resolve() for p in [rvc/"assets/rmvpe/rmvpe.pt",rvc/"assets/hubert/hubert_base.pt",rvc/"assets/hubert/hubert_base.pth"] if p.is_file()}
    def safe_load(file,*a,**kw):
        try:path=Path(getattr(file,"name",file)).resolve()
        except (ValueError,TypeError,OSError):path=None
        if path==model or path not in assets:kw["weights_only"]=True
        return original(file,*a,**kw)
    torch.load=safe_load
    os.environ["weight_root"]=str(model.parent)
    from infer.cli import create_config,load_model_metadata,select_speaker,write_audio
    from infer.vc.modules import VC
    speaker_count,speakers=load_model_metadata(model)
    speaker=select_speaker(speaker_count,speakers,None)
    vc=VC(create_config());vc.get_vc(model.name)
    outputs=root/"outputs";outputs.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="virtualchat-rvc-") as d:
        temp=Path(d)
        def generate(text,out,base=None,low_latency=fast):
            if base is not None:
                wav=Path(base).resolve(strict=True)
                if not wav.is_file() or not re.fullmatch(r"virtualchat-native-[0-9A-Fa-f-]{36}\.wav",wav.name):raise ValueError("invalid native input")
            else:
                src=temp/"text.txt";wav=temp/"base.wav"
                for f in [src,wav]:f.unlink(missing_ok=True)
                src.write_text(text,"utf8")
                cmd=["/usr/bin/say","-f",str(src),"-o",str(wav),"--file-format=WAVE","--data-format=LEI16@32000"]
                if low_latency:cmd += ["-r","205"]
                subprocess.run(cmd,check=True,timeout=45)
            methods=["pm","rmvpe"] if low_latency else ["rmvpe"]
            result=None
            for method in methods:
                status,result=vc.vc_single(speaker,str(wav),0,method,"",0,32000,1.0,0.33)
                if result and result[0] is not None and result[1] is not None:break
            if not result or result[0]!=32000 or result[1] is None or len(result[1])<=3200:raise RuntimeError("invalid RVC audio")
            if not np.isfinite(np.asarray(result[1])).all():raise RuntimeError("invalid audio")
            write_audio(out,result[1],result[0],"wav")
        warm=temp/"warm.wav";generate("你好。",warm);warm.unlink()
        from collections import OrderedDict
        cache=OrderedDict()
        send("ready")
        for line in sys.stdin:
            if len(line)>32768:break
            try:
                req=json.loads(line)
                if req.get("event")=="close":break
                identifier=req["id"];text=req["text"].strip();name=req["filename"]
                if not re.fullmatch(r"[0-9A-Fa-f-]{36}",identifier) or not re.fullmatch(r"custom-voice-[0-9A-Fa-f-]{36}\.wav",name) or not text or len(text)>1200 or "\0" in text:raise ValueError()
                out=outputs/name
                low_latency=req.get("fast",fast) is True
                key=(text,low_latency)
                if key in cache:
                    out.write_bytes(cache[key]);cache.move_to_end(key)
                else:
                    generate(text,out,req.get("basePath"),low_latency)
                    if len(text)<=20 and out.stat().st_size<1024*1024:
                        cache[key]=out.read_bytes()
                        if len(cache)>12:cache.popitem(last=False)
                send("done",id=identifier)
            except Exception:send("failed");break
if __name__=="__main__":
    try:main()
    except BaseException:send("failed");sys.exit(1)

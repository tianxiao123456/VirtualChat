"""Validate a user-approved model package. No downloaded code is executed."""
import json, os, re, stat, sys, zipfile, shutil
from pathlib import Path
os.environ["TORCH_FORCE_WEIGHTS_ONLY_LOAD"]="1"
os.environ["HF_HUB_OFFLINE"]="1"
os.environ["TRANSFORMERS_OFFLINE"]="1"
def audit(event, args):
    if event in ("socket.getaddrinfo","socket.gethostbyname","socket.gethostbyaddr") or (event=="socket.connect" and len(args)>1 and isinstance(args[1],tuple)):
        raise OSError("offline validation")
sys.addaudithook(audit)
source=Path(sys.argv[1]).resolve(strict=True)
folder=Path(sys.argv[2]).resolve(strict=True)
runtime=Path(sys.argv[3]).resolve(strict=True)
out=folder/"model"
out.mkdir(mode=0o700)
assert source.parent==folder
LIMIT=512*1024*1024
EXT={".ckpt",".pth",".wav",".txt",".json"}
def unpack():
    if source.suffix.lower()==".pth":
        target=out/"voice.pth";shutil.copyfile(source,target);target.chmod(0o600);return
    if source.suffix.lower()!=".zip":raise ValueError("unsupported archive")
    total=0;used=set()
    with zipfile.ZipFile(source) as z:
        entries=z.infolist()
        if len(entries)>1000:raise ValueError("too many files")
        for item in entries:
            path=Path(item.filename)
            if path.is_absolute() or "\\" in item.filename or ".." in path.parts or any(part.startswith(".") for part in path.parts) or stat.S_ISLNK(item.external_attr>>16):
                raise ValueError("unsafe archive path")
            if item.is_dir():continue
            total+=item.file_size
            if total>1024*1024*1024 or item.file_size>LIMIT:raise ValueError("archive too large")
            if path.suffix.lower() not in EXT:continue
            name=path.name
            if name.lower() in used:raise ValueError("ambiguous files")
            used.add(name.lower())
            dest=out/name
            with z.open(item) as x,dest.open("xb") as y:
                left=item.file_size
                while left:
                    chunk=x.read(min(left,1024*1024))
                    if not chunk:raise ValueError("truncated archive")
                    left-=len(chunk);y.write(chunk)
                if x.read(1):raise ValueError("unexpected size")
            dest.chmod(0o600)
def one(ext):
    files=list(out.glob("*"+ext))
    return files[0] if len(files)==1 else None
def inspect():
    unpack()
    pth=one(".pth");ckpt=one(".ckpt")
    if pth is None:raise ValueError("no unique pth")
    import torch
    if ckpt is None:
        model=torch.load(pth,map_location="cpu",weights_only=True)
        if not isinstance(model,dict):raise ValueError("invalid model")
        config=model.get("config");weight=model.get("weight")
        if not isinstance(config,list) or not isinstance(weight,dict) or not 10<=len(config)<=30 or "emb_g.weight" not in weight:
            raise ValueError("not standard RVC")
        if model.get("version","v1") not in ("v1","v2") or model.get("f0",1) not in (0,1) or config[-1] not in (32000,40000,48000):raise ValueError("unsupported RVC")
        if not all(isinstance(v,torch.Tensor) for v in weight.values()):raise ValueError("non tensor values")
        return {"engine":"rvc","rvcPath":str(pth),"gptPath":"","sovitsPath":"","referencePath":"","transcript":"","language":"zh"}
    ref=one(".wav")
    if ref is None:raise ValueError("missing reference audio")
    manifest=out/"voice.json"
    if not manifest.is_file() or manifest.stat().st_size>20000:raise ValueError("voice.json with language and transcript required")
    meta=json.loads(manifest.read_text("utf8"))
    transcript=meta.get("transcript");language=meta.get("language")
    if not isinstance(transcript,str) or not 0<len(transcript)<=1200 or language not in ("zh","en","ja","ko","yue"):
        raise ValueError("missing transcript or language")
    g=runtime/"GPT-SoVITS"
    sys.path[:0]=[str(g/"GPT_SoVITS"),str(g)]
    from utils import HParams
    torch.serialization.add_safe_globals([HParams])
    from process_ckpt import get_sovits_version_from_path_fast,load_sovits_new
    _,version,lora=get_sovits_version_from_path_fast(str(pth))
    if version!="v2" or lora:raise ValueError("not GPT-SoVITS v2")
    gpt=torch.load(ckpt,map_location="cpu",weights_only=True)
    sovits=load_sovits_new(str(pth))
    if not isinstance(gpt,dict) or not isinstance(sovits,dict):raise ValueError("invalid checkpoints")
    return {"engine":"gpt","gptPath":str(ckpt),"sovitsPath":str(pth),"referencePath":str(ref),"transcript":transcript,"language":language}
try:
    result=inspect()
    (folder/"validated.json").write_text(json.dumps(result),encoding="utf8")
except BaseException:
    sys.exit(1)

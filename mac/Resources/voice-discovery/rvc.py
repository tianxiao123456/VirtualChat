"""Local RVC conversion; restrict the imported checkpoint to weights-only."""
import os,sys,runpy
from pathlib import Path
root=Path(sys.argv[1]).resolve(strict=True)
model=Path(sys.argv[2]).resolve(strict=True)
source=Path(sys.argv[3]).resolve(strict=True)
dest=Path(sys.argv[4])
assert model.suffix.lower()==".pth" and source.suffix.lower()==".wav"
def audit(event,args):
    if event in ("socket.getaddrinfo","socket.gethostbyname","socket.gethostbyaddr") or (event=="socket.connect" and len(args)>1 and isinstance(args[1],tuple)):
        raise OSError("local inference only")
sys.addaudithook(audit)
os.environ["HF_HUB_OFFLINE"]="1"
os.environ["TRANSFORMERS_OFFLINE"]="1"
rvc=root/"RVC"
os.chdir(rvc);sys.path.insert(0,str(rvc))
import torch
original=torch.load
# Only preinstalled, specific RVC runtime assets retain their upstream loading behavior.
# All imported or unknown checkpoints, including model data, are tensor-only.
runtime_assets={p.resolve() for p in [rvc/"assets/rmvpe/rmvpe.pt",rvc/"assets/hubert/hubert_base.pt",rvc/"assets/hubert/hubert_base.pth"] if p.is_file()}
def safe_load(file,*args,**kwargs):
    try:
        name=getattr(file,"name",file)
        path=Path(name).resolve()
    except (ValueError,TypeError,OSError):
        path=None
    if path not in runtime_assets or path==model:
        kwargs["weights_only"]=True
    return original(file,*args,**kwargs)
torch.load=safe_load
sys.argv=["infer.cli","--model",str(model),"--input",str(source),"--output",str(dest),"--index-rate","0","--protect","0.33","--pitch","0","--f0-method","rmvpe","--resample-sr","32000"]
runpy.run_module("infer.cli",run_name="__main__")

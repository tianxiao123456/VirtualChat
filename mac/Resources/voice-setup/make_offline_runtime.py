"""Build a private offline Apple Silicon inference runtime from the existing tested install.
No downloads, no source voice data, credentials, logs, or model weights are included.
This tool does not modify the existing model or env; runtime contents are verified by SHA256.
"""
from pathlib import Path
import argparse, os, zipfile, stat, hashlib
p=argparse.ArgumentParser()
p.add_argument('--existing',type=Path,default=Path.home()/'VirtualChatVoice')
p.add_argument('--output',type=Path,required=True)
args=p.parse_args(); r=args.existing.resolve()
python=r/'python/cpython-3.12.16-macos-aarch64-none'
packages=r/'gpt-env/lib/python3.12/site-packages'
assert (python/'bin/python3.12').is_file() and (packages/'torch').is_dir(), 'missing known-good local runtime'
args.output.parent.mkdir(parents=True,exist_ok=True)
assert not args.output.exists(), 'choose a fresh output path'
tmp=args.output.with_suffix('.partial')
def add_tree(z,base,prefix,skip_site=False):
    for folder, dirs, files in os.walk(base, followlinks=False):
        here=Path(folder)
        dirs[:]=sorted(x for x in dirs if x!='__pycache__' and not (skip_site and x=='site-packages'))
        for fn in sorted(files):
            f=here/fn
            if fn.lower() in ('.ds_store','.gitignore') or fn.endswith(('.pyc','.pyo')):continue
            # dereference only relative aliases that remain inside the known runtime
            real=f.resolve()
            if not real.is_relative_to(base.resolve()) or not real.is_file():raise ValueError(f'unsafe runtime member: {f}')
            z.write(real,prefix+'/'+f.relative_to(base).as_posix())
with zipfile.ZipFile(tmp,'x',compression=zipfile.ZIP_DEFLATED,compresslevel=1,allowZip64=True) as z:
    add_tree(z,python,'python-local',True)
    add_tree(z,packages,'python-local/lib/python3.12/site-packages')
    for name in ('ffmpeg','ffprobe'):
        f=Path.home()/'.local/bin'/name
        assert f.is_file(), f
        z.write(f,'bin/'+name)
    wrapper='''#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
export PATH="$ROOT/bin:$PATH"
exec "$ROOT/python-local/bin/python3.12" "$@"
'''
    meta=zipfile.ZipInfo('gpt-env/bin/python')
    meta.create_system=3; meta.external_attr=(stat.S_IFREG|0o755)<<16
    z.writestr(meta,wrapper)
with zipfile.ZipFile(tmp) as z:
    assert z.testzip() is None
    print('CRC verified',len(z.infolist()),flush=True)
tmp.rename(args.output)
h=hashlib.sha256()
with args.output.open('rb') as f:
    for b in iter(lambda:f.read(16*1024*1024),b''):h.update(b)
print(h.hexdigest(),args.output.stat().st_size,args.output.name,flush=True)

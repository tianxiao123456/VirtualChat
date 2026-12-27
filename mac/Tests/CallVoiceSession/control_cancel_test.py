"""No inference dependencies: one outstanding request, cancellation races."""
import importlib.util
import json
import os
import pathlib
import tempfile
import threading
import time
import uuid

src=pathlib.Path(__file__).resolve().parents[2]/"Resources/voice-setup/cooperative_cancel.py"
spec=importlib.util.spec_from_file_location("cooperative_cancel",src)
mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)

def send(w,event,i=None):
    p={"event":event}
    if i is not None:p["id"]=i
    os.write(w,(json.dumps(p)+"\n").encode())

def cancelled(c, timeout=1):
    until=time.monotonic()+timeout
    while time.monotonic()<until:
        try:c.check()
        except mod.RenderCancelled:return
        time.sleep(.001)
    raise AssertionError("cancellation did not deliver")

r,w=os.pipe()
with os.fdopen(r,"r") as reader:
    c=mod.Control(reader);c.start()
    a,b=str(uuid.uuid4()),str(uuid.uuid4())
    send(w,"render",a)
    assert c.take()["id"]==a
    send(w,"cancel",b) # stale: wrong id
    c.check()
    send(w,"cancel",a);cancelled(c)
    try:
        c.commit(a,lambda:None)
        raise AssertionError("cancelled request committed")
    except mod.RenderCancelled:pass
    terminal=[]
    c.finish_cancelled(a,lambda:terminal.append("cancelled"))
    assert terminal==["cancelled"]
    send(w,"cancel",a)
    send(w,"render",b)
    assert c.take()["id"]==b
    c.check()
    c.commit(b,lambda:terminal.append("done"))
    assert terminal==["cancelled","done"]
    send(w,"cancel",b)
    send(w,"close")
    assert c.take() is None
    os.close(w)
with tempfile.TemporaryDirectory() as tmp:
    assert not mod.install_checkpoints(pathlib.Path(tmp),None,lambda:None)
print("PASS stale ID, one terminal/cancelled, cancellation beats commit, done beats stale cancel, close and unknown source gate")

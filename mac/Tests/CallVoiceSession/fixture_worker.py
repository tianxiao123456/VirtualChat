"""Synthetic local worker for protocol, cancellation, timeout and cleanup tests."""
import argparse,json,pathlib,sys,time,wave,struct,os
p=argparse.ArgumentParser();p.add_argument("--root");p.add_argument("--epoch");a=p.parse_args()
root=pathlib.Path(a.root)/"outputs";root.mkdir(exist_ok=True)
print('{"event":"ready"}',flush=True)
for line in sys.stdin:
    o=json.loads(line)
    if o.get("event")=="close":break
    if o["text"]=="等待测试":time.sleep(30)
    if o["text"]=="慢速合成":time.sleep(0.8)
    with wave.open(str(root/o["filename"]),"wb") as w:
        w.setparams((1,2,32000,0,"NONE","not compressed"))
        value=(100+os.getpid()%30000) if o["text"]=="进程测试" else 2000
        w.writeframes(struct.pack("<h",value)*4800)
    print(json.dumps({"event":"done","id":o["id"]}),flush=True)

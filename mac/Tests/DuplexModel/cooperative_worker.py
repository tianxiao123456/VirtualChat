"""Deterministic dual-lane protocol fixture; no actual voicebank or network."""
import argparse,json,pathlib,sys,time,wave,struct,os,threading,queue
p=argparse.ArgumentParser();p.add_argument("--root");p.add_argument("--epoch");a=p.parse_args()
root=pathlib.Path(a.root)/"outputs";root.mkdir(exist_ok=True)
mode="cooperative" if a.epoch=="4" else "drain"
print(json.dumps({"event":"ready","cancelMode":mode}),flush=True)
inbox=queue.Queue()
owner_lock=threading.Lock()
owner=None
def reader():
 global owner
 for line in sys.stdin:
  o=json.loads(line)
  if o.get("event")=="close":inbox.put(None);break
  with owner_lock:
   if o.get("event")=="cancel":
    if owner and owner[0]==o["id"]:owner[1].set()
   elif o.get("event")=="render":
    stop=threading.Event();owner=(o["id"],stop);inbox.put((o,stop))
threading.Thread(target=reader,daemon=True).start()
def terminal(o,status):
 global owner
 with owner_lock:
  owner=None
  print(json.dumps({"event":status,"id":o["id"]}),flush=True)
while True:
 item=inbox.get()
 if item is None:break
 o,stop=item
 text=o["text"]
 if text=="协作慢句":
  if mode=="cooperative":stop.wait(20)
  else:time.sleep(1.0)
  if stop.is_set():terminal(o,"cancelled");continue
 elif text=="完成竞态":
  time.sleep(.35)
 elif text=="不响应":
  time.sleep(20)
 elif text=="无效终结":
  stop.wait(20);terminal(o,"failed");continue
 with wave.open(str(root/o["filename"]),"wb") as w:
  w.setparams((1,2,32000,0,"NONE","not compressed"))
  value=(100+os.getpid()%30000) if text=="进程测试" else 2000
  w.writeframes(struct.pack("<h",value)*4800)
 terminal(o,"done")

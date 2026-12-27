import http.server,sys,time,json,subprocess,threading,os
class Handler(http.server.BaseHTTPRequestHandler):
 protocol_version="HTTP/1.1"
 count=0
 def log_message(self,*args):pass
 def do_POST(self):
  self.rfile.read(int(self.headers["Content-Length"]))
  Handler.count+=1
  turn=Handler.count
  print('HTTP_RECV',turn,time.monotonic(),flush=True)
  self.send_response(200);self.send_header("Content-Type","text/event-stream");self.send_header("Connection","close");self.end_headers()
  pairs=[(0,"首先我们把目前所有需要注意的事项都给你完整地说明清楚，确定整个流程应该怎么安排。"),(3.0,"接下来要仔细说明其余的所有重要事项，然后进一步把每个问题和具体解决方案完整整理清楚。"),(4.0,"最后还有一个相关问题。")] if turn==1 else [(0,"好的，我们换个问题吧。")]
  for delay,s in pairs:
   time.sleep(delay)
   try:
    self.wfile.write(("data: "+json.dumps({"choices":[{"delta":{"content":s}}]},ensure_ascii=False)+"\n\n").encode());self.wfile.flush()
   except (BrokenPipeError,ConnectionResetError):return
  try:self.wfile.write(b"data: [DONE]\n\n");self.wfile.flush()
  except (BrokenPipeError,ConnectionResetError):pass
server=http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler)
threading.Thread(target=server.serve_forever,daemon=True).start()
proc=subprocess.Popen([sys.argv[1],sys.argv[2],str(server.server_port)])
peak_rss=0;peak_cpu=0;peak_run=0;loads=[];samples=0
deadline=time.monotonic()+150
try:
 while proc.poll() is None and time.monotonic()<deadline:
  try:
   lines=subprocess.check_output(["ps","-axo","pid=,ppid=,rss=,%cpu=,state="],text=True).strip().splitlines()
   items=[row.strip().split(None,4) for row in lines if len(row.strip().split(None,4))==5]
   owned={proc.pid}
   for _ in range(4):
    owned.update(int(row[0]) for row in items if int(row[1]) in owned)
   own=[row for row in items if int(row[0]) in owned]
   peak_rss=max(peak_rss,sum(int(row[2]) for row in own))
   peak_cpu=max(peak_cpu,sum(float(row[3]) for row in own))
   peak_run=max(peak_run,sum(row[4].startswith("R") for row in own));samples+=1
   loads.append(os.getloadavg()[0])
  except (OSError,ValueError,subprocess.SubprocessError):pass
  time.sleep(.25)
 if proc.poll() is None:
  proc.terminate()
  try:proc.wait(timeout=3)
  except subprocess.TimeoutExpired:proc.kill();proc.wait()
  raise TimeoutError("takeover fixture exceeded 150s")
 rc=proc.returncode
finally:server.shutdown()
print("LOAD",samples,"peak_process_tree_RSS_KiB",peak_rss,"peak_CPU_percent",peak_cpu,"peak_running",peak_run,"1min_load_range",(min(loads),max(loads)) if loads else None,flush=True)
print("HTTP requests",Handler.count,flush=True)
assert rc==0 and Handler.count==2

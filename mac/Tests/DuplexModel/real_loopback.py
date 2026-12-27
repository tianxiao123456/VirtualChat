import http.server,sys,time,json,subprocess,threading,os
class Handler(http.server.BaseHTTPRequestHandler):
 protocol_version="HTTP/1.1"
 count=0
 def log_message(self,*args): pass
 def do_POST(self):
  n=int(self.headers["Content-Length"]);self.rfile.read(n)
  Handler.count+=1
  self.send_response(200);self.send_header("Content-Type","text/event-stream");self.send_header("Connection","close");self.end_headers()
  lines=["好呀。","我们先把目前需要注意的所有事项都完整地给你说明清楚。","接下来还会逐一解释这些安排具体有哪些注意点。","最后我们总结一下。"] if Handler.count==1 else ["好的，现在我回答这个新的问题。"]
  for i,s in enumerate(lines):
   if i:time.sleep(.12 if i!=2 else 1.5)
   try:self.wfile.write(("data: "+json.dumps({"choices":[{"delta":{"content":s}}]},ensure_ascii=False)+"\n\n").encode());self.wfile.flush()
   except BrokenPipeError:break
  try:self.wfile.write(b"data: [DONE]\n\n");self.wfile.flush()
  except BrokenPipeError:pass
server=http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler)
threading.Thread(target=server.serve_forever,daemon=True).start()
proc=subprocess.Popen([sys.argv[1],sys.argv[2],str(server.server_port)])
try:
 rc=proc.wait(timeout=240)
finally:
 server.shutdown()
print("HTTP requests",Handler.count,flush=True)
assert rc==0 and Handler.count==2

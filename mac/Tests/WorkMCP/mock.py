import json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
class H(BaseHTTPRequestHandler):
 def log_message(self,*args): pass
 def do_POST(self):
  try: self.runpost()
  except (OSError, ConnectionError): pass
 def runpost(self):
  x=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
  m=x['method']; p=x.get('params',{}); i=x.get('id'); hdr={}; s=200; mime='application/json'
  assert self.headers['Authorization']=='Bearer fixture-only'
  if self.path=='/trap': open(sys.argv[2],'w').close(); self.send_error(500); return
  if self.path=='/redirect':
   self.send_response(307); self.send_header('Location','/trap'); self.end_headers(); return
  if m=='initialize':
   r={'protocolVersion':'2025-06-18','capabilities':{'tools':{}},'serverInfo':{'name':'fixture','version':'1'}}; hdr={'Mcp-Session-Id':'fixture-sid'}
  else:
   assert self.headers['Mcp-Session-Id']=='fixture-sid' and self.headers['MCP-Protocol-Version']=='2025-06-18'
   if m=='notifications/initialized':
    assert i is None; self.send_response(202); self.end_headers(); return
   elif m=='tools/list':
    name='first' if not p.get('cursor') else 'second'
    r={'tools':[{'name':name,'description':'fixture','inputSchema':{'type':'object'},'annotations':{'readOnlyHint':True}}]}
    if name=='first': r['nextCursor']='next'
   else:
    assert m=='tools/call'
    name=p['name']; r={'content':[{'type':'text','text':name}],'structuredContent':p['arguments']}
    if name=='slow': time.sleep(2)
  out={'jsonrpc':'2.0','id':i,'result':r}
  if m=='tools/call' and name=='bad': out={'jsonrpc':'2.0','id':i,'error':{'code':-32000,'message':'private error fixture-only'}}
  data=json.dumps(out).encode()
  if m=='tools/call' and name=='sse':
   mime='text/event-stream'; data=b': hello\r\nid: 1\r\ndata:\r\n\r\ndata: {"jsonrpc":"2.0","method":"notifications/progress"}\r\n\r\ndata: '+data+b'\r\n\r\n'
  self.send_response(s); self.send_header('Content-Type',mime)
  for k,v in hdr.items(): self.send_header(k,v)
  self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data)
srv=ThreadingHTTPServer(('127.0.0.1',0),H)
with open(sys.argv[1],'w') as f: print(srv.server_port,file=f)
srv.serve_forever()

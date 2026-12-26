from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
import json, subprocess, tempfile, pathlib, threading, collections
root=pathlib.Path(__file__).resolve().parents[2]
hits=[]
class Server(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_GET(self):
        hits.append(('GET', self.path))
        mode=self.path.split('/')[1]
        assert self.path.endswith('/models')
        assert not self.headers.get('Content-Length')
        if mode == "empty":
            assert not self.headers.get("Authorization")
        else:
            assert self.headers.get('Authorization')=='Bearer fixture-not-a-secret'
        code={'auth':403,'rate':429,'missing':404,'redirect':307}.get(mode,200)
        obj={'data':[{'id':'chat-z'},{'id':'chat-a'},{'id':'chat-a'},{'id':''},{'id':' bad'},{'id':'x\n'}]}
        if mode=="empty": obj={"data":[]}
        elif code!=200: obj={"error":"fixture-not-a-secret"}
        if mode=="large":
            # Oversized valid-length body; client must discard response safely.
            raw=b" "*(8*1024*1024+1)
        elif mode=="bad": raw=b"bad-json"
        else: raw=json.dumps(obj).encode()
        self.send_response(code)
        if mode=="redirect": self.send_header('Location','/unexpected/models')
        self.send_header('Content-Length',str(len(raw)))
        self.end_headers()
        try: self.wfile.write(raw)
        except (BrokenPipeError, ConnectionResetError): pass
    def do_POST(self):
        hits.append(('POST',self.path))
        mode=self.path.split('/')[1]
        assert self.headers.get('Authorization')=='Bearer fixture-not-a-secret'
        assert self.path.endswith('/chat/completions')
        body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert body == {
            'model':'chat-a','stream':False,
            'messages':[{'role':'system','content':'API connection test. Respond only with OK.'},
                        {'role':'user','content':'Please reply only OK.'}]
        }
        raw=json.dumps({'choices':[{'message':{'content':'OK'}}]}).encode()
        self.send_response(307 if mode=='redirect' else 200)
        if mode=='redirect': self.send_header('Location','/unexpected/chat/completions')
        self.send_header('Content-Length',str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)
with tempfile.TemporaryDirectory() as tmp:
    binary=pathlib.Path(tmp)/'api_extra_smoke'
    subprocess.run(['xcrun','swiftc','-swift-version','5',str(root/'Sources/APICredentialFiles.swift'),str(root/'Sources/ChatAPI.swift'),
                    str(root/'Sources/APIExtras.swift'),str(root/'Tests/APIExtras/Smoke.swift'),
                    '-o',str(binary)],check=True)
    with ThreadingHTTPServer(('127.0.0.1',0),Server) as server:
        task=threading.Thread(target=server.serve_forever,daemon=True);task.start()
        try: subprocess.run([str(binary),str(server.server_port)],check=True,timeout=90)
        finally: server.shutdown()
expected=[('GET','/'+name+'/models') for name in ['ok','empty','auth','rate','missing','bad','redirect','large']]+[('POST','/test/chat/completions'),('POST','/redirect/chat/completions')]
assert hits == expected,hits
print("PASS: exactly 8 model GETs + 2 fixed chat POSTs; no redirect-follow, rejected invalid key before network")

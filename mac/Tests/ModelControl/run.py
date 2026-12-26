"""A harmless loopback API for verifying explicit reasoning effort wire behavior."""
from http.server import ThreadingHTTPServer,BaseHTTPRequestHandler
import threading,subprocess,tempfile,pathlib,json

root=pathlib.Path(__file__).resolve().parents[2]
requests=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_POST(self):
        assert self.headers.get('Authorization')=='Bearer fixture-not-a-secret'
        body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert body['model']=='test-model'
        assert body['stream'] is False
        assert body['messages']==[{'role':'system','content':'虚构测试人设'},{'role':'user','content':'只是一条虚构测试'}]
        mode=self.path.split('/')[1]
        assert mode != 'no-request'
        requests.append((mode,body.get('reasoning_effort'), 'reasoning_effort' in body))
        code={'bad400':400,'bad422':422}.get(mode,200)
        raw=json.dumps({'choices':[{'message':{'content':'OK'}}]} if code==200 else {'error':'unsupported'}).encode()
        self.send_response(code);self.send_header('Content-Length',str(len(raw)));self.end_headers();self.wfile.write(raw)

with tempfile.TemporaryDirectory() as d:
    binary=pathlib.Path(d)/'model-control-smoke'
    subprocess.run(['xcrun','swiftc','-swift-version','5',str(root/'Sources/APICredentialFiles.swift'),str(root/'Sources/ChatAPI.swift'),str(root/'Tests/ModelControl/Smoke.swift'),'-o',str(binary)],check=True)
    with ThreadingHTTPServer(('127.0.0.1',0),Handler) as srv:
        thread=threading.Thread(target=srv.serve_forever,daemon=True);thread.start()
        try: subprocess.run([str(binary),str(srv.server_port)],check=True,timeout=30)
        finally: srv.shutdown()
expected=[('ok',None,False),('ok',None,False),('ok','low',True),('ok','medium',True),('ok','high',True),('bad400','high',True),('bad422','low',True)]
assert requests==expected,requests
print('PASS exactly seven authorized loopback requests; no requests for invalid model/effort, no retries on provider errors.')

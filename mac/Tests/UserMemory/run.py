from http.server import HTTPServer,BaseHTTPRequestHandler
import json,subprocess,tempfile,pathlib,threading
root=pathlib.Path(__file__).resolve().parents[2]
hits=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):pass
    def do_POST(self):
        req=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        msgs=req['messages']
        assert req['model']=='memory-fixture' and not self.headers.get('Authorization')
        if not hits:
            assert len(msgs)==2 and msgs[-1]['content']=='未授权'
        else:
            assert len(msgs)==3 and msgs[-1]['content']=='已授权'
            assert msgs[1]['role']=='system' and 'long_term_user_memory' in msgs[1]['content'] and '茉莉花' in msgs[1]['content']
            assert '测试用户' not in msgs[1]['content'] and 'fixture-secret' not in msgs[1]['content']
        hits.append(msgs[-1]['content'])
        data=json.dumps({'choices':[{'message':{'content':'模拟结果'}}]}).encode()
        self.send_response(200);self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)
with tempfile.TemporaryDirectory() as d:
    binary=pathlib.Path(d)/'test'
    subprocess.run(['xcrun','swiftc',*(str(root/'Sources'/name) for name in ['APICredentialFiles.swift','ChatAPI.swift','ConversationStore.swift','UserMemory.swift']),str(root/'Tests/UserMemory/Smoke.swift'),'-o',str(binary)],check=True)
    with HTTPServer(('127.0.0.1',0),Handler) as s:
        t=threading.Thread(target=s.serve_forever,daemon=True);t.start()
        try:subprocess.run([str(binary),str(s.server_port)],check=True,timeout=30)
        finally:s.shutdown()
    assert hits==['未授权','已授权'],hits
    print('PASS ordinary user requests only, exact endpoint opt-in enforced by fixture')

from http.server import HTTPServer, BaseHTTPRequestHandler
import json, subprocess, tempfile, pathlib, threading
root=pathlib.Path(__file__).resolve().parents[2]
hits=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_POST(self):
        assert self.path=='/v1/chat/completions'
        req=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert req['model']=='memory-fixture'
        i=len(hits)+1
        msgs=req['messages']
        assert msgs[0]['content']=='模拟人设'
        assert msgs[-1]['content']==('我喜欢茉莉花' if i==1 else '测试消息'+str(i))
        if i<=7:
            assert len(msgs)==i*2
        else:
            assert msgs[1]['role']=='system' and 'conversation_memory' in msgs[1]['content'] and '我喜欢茉莉花' in msgs[1]['content']
            assert len(msgs)==(i-7)*2+1
            assert all(m['content']!='我喜欢茉莉花' for m in msgs[2:])
        hits.append(i)
        raw=json.dumps({'choices':[{'message':{'content':'模拟回复'+str(i)}}]}).encode()
        self.send_response(200);self.send_header('Content-Length',str(len(raw)));self.end_headers();self.wfile.write(raw)
with tempfile.TemporaryDirectory() as tmp:
    binary=pathlib.Path(tmp)/'memorytest'
    subprocess.run(['xcrun','swiftc',str(root/'Sources/APICredentialFiles.swift'),str(root/'Sources/ChatAPI.swift'),str(root/'Sources/ConversationStore.swift'),str(root/'Tests/ConversationMemory/Smoke.swift'),'-o',str(binary)],check=True)
    with HTTPServer(('127.0.0.1',0),Handler) as s:
        t=threading.Thread(target=s.serve_forever,daemon=True);t.start()
        try: subprocess.run([str(binary),str(s.server_port)],check=True,timeout=30)
        finally: s.shutdown()
    assert hits==list(range(1,15)),hits
    print('PASS exact 14 ordinary requests, no additional summary transmission')

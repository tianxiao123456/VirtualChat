from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
import json, subprocess, tempfile, pathlib, threading, os
root=pathlib.Path(__file__).resolve().parents[2]
hits=[]
class Server(BaseHTTPRequestHandler):
    def log_message(self,*args):pass
    def do_POST(self):
        hits.append(self.path)
        mode=self.path.split('/')[1]
        body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert self.headers['Authorization']=='Bearer fixture-not-a-secret'
        assert self.path.endswith('/chat/completions') and body['model']=='local-test' and body['stream'] is False
        assert body['messages']==[{'role':'system','content':'测试自定义人设'},{'role':'user','content':'今天好吗？'}]
        code={'auth':401,'rate':429,'redirect':307}.get(mode,200)
        content={'ok':'好呀。','parts':[{'type':'text','text':'好呀。'}]}.get(mode,'')
        raw=b'not-json' if mode=='bad' else json.dumps({'error':'fixture-not-a-secret' } if code>=300 else {'choices':[{'message':{'content':content}}], 'usage':{'total_tokens':17} if content else None}).encode()
        self.send_response(code)
        if mode=='redirect': self.send_header('Location','/unexpected/chat/completions')
        self.send_header('Content-Length',str(len(raw))); self.end_headers(); self.wfile.write(raw)
with tempfile.TemporaryDirectory() as tmp:
    binary=pathlib.Path(tmp)/'apitest'
    subprocess.run(['xcrun','swiftc',str(root/'Sources/APICredentialFiles.swift'),str(root/'Sources/ChatAPI.swift'),str(root/'Tests/API/Mock.swift'),'-o',str(binary)],check=True)
    with ThreadingHTTPServer(('127.0.0.1',0),Server) as s:
        t=threading.Thread(target=s.serve_forever,daemon=True); t.start()
        try: subprocess.run([str(binary),str(s.server_port)],check=True,timeout=30)
        finally: s.shutdown()
    assert len(hits)==7 and not any('unexpected' in p for p in hits)

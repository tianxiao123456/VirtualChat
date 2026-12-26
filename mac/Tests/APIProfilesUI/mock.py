from http.server import HTTPServer,BaseHTTPRequestHandler
import subprocess,json
bundle='org.virtualchat.app.full-fix-preview202'
subprocess.run(['defaults','write',bundle,'studio.autoRead','-bool','false'],check=True)
hits=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):pass
    def do_POST(self):
        assert self.path=='/second/v1/chat/completions'
        assert self.headers.get('Authorization')=='Bearer fixture-profile-key'
        req=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert req['model']=='fixture-model-two' and req.get('reasoning_effort')=='low'
        assert req['messages'][-1]['content']=='测试模型切换'
        hits.append('second-model')
        body=json.dumps({'choices':[{'message':{'content':'多模型测试成功。'}}]}).encode()
        self.send_response(200);self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body)
with HTTPServer(('127.0.0.1',0),Handler) as server:
    print('READY',server.server_port,flush=True)
    server.timeout=360
    server.handle_request()
    print('HITS',hits,flush=True)
    assert hits==['second-model']

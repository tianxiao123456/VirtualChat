from http.server import HTTPServer,BaseHTTPRequestHandler
from pathlib import Path
import json,uuid,time,subprocess
bundle='org.virtualchat.app.memory-preview18'
support=Path.home()/'Library/Application Support'/bundle
support.mkdir(mode=0o700,parents=True,exist_ok=True)
def uid():return str(uuid.uuid4()).upper()
def msg(role,text):return {'id':uid(),'role':role,'content':text,'attachments':[]}
def chat(messages):return {'id':uid(),'title':'虚构测试会话' if messages else '新对话','messages':messages,'updatedAt':time.time()-978307200,'titleIsManual':False}
a=chat([msg('user','记住我喜欢茉莉花。以后使用蓝色主题。'),msg('assistant','已确认偏好。')])
b=chat([])
archive=support/'conversations-v1.json'
assert not archive.exists(), 'preview bundle fixture exists; do not overwrite'
archive.write_text(json.dumps({'version':1,'selectedID':b['id'],'conversations':[a,b]},ensure_ascii=False))
hits=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):pass
    def do_POST(self):
        assert self.path=='/v1/chat/completions' and not self.headers.get('Authorization')
        req=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert req['model']=='long-memory-ui-fixture'
        assert req['messages'][-1]['content']=='验收新对话'
        mem=[m for m in req['messages'] if 'long_term_user_memory' in str(m['content'])]
        assert len(mem)==1 and '我喜欢茉莉花' in mem[0]['content'] and '蓝色主题' in mem[0]['content']
        hits.append('approved')
        raw=json.dumps({'choices':[{'message':{'content':'已继承虚构长期记忆。'}}]}).encode()
        self.send_response(200);self.send_header('Content-Length',str(len(raw)));self.end_headers();self.wfile.write(raw)
with HTTPServer(('127.0.0.1',0),Handler) as server:
    for k,v in [('studio.base','http://127.0.0.1:'+str(server.server_port)+'/v1'),('studio.model','long-memory-ui-fixture')]:
        subprocess.run(['defaults','write',bundle,k,'-string',v],check=True)
    subprocess.run(['defaults','write',bundle,'studio.autoRead','-bool','false'],check=True)
    print('READY',server.server_port,flush=True)
    server.timeout=360
    server.handle_request()
    print('HITS',hits,flush=True)
    assert hits==['approved']

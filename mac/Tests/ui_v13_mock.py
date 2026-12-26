import json
from http.server import BaseHTTPRequestHandler, HTTPServer
hits=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def write(self,doc):
        data=json.dumps(doc,ensure_ascii=False).encode()
        self.send_response(200);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)
    def do_GET(self):
        assert self.path=='/v1/models'
        assert not self.headers.get('Authorization')
        hits.append('models'); self.write({'data':[{'id':'virtualchat-local-v13'},{'id':'other-local-model'}]})
        print('PASS GET models',flush=True)
    def do_POST(self):
        assert self.path=='/v1/chat/completions'
        assert not self.headers.get('Authorization')
        req=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert req['model']=='virtualchat-local-v13'; messages=req['messages']
        if messages[-1]['content']=='Please reply only OK.':
            assert len(messages)==2 and messages[0]['content']=='API connection test. Respond only with OK.'
            hits.append('test'); reply='OK'; print('PASS explicit API test with only fixed text',flush=True)
        else:
            assert messages[-1]['content']=='第二个对话验收。'
            assert all('旧版测试' not in m['content'] for m in messages)
            assert len(messages)==2
            hits.append('chat'); reply='新对话成功。' if hits.count('chat')==1 else '重新生成成功。'
            print('PASS separate new conversation context' if hits.count('chat')==1 else 'PASS regenerate preserved prior context',flush=True)
        self.write({'choices':[{'message':{'role':'assistant','content':reply}}]})
server=HTTPServer(('127.0.0.1',0),Handler)
server.timeout=150
print(server.server_port,flush=True)
for _ in range(4): server.handle_request()
print('HITS',hits,flush=True)
assert hits==['models','test','chat','chat'],hits

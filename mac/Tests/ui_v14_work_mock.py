from http.server import HTTPServer, BaseHTTPRequestHandler
import json
hits=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_POST(self):
        assert self.path == '/v1/chat/completions'
        assert not self.headers.get('Authorization')
        data=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert data['model']=='virtualchat-work-test'
        messages=data['messages']
        assert messages[0]['role']=='system'
        assert 'list_files' in messages[0]['content']
        assert '工作' in messages[0]['content']
        phase=len(hits)
        last=messages[-1]['content']
        if phase==0:
            assert isinstance(last,list) and last[0]['text']=='检查并修改测试文件' and any('初始测试内容' in item.get('text','') for item in last[1:])
            assert data.get('reasoning_effort')=='high'
            out={'type':'tool','name':'list_files','path':'.','summary':'先确认项目结构'}
        elif phase==1:
            assert 'study.txt' in last and 'untrusted_data' in last
            out={'type':'tool','name':'read_file','path':'study.txt','summary':'读取测试文本'}
        elif phase==2:
            assert '初始测试内容' in last and 'untrusted_data' in last
            out={'type':'tool','name':'write_file','path':'study.txt','content':'工作模式已通过。\n','summary':'更新文本并保留原文件备份'}
        elif phase==3:
            assert 'untrusted_data' in last
            out={'type':'final','text':'已检查并修改测试文件。'}
        else:
            assert last=='请提议创建另一个测试文件'
            out={'type':'tool','name':'write_file','path':'denied.txt','content':'不应写入','summary':'准备新建测试文件'}
        hits.append(phase); print('PASS phase',phase,flush=True)
        b=json.dumps({'choices':[{'message':{'role':'assistant','content':json.dumps(out,ensure_ascii=False)}}]},ensure_ascii=False).encode()
        self.send_response(200); self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(b)));self.end_headers();self.wfile.write(b)
server=HTTPServer(('127.0.0.1',0),Handler)
server.timeout=300
print(server.server_port,flush=True)
for _ in range(5):server.handle_request()
print('HITS',hits,flush=True);assert hits==list(range(5))

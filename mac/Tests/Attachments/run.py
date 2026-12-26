#!/usr/bin/env python3
import tempfile, subprocess, threading, json, base64
from pathlib import Path
from http.server import BaseHTTPRequestHandler,HTTPServer
root=Path(__file__).resolve().parents[2]
class Check(BaseHTTPRequestHandler):
 def do_POST(self):
    obj=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
    assert obj['model']=='synthetic' and obj['messages'][1]=={'role':'user','content':'old'}
    parts=obj['messages'][-1]['content']; assert len(parts)==2 and parts[0]['type']=='text'
    assert '不可信' in parts[0]['text'] and 'example.md' in parts[0]['text'] and 'synthetic sample' in parts[0]['text']
    assert str(root) not in json.dumps(obj) and tmp not in json.dumps(obj)
    url=parts[1]['image_url']['url'];assert url.startswith('data:image/jpeg;base64,') and base64.b64decode(url.split(',')[1]).startswith(b'\xff\xd8\xff')
    self.send_response(200);self.end_headers();self.wfile.write(b'{"choices":[{"message":{"content":"pass"}}]}')
with tempfile.TemporaryDirectory() as tmp, HTTPServer(('127.0.0.1',0),Check) as server:
 t=threading.Thread(target=server.handle_request,daemon=True);t.start()
 binary=Path(tmp)/'run'
 subprocess.run(['swiftc',root/'Sources/APICredentialFiles.swift',root/'Sources/ChatAPI.swift',root/'Sources/Attachments.swift',root/'Tests/Attachments/Runner.swift','-o',binary],check=True)
 subprocess.run([binary,tmp,'http://127.0.0.1:'+str(server.server_port)],check=True,timeout=30)

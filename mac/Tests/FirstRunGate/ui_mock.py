"""Isolated first-run UI API test: only accepts one synthetic request."""
from http.server import HTTPServer, BaseHTTPRequestHandler
import json
from subprocess import run
bundle="org.virtualchat.app.onboarding-preview210"
run(["defaults","write",bundle,"studio.autoRead","-bool","false"],check=True)
hits=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):pass
    def do_POST(self):
        assert self.path=="/v1/chat/completions"
        assert self.headers.get("Authorization")=="Bearer fixture-onboarding-key"
        request=json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert request["model"]=="onboarding-fixture-model"
        assert request["messages"][-1]["content"]=="测试首次引导配置"
        hits.append("verified")
        payload=json.dumps({"choices":[{"message":{"content":"首次引导 API 验收成功。"}}]}).encode()
        self.send_response(200);self.send_header("Content-Length",str(len(payload)));self.end_headers();self.wfile.write(payload)
with HTTPServer(("127.0.0.1",0),Handler) as server:
    print("READY",server.server_port,flush=True)
    server.timeout=480
    server.handle_request()
    print("HITS",hits,flush=True)
    assert hits==["verified"]

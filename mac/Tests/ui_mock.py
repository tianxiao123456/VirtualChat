import json
from http.server import BaseHTTPRequestHandler, HTTPServer
class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        data=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert self.path=="/v1/chat/completions"
        assert data["model"]=="virtualchat-local-test"
        assert data["messages"][0]["role"]=="system"
        assert "测试专用" in data["messages"][0]["content"]
        assert data["messages"][-1]["role"]=="user"
        assert data["messages"][-1]["content"]=="这是本机陪聊验收。"
        assert not self.headers.get("Authorization")
        reply=json.dumps({"choices":[{"message":{"role":"assistant","content":"验收成功！今天也慢慢来呀。"}}]},ensure_ascii=False).encode()
        self.send_response(200);self.send_header("Content-Type","application/json");self.send_header("Content-Length",str(len(reply)));self.end_headers();self.wfile.write(reply)
        print("PASS local UI POST, custom persona, model, conversation, no authorization",flush=True)
    def log_message(self,*args): pass
s=HTTPServer(("127.0.0.1",0),Handler)
s.timeout=120
print(s.server_port,flush=True)
s.handle_request()

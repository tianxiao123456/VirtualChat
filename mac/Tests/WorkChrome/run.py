"""Local-only integration: python3 Tests/WorkChrome/run.py"""
from pathlib import Path
import http.server,threading,subprocess,tempfile,os
root=Path(__file__).resolve().parents[2]
class Fixture(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        data=('<p>second fixture</p>' if self.path=='/second' else '<input type=password>' if self.path=='/sensitive' else '<title>Local Test</title><input type=search><a href="/second">next page</a>').encode()
        self.send_response(200); self.send_header('Content-Type','text/html');self.end_headers();self.wfile.write(data)
    def log_message(self,*args):pass
with tempfile.TemporaryDirectory() as tmp, http.server.HTTPServer(('127.0.0.1',0),Fixture) as server:
    threading.Thread(target=server.serve_forever,daemon=True).start()
    out=Path(tmp)/'verify'
    subprocess.run(['swiftc',str(root/'Sources/WorkChrome.swift'),str(root/'Sources/VoiceDiscoveryRules.swift'),str(root/'Tests/WorkChrome/verify.swift'),'-o',str(out)],check=True)
    subprocess.run([out],env={**os.environ,'FIXTURE_ORIGIN':f'http://127.0.0.1:{server.server_port}'},timeout=80,check=True)

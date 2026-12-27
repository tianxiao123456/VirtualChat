"""Synthetic network and parser fixture; never uses a user's API credentials."""
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
import collections
import json
import pathlib
import subprocess
import tempfile
import threading
import time

root = pathlib.Path(__file__).resolve().parents[2]
hits = collections.Counter()
reuse_peers = []
lock = threading.Lock()


def frame(content=None, *, reasoning=None, finish=None):
    delta = {}
    if content is not None:
        delta["content"] = content
    if reasoning is not None:
        delta["reasoning_content"] = reasoning
    return "data: " + json.dumps({"choices": [{"index": 0, "delta": delta, "finish_reason": finish}]},
                                  ensure_ascii=False) + "\r\n\r\n"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *_):
        pass

    def send_json(self, obj, status=200, content_type=True):
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(status)
        if content_type:
            self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def begin_sse(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Connection", "close")
        self.end_headers()

    def write_frame(self, data, fragment=False):
        encoded = data.encode()
        if fragment:
            # Explicit byte-level transport fragmentation, including multibyte CJK.
            for byte in encoded:
                self.wfile.write(bytes([byte]))
                self.wfile.flush()
        else:
            self.wfile.write(encoded)
            self.wfile.flush()

    def do_POST(self):
        route = self.path.removesuffix("/chat/completions").lstrip("/")
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        stream = body["stream"]
        with lock:
            hits[(route, stream)] += 1
        assert self.headers["Authorization"] == "Bearer fixture-not-a-secret"
        assert body["model"] == "call-fixture" and body["reasoning_effort"] == "low"
        user_text = body["messages"][-1]["content"]
        assert user_text in ({"fixture", "next fixture"} if route == "barge" else {"fixture"})
        assert body["messages"] == [{"role": "system", "content": "Call fixture."},
                                    {"role": "user", "content": user_text}]
        if route == "fallback":
            if stream:
                self.send_json({"error": {"param": "stream", "code": "unsupported_parameter",
                                          "message": "streaming is not supported"}}, status=400)
            else:
                self.send_json({"choices": [{"message": {"content": "兼容回复。"}}], "usage": {"total_tokens": 45}})
            return
        assert stream is True
        if route == "normal-json":
            self.send_json({"choices": [{"message": {"content": "普通 JSON 回复。"}}]}, content_type=False)
            return
        if route == "ordinary-error":
            self.send_json({"error": {"param": "reasoning_effort", "code": "unsupported_value",
                                      "message": "unsupported reasoning_effort"}}, status=400)
            return
        if route == "redirect":
            self.send_response(307)
            self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/leak/chat/completions")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if route == "reuse":
            # Real TCP keep-alive on HTTP/1.1; injected peer-specific delay is
            # illustrative only and not a real provider or TLS benchmark.
            peer = self.client_address
            with lock:
                cold = peer not in reuse_peers
                reuse_peers.append(peer)
            if cold:
                time.sleep(0.20)
            first = frame("连接").encode()
            tail = (frame("复用测试。") + frame(finish="stop") + "data: [DONE]\r\n\r\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(first) + len(tail)))
            self.send_header("Connection", "keep-alive")
            self.end_headers()
            self.wfile.write(first)
            self.wfile.flush()
            time.sleep(0.13)
            self.wfile.write(tail)
            self.wfile.flush()
            return
        self.begin_sse()
        try:
            if route == "incremental":
                self.write_frame(": ping\r\n\r\n")
                self.write_frame(frame(reasoning="not visible"))
                self.write_frame(frame("你"), fragment=True)
                time.sleep(1.25)
                self.write_frame(frame("好！") + frame("下一句。"), fragment=True)
                self.write_frame(frame(finish="stop") + 'data: {"choices":[],"usage":{"total_tokens":31}}\n\ndata: {"choices":[],"usage":{"total_tokens":31}}\n\ndata: [DONE]\n\n')
            elif route == "finish-eof":
                self.write_frame(frame("已完成。") + frame(finish="stop"))
            elif route == "sse-error":
                self.write_frame(frame("已播。") + 'event: error\ndata: {"error":{"message":"fixture"}}\n\n')
            elif route == "truncated":
                self.write_frame(frame("收到。"))
                self.write_frame('data: {"choices": [')  # never a complete event
            elif route in {"cancel", "close-active"} or (route == "barge" and user_text == "fixture"):
                self.write_frame(frame("开头"))
                time.sleep(3)
                self.write_frame(frame("不得播放") + "data: [DONE]\n\n")
            elif route == "barge" and user_text == "next fixture":
                self.write_frame(frame("新回复。") + "data: [DONE]\n\n")
            elif route == "terminal-held":
                self.write_frame(frame("完成。") + "data: [DONE]\n\n")
                time.sleep(3)
            else:
                raise AssertionError(route)
        except (BrokenPipeError, ConnectionResetError):
            assert route in {"cancel","close-active","barge","terminal-held"}


with tempfile.TemporaryDirectory() as tmp:
    binary = pathlib.Path(tmp) / "call-stream"
    sources = ["APICredentialFiles.swift", "ChatAPI.swift", "CallStreamingAPI.swift"]
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    *[str(root / "Sources" / f) for f in sources],
                    str(root / "Tests/CallStreaming/Smoke.swift"), "-o", str(binary)], check=True)
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            subprocess.run([str(binary), str(server.server_port)], check=True, timeout=35)
        finally:
            server.shutdown()

expected = collections.Counter({(route, True): 1 for route in
    ["incremental", "fallback", "normal-json", "finish-eof", "sse-error", "truncated", "ordinary-error", "redirect", "cancel"]})
expected["fallback", False] = 1
expected["reuse", True] = 4
expected["close-active",True] = 1
expected["terminal-held",True] = 1
expected["barge",True] = 2
assert hits == expected, hits
assert len(reuse_peers) == 4 and len(set(reuse_peers[:3])) == 1 and reuse_peers[3] != reuse_peers[0], reuse_peers
print("PASS actual HTTP/1.1 TCP connection reused for three turns; new call gets separate connection")
print("PASS 18 exact HTTP requests; no redirects, extra requests, or retry after emitted text")

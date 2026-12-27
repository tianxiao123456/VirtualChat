"""Local loopback provider + real authorized e4, fake mic, no audible playback."""
import json,pathlib,subprocess,tempfile,threading,time
from http.server import HTTPServer,BaseHTTPRequestHandler
root=pathlib.Path(__file__).resolve().parents[2]
hits=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):pass
    def do_POST(self):
        body=json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert body["stream"] is True and body["messages"][-1]["content"]=="固定测试"
        hits.append(1)
        self.send_response(200)
        self.send_header("Content-Type","text/event-stream")
        self.end_headers()
        def send(text):
            self.wfile.write(("data: "+json.dumps({"choices":[{"delta":{"content":text},"finish_reason":None}]},ensure_ascii=False)+"\n\n").encode())
            self.wfile.flush()
        time.sleep(.025);send("今天真不错。")
        if len(hits)==1:
            time.sleep(1.0);send("一起加油。")
        self.wfile.write(b"data: [DONE]\n\n");self.wfile.flush()
with tempfile.TemporaryDirectory() as d:
    d=pathlib.Path(d);app=d/"CallFixture.app";contents=app/"Contents";binary=contents/"MacOS"/"CallFixture";binary.parent.mkdir(parents=True)
    resources=contents/"Resources";resources.mkdir()
    import shutil,plistlib
    shutil.copytree(root/"Resources"/"voice-setup",resources/"voice-setup")
    (contents/"Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable":"CallFixture","CFBundleIdentifier":"org.virtualchat.call-latency-fixture","CFBundlePackageType":"APPL"}))
    names=["APICredentialFiles","ChatAPI","CustomVoice","VoiceEngine","LongSpeech","GoogleTTS","GoogleTTSRouting","VoiceSetup","VoiceCallCore","CallSpeechSegmenter","CallPromptContext","ModernCallSpeech","CallVoiceSession","LocalSystemSpeechWriter","StudioNotifications","CallStreamingAPI","CallAudioCues","CallLatency","LocalASRSession","ASRRefinement","CallInputDSP","CallComputerTools","WorkComputer","WorkProtocol"]
    subprocess.run(["xcrun","swiftc","-swift-version","5","-parse-as-library",*[str(root/"Sources"/(n+".swift")) for n in names],str(root/"Tests/CallLatency/WarmPipeline.swift"),"-o",str(binary)],check=True)
    with HTTPServer(("127.0.0.1",0),Handler) as server:
        t=threading.Thread(target=server.serve_forever,daemon=True);t.start()
        try:subprocess.run([str(binary),str(server.server_port)],check=True,timeout=120)
        finally:server.shutdown()
    assert len(hits)==2

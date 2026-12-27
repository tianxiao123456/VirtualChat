"""Compare 2.6.5 preserved model vs revised model, synthetic HTTP SSE with real local e4."""
import pathlib,sys,tempfile,subprocess,time,json,threading
from http.server import ThreadingHTTPServer,BaseHTTPRequestHandler
root=pathlib.Path(__file__).resolve().parents[2]
baseline=pathlib.Path(sys.argv[1]) if len(sys.argv)>1 else root/"build/2.6.6-natural-segmentation/VoiceCallCore.baseline-2.6.5.swift"
helper=root/"Resources/voice-setup/call_voice_worker.py"
hits=[]
# Deliberately separate decimal points, repeated punctuation and English honorifics.
chunks=[("今天的天气很好，",0.035),("我们一起去散步吧。",0.18),("预算是 3.",0.12),("14 元。",0.12),
        ("Dr.",0.10),(" Li 也同意这个安排。",0.12)]
class Handler(BaseHTTPRequestHandler):
    protocol_version="HTTP/1.1"
    def log_message(self,*_):pass
    def do_POST(self):
        req=json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert self.path=="/v1/chat/completions" and req["stream"] is True and req["model"]=="fixture"
        assert req["messages"][-1]["content"]=="请用两句话回答" and self.headers.get("Authorization") is None
        hits.append(1)
        frames=[("data: "+json.dumps({"choices":[{"index":0,"delta":{"content":s},"finish_reason":None}]},ensure_ascii=False)+"\n\n").encode() for s,_ in chunks]
        tail=b"data: [DONE]\n\n"
        self.send_response(200);self.send_header("Content-Type","text/event-stream")
        self.send_header("Content-Length",str(sum(map(len,frames))+len(tail)));self.end_headers()
        for (_,delay),data in zip(chunks,frames):
            time.sleep(delay);self.wfile.write(data);self.wfile.flush()
        self.wfile.write(tail);self.wfile.flush()
source_names=["APICredentialFiles.swift","ChatAPI.swift","CustomVoice.swift","VoiceEngine.swift","GoogleTTS.swift","GoogleTTSRouting.swift","VoiceSetup.swift","LongSpeech.swift","CallPromptContext.swift","CallLatency.swift","LocalASRSession.swift","ASRRefinement.swift","CallInputDSP.swift","CallStreamingAPI.swift","CallAudioCues.swift","ModernCallSpeech.swift","CallVoiceSession.swift","LocalSystemSpeechWriter.swift","StudioNotifications.swift","WorkComputer.swift","WorkProtocol.swift","CallComputerTools.swift"]
with tempfile.TemporaryDirectory() as tmp,ThreadingHTTPServer(("127.0.0.1",0),Handler) as server:
    worker=threading.Thread(target=server.serve_forever,daemon=True);worker.start()
    try:
        for label,src in [("2.6.5",baseline),("revised",root/"Sources/GoogleTTS.swift Sources/GoogleTTSRouting.swift Sources/VoiceSetup.swift Sources/VoiceCallCore.swift")]:
            if len(sys.argv)>2 and sys.argv[2]!=label:continue
            binary=pathlib.Path(tmp)/("bench-"+label)
            deps=[str(root/"Sources"/n) for n in source_names]
            if label=="revised" and (root/"Sources/CallSpeechSegmenter.swift").exists():
                deps.append(str(root/"Sources/CallSpeechSegmenter.swift"))
            subprocess.run(["xcrun","swiftc","-swift-version","5","-parse-as-library",str(src),*deps,str(root/"Tests/VoiceCall/NaturalSegmentationLoopback.swift"),"-o",str(binary)],check=True)
            print("BENCH",label,flush=True)
            subprocess.run([str(binary),str(server.server_port),str(helper)],timeout=180,check=True)
    finally:server.shutdown()
assert len(hits)==(1 if len(sys.argv)>2 else 2),hits
print("PASS exact request count; no duplicate/extra requests")

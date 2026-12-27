from http.server import HTTPServer,BaseHTTPRequestHandler
import json,subprocess,tempfile,pathlib,threading
root=pathlib.Path(__file__).resolve().parents[2]
hits=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_POST(self):
        req=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        path=self.path
        assert path in ['/a/chat/completions','/b/chat/completions']
        provider=path[1]
        assert self.headers['Authorization']=='Bearer fixture-'+provider
        assert req['model']=='fast-'+provider
        assert ('reasoning_effort' in req)==(provider=='a')
        msgs=req['messages']
        assert msgs[0]['role']=='system' and '实时语音通话' in msgs[0]['content']
        expected=['你好','第二句','新通话'][len(hits)]
        assert msgs[-1]['content']==expected
        assert len(msgs)==(4 if expected=='第二句' else 2)
        hits.append((provider,expected))
        payload=json.dumps({'choices':[{'message':{'content':'模拟回复'+str(len(hits))}}]}).encode()
        self.send_response(200);self.send_header('Content-Length',str(len(payload)));self.end_headers();self.wfile.write(payload)
with tempfile.TemporaryDirectory() as tmp:
    binary=pathlib.Path(tmp)/'calltest'
    source=['APICredentialFiles.swift','ChatAPI.swift','CustomVoice.swift','VoiceEngine.swift','LongSpeech.swift','GoogleTTS.swift','GoogleTTSRouting.swift','VoiceSetup.swift','VoiceCallCore.swift','CallSpeechSegmenter.swift','WorkComputer.swift','WorkProtocol.swift','CallComputerTools.swift','CallPromptContext.swift','CallLatency.swift','LocalASRSession.swift','ASRRefinement.swift','CallInputDSP.swift','CallStreamingAPI.swift','CallAudioCues.swift','ModernCallSpeech.swift','CallVoiceSession.swift','LocalSystemSpeechWriter.swift','StudioNotifications.swift']
    subprocess.run(['xcrun','swiftc',*map(lambda f:str(root/'Sources'/f),source),str(root/'Tests/VoiceCall/Smoke.swift'),'-o',str(binary)],check=True)
    with HTTPServer(('127.0.0.1',0),Handler) as server:
        t=threading.Thread(target=server.serve_forever,daemon=True);t.start()
        try:subprocess.run([str(binary),str(server.server_port)],check=True,timeout=40)
        finally:server.shutdown()
    assert hits==[('a','你好'),('a','第二句'),('b','新通话')],hits
    print('PASS: 3 exact synthetic requests; provider keys, low reasoning, history isolation, no extra requests')

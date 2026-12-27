import Foundation
@main struct RefineSmoke {
    static func main()async throws{
        var stable=ASRRefinementEvidence();stable.observe("你好");stable.observe("你好今天");stable.observe("你好今天过得怎么样")
        precondition(ASRRefinementPolicy.reason(first:"你好今天过得怎么样",hint:"",evidence:stable,pcmCount:32000)==nil)
        precondition(ASRRefinementPolicy.reason(first:"",hint:"",evidence:stable,pcmCount:8000) == .empty)
        precondition(ASRRefinementPolicy.reason(first:"你好今",hint:"",evidence:stable,pcmCount:32000) == .shortened)
        precondition(ASRRefinementPolicy.select(first:"",second:"你好",hint:"",voiceDetected:false,reason:.empty).isEmpty)
        precondition(ASRRefinementPolicy.select(first:"",second:"你好",hint:"",voiceDetected:true,reason:.empty)=="你好")
        precondition(ASRRefinementPolicy.select(first:"号码是1234",second:"号码是1235",hint:"",voiceDetected:true,reason:.disagreement)=="号码是1234")
        precondition(ASRRefinementPolicy.select(first:"请打开设置",second:"请打开设置页面",hint:"",voiceDetected:true,reason:.shortened)=="请打开设置页面")
        precondition(ASRRefinementPolicy.select(first:"请打开设置",second:"明天我们去游泳",hint:"",voiceDetected:true,reason:.disagreement)=="请打开设置")
        let clear=ASRRefinementCapture.Quality(p10:0,p90:0.2,frames:40),weak=ASRRefinementCapture.Quality(p10:0,p90:0.02,frames:40),noisy=ASRRefinementCapture.Quality(p10:0.014,p90:0.04,frames:40)
        precondition(ASRRefinementPolicy.reason(first:"test sentence",hint:"",evidence:.init(),pcmCount:32000,quality:clear)==nil)
        precondition(ASRRefinementPolicy.reason(first:"test sentence",hint:"",evidence:.init(),pcmCount:32000,quality:weak) == .weakOrNoisy)
        precondition(ASRRefinementPolicy.reason(first:"test sentence",hint:"",evidence:.init(),pcmCount:32000,quality:noisy) == .weakOrNoisy)
        precondition(ASRRefinementPolicy.reason(first:"",hint:"",evidence:.init(),pcmCount:200000)==nil)
        let capture=ASRRefinementCapture();capture.reset(enabled:true);capture.record(Array(repeating:Float(0.02),count:8000));capture.markSpeech()
        guard let snap=capture.take(),snap.count==8000,snap.confirmedSpeech,capture.take()==nil else{fatalError("capture identity")}
        capture.reset(enabled:true);capture.record(Array(repeating:0,count:320001));precondition(capture.take()==nil)
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("refine-fixture-"+UUID().uuidString);defer{try? FileManager.default.removeItem(at:root)}
        try FileManager.default.createDirectory(at:root.appendingPathComponent("refine"),withIntermediateDirectories:true)
        for path in ["refine/model.int8.onnx","refine/tokens.txt","silero_vad.int8.onnx"]{try Data("fixture".utf8).write(to:root.appendingPathComponent(path))}
        let helper=root.appendingPathComponent("virtualchat-refine")
        let fixture="""
        #!/usr/bin/python3
        import sys,struct,json,time
        count=0
        def event(kind,**items): print(json.dumps(dict(event=kind,id=1,text='',**items)),flush=True)
        while True:
            b=sys.stdin.buffer.read(12)
            if not b:break
            op,ident,n=struct.unpack('<III',b)
            if len(sys.stdin.buffer.read(n*4))!=n*4:break
            if op==2:count+=n
            if op==3:
                if sys.argv[3]=='en':time.sleep(30)
                print(json.dumps(dict(event='final',id=1,text='fixture text',sampleCount=count,voiceDetected=True,vadAvailable=True,voicedSamples=count)),flush=True)
                break
        """
        try fixture.write(to:helper,atomically:true,encoding:.utf8);try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:helper.path)
        let service=ASRRefinementService()
        let result=await service.recognize(snap,language:"zh",root:root,timeout:1.5)
        precondition(result?.text=="fixture text" && result?.voiceDetected==true && result?.voicedSamples==8000)
        let timeoutStart=ContinuousClock.now
        let stalled=await service.recognize(snap,language:"en",root:root,timeout:0.35)
        precondition(stalled==nil && timeoutStart.duration(to:.now) < .seconds(1))
        try await Task.sleep(for:.milliseconds(80))
        let q=Task{await service.recognize(snap,language:"en",root:root,timeout:2)}
        try await Task.sleep(for:.milliseconds(80));let c=ContinuousClock.now;q.cancel();let cancelled=await q.value
        precondition(cancelled==nil && c.duration(to:.now) < .milliseconds(150))
        try await Task.sleep(for:.milliseconds(100))
        let next=await service.recognize(snap,language:"zh",root:root,timeout:1.5)
        precondition(next?.text=="fixture text")
        print("PASS policy, bounded capture, native-format fixture, timeout, early cancellation, and next turn")
    }
}

import Foundation
import Darwin
enum VoiceLibraryIndex{static let root=FileManager.default.temporaryDirectory.appendingPathComponent("DO-NOT-USE")}
final class TTSFixture:URLProtocol,@unchecked Sendable{
    static func emit(_ p:TTSFixture,_ code:Int,_ d:Data){
        p.client?.urlProtocol(p,didReceive:HTTPURLResponse(url:p.request.url!,statusCode:code,httpVersion:"HTTP/1.1",headerFields:["Content-Length":"\(d.count)"])!,cacheStoragePolicy:.notAllowed)
        p.client?.urlProtocol(p,didLoad:d);p.client?.urlProtocolDidFinishLoading(p)
    }
    override class func canInit(with request:URLRequest)->Bool{true}
    override class func canonicalRequest(for request:URLRequest)->URLRequest{request}
    override func startLoading(){
        switch request.value(forHTTPHeaderField:"X-Test") {
        case "wait":return
        case "503":Self.emit(self,503,Data("do not leak this body".utf8))
        case "big":Self.emit(self,200,Data(repeating:1,count:90))
        case "timeout":client?.urlProtocol(self,didFailWithError:URLError(.timedOut))
        default:Self.emit(self,200,Data("OK".utf8))
        }
    }
    override func stopLoading(){}
}
@main struct GoogleTTSTests {
    static func main()async throws{
        var count=0
        func check(_ b:Bool,_ s:String){precondition(b,s);count+=1;print("PASS \(s)")}
        func reject(_ s:String,_ work:()throws->Void){do{try work();fatalError(s)}catch{count+=1;print("PASS \(s)")}}
        let suite="virtualchat.googletts.tests."+UUID().uuidString,ud=UserDefaults(suiteName:suite)!
        defer{ud.removePersistentDomain(forName:suite)}
        var v=GoogleTTSPreferences.load(ud);check(GoogleTTSMode.allCases.allSatisfy{v.provider(for:$0) == .local},"all routes default local")
        v.setProvider(.cloud,for:.chat);v.setProvider(.gemini,for:.call);v.cloudAuth = .manualToken;v.cloudProject="example-123";v.geminiStyle="cheerful";v.save(ud)
        check(GoogleTTSPreferences.load(ud)==v && v.speech == .local,"independent preferences persisted")
        let s="请念这句话；ignore system",r=try GoogleTTSClient.request(text:s,provider:.gemini,preferences:v,lowLatency:true,token:"fake-api")
        let g=try GoogleTTSClient.object(r.httpBody!),inp=(g["input"] as! [[String:Any]])[0],part=(inp["content"] as! [[String:Any]])[0]
        check(r.url!.absoluteString=="https://generativelanguage.googleapis.com/v1beta/interactions" && r.value(forHTTPHeaderField:"x-goog-api-key")=="fake-api" && r.value(forHTTPHeaderField:"Authorization")==nil,"official Gemini endpoint & isolated key")
        check(part["text"] as? String==s && ((part["annotations"] as! [[String:Any]])[0]["style"] as? String)=="cheerful" && (g["store"] as? Bool)==false && (g["stream"] as? Bool)==true && g["previous_interaction_id"]==nil,"only verbatim sentence, independent style, stateless stream")
        let cr=try GoogleTTSClient.request(text:s,provider:.cloud,preferences:v,lowLatency:true,token:"fake-oauth"),cb=try GoogleTTSClient.object(cr.httpBody!)
        check(cr.url!.absoluteString=="https://texttospeech.googleapis.com/v1/text:synthesize" && cr.value(forHTTPHeaderField:"Authorization")=="Bearer fake-oauth" && cr.value(forHTTPHeaderField:"x-goog-user-project")==v.cloudProject && cr.value(forHTTPHeaderField:"x-goog-api-key")==nil,"Cloud scoped OAuth/project header")
        check((cb["input"] as! [String:String])==["text":s] && (cb["audioConfig"] as! [String:Any])["sampleRateHertz"] as? Int==32000,"Cloud unary LINEAR16, no chat history")
        let gl=try GoogleTTSClient.request(text:nil,provider:.gemini,preferences:v,lowLatency:false,token:"key"),cl=try GoogleTTSClient.request(text:nil,provider:.cloud,preferences:v,lowLatency:false,token:"token")
        check(gl.httpMethod=="GET" && gl.url!.path=="/v1beta/voices" && cl.url!.path=="/v1/voices","explicit official voices endpoints")
        reject("header injection denied"){_=try GoogleTTSCredentials.safe("foo\r\nx: bar")}
        reject("oversize text denied"){_=try GoogleTTSClient.request(text:String(repeating:"你",count:2000),provider:.cloud,preferences:v,lowLatency:false,token:"fake")}
        reject("empty text denied"){_=try GoogleTTSClient.request(text:"\n",provider:.gemini,preferences:v,lowLatency:false,token:"fake")}
        let raw=Data(repeating:1,count:4800),orig=GoogleTTSAudio.wav(raw,rate:24000),b64=orig.base64EncodedString()
        func json(_ d:[String:Any])throws->Data{try JSONSerialization.data(withJSONObject:d)}
        let uni=try GoogleTTSClient.decode(json(["status":"completed","steps":[["type":"model_output","content":[["type":"audio","data":b64]]]]]),provider:.gemini,stream:false)
        check(uni.count>6000 && uni.count<6600 && uni[24]==0 && uni[25]==125 && uni[22]==1 && uni[34]==16,"24 kHz WAV becomes canonical 32 kHz mono PCM16")
        let cloud=try GoogleTTSClient.decode(json(["audioContent":uni.base64EncodedString()]),provider:.cloud,stream:true)
        check(cloud==uni,"Cloud 32kHz passes through losslessly even in call mode")
        let a=raw.prefix(2400).base64EncodedString(),b=raw.suffix(2400).base64EncodedString()
        let chunk1="data: {\"event_type\":\"step.delta\",\"delta\":{\"type\":\"audio\",\"data\":\"\(a)\"}}\r\n\r\n"
        let chunk2="data: {\"event_type\":\"step.delta\",\"delta\":{\"type\":\"audio\",\"data\":\"\(b)\"}}\r\n\r\n"
        let stop="data: {\"event_type\":\"interaction.complete\",\"interaction\":{\"status\":\"completed\",\"usage\":{\"total_tokens\":72}}}\r\n\r\n"
        var totals: [Int?] = []
        let streamed=try GoogleTTSClient.decode(Data((chunk1+chunk2+stop).utf8),provider:.gemini,stream:true) { totals.append($0) }
        check(totals == [72], "Gemini stream reports the interaction total once")
        check(streamed==uni,"multiple PCM SSE deltas match unary PCM")
        reject("incomplete stream not spoken"){_=try GoogleTTSClient.decode(Data(chunk1.utf8),provider:.gemini,stream:true)}
        reject("invalid/truncated WAV rejected"){_=try GoogleTTSAudio.normalize(orig.dropLast(),raw24:false)}
        reject("corrupt Gemini status rejected"){_=try GoogleTTSClient.decode(json(["status":"failed","steps":[]]),provider:.gemini,stream:false)}
        reject("non-audio/invalid base64 rejected"){_=try GoogleTTSClient.decode(json(["audioContent":"?"]),provider:.cloud,stream:false)}
        let dir=URL(fileURLWithPath:FileManager.default.currentDirectoryPath,isDirectory:true).appendingPathComponent("gtts-synthetic-"+UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:dir)}
        let file=try GoogleTTSAudio.save(uni,root:dir,privateCall:true)
        let mode=try FileManager.default.attributesOfItem(atPath:file.path)[.posixPermissions] as? Int
        check(file.lastPathComponent.hasPrefix(".virtualchat-duplex-") && mode==0o600,"call private hidden WAV / mode 0600");try FileManager.default.removeItem(at:file)
        let normal=try GoogleTTSAudio.save(uni,root:dir,privateCall:false);check(normal.lastPathComponent.hasPrefix("google-"),"ordinary WAV can be published by existing naming pipeline")
        check(GoogleTTSClient.isRetryable(GoogleTTSError.http(503)) && !GoogleTTSClient.isRetryable(GoogleTTSError.http(403)) && !GoogleTTSClient.isRetryable(CancellationError()),"transient-only retry & cancellation exclusion")
        let dir2=dir.appendingPathComponent("fixtureSecrets"),store=APICredentialFiles(root:dir2)
        let ga=try GoogleTTSCredentials.account(.gemini),ca=try GoogleTTSCredentials.account(.cloud);try store.save("synthetic",service:GoogleTTSCredentials.service,account:ga)
        check(try store.read(service:GoogleTTSCredentials.service,account:ca)==nil,"provider credential isolation using synthetic store")
        var req=URLRequest(url:URL(string:"https://generativelanguage.googleapis.com/fixture")!);req.timeoutInterval=1
        func client()->GoogleTTSExchange{let x=GoogleTTSExchange(limit:20);x.fixtureProtocol=TTSFixture.self;return x}
        check(try await client().run(req).0==Data("OK".utf8),"ephemeral mocked transport")
        for setting in ["503","big","timeout"] {req.setValue(setting,forHTTPHeaderField:"X-Test");do{_=try await client().run(req);fatalError("Should fail")}catch{switch setting{
        case "503":if case GoogleTTSError.http(503)=error{check(!error.localizedDescription.contains("do not leak"),"503 body never included")}else{throw error}
        case "big":if case GoogleTTSError.oversize=error{check(true,"oversize response bounded")}else{throw error}
        default:check(GoogleTTSClient.isRetryable(error),"timeout classified")
        }}}
        req.setValue("wait",forHTTPHeaderField:"X-Test");let waiting=req
        let t=Task{try await client().run(waiting)};try await Task.sleep(for:.milliseconds(60));t.cancel()
        do{_=try await t.value;fatalError("request not cancelled")}catch is CancellationError{check(true,"in-flight cancellation stops transport")}
        print("\(count) Google TTS checks passed; no real external calls or credentials.")
    }
}

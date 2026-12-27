import Foundation
import AVFoundation
import Darwin

enum GoogleTTSProvider:String,Codable,CaseIterable,Sendable {case local,gemini,cloud}
enum GoogleTTSMode:String,Codable,CaseIterable,Sendable {case chat,speech,call}
enum GoogleTTSCloudAuth:String,Codable,CaseIterable,Sendable {case adc,manualToken}

struct GoogleTTSPreferences:Codable,Equatable,Sendable {
    var chat:GoogleTTSProvider = .local, speech:GoogleTTSProvider = .local, call:GoogleTTSProvider = .local
    var geminiModel="gemini-3.8-flash-lite-tts",geminiVoice="Kore",geminiStyle=""
    var cloudProject="",cloudVoice="",cloudLanguage="cmn-CN"
    var cloudAuth:GoogleTTSCloudAuth = .adc
    private static let key="VirtualChat.GoogleTTS.preferences.v1"
    static func load(_ defaults:UserDefaults = .standard)->Self {
        guard let data=defaults.data(forKey:key),data.count<=8192,let value=try? JSONDecoder().decode(Self.self,from:data) else{return Self()}
        return value
    }
    func save(_ defaults:UserDefaults = .standard){if let data=try? JSONEncoder().encode(self),data.count<=8192 {defaults.set(data,forKey:Self.key)}}
    func provider(for mode:GoogleTTSMode)->GoogleTTSProvider {switch mode{case .chat:return chat;case .speech:return speech;case .call:return call}}
    mutating func setProvider(_ value:GoogleTTSProvider,for mode:GoogleTTSMode){switch mode{case .chat:chat=value;case .speech:speech=value;case .call:call=value}}
}
struct GoogleTTSVoice:Identifiable,Hashable,Sendable {let id:String;let displayName:String;let languageCodes:[String]}
enum GoogleTTSError:Error,LocalizedError {
    case configuration,credential,adc,invalidAudio,invalidResponse,oversize,http(Int),interrupted
    var errorDescription:String? {switch self{
    case .configuration:return "Google 语音配置不完整，或文本过长。"
    case .credential:return "Google 语音凭据缺失或无效。"
    case .adc:return "未取得本机 ADC 令牌。请检查 Google Cloud CLI 和 ADC 登录，或改用临时令牌。"
    case .invalidAudio:return "Google 返回的语音不是完整、受支持的 PCM 音频。"
    case .invalidResponse:return "Google 返回了无法识别的语音响应。"
    case .oversize:return "Google 语音响应超过安全大小限制。"
    case .interrupted:return "Google 语音流提前结束。"
    case let .http(n): return (n==401 || n==403) ? "Google 拒绝授权（\(n)）。请检查凭据、计费项目和 API 权限。" : "Google 语音请求失败（HTTP \(n)）。"
    }}
}
enum GoogleTTSCredentials {
    static let service="virtualchat.google-tts.v1"
    static func account(_ p:GoogleTTSProvider)throws->String {
        switch p{case .gemini:return "gemini.api-key.generativelanguage.googleapis.com";case .cloud:return "cloud.temporary-oauth.texttospeech.googleapis.com";case .local:throw GoogleTTSError.configuration}
    }
    static func read(_ p:GoogleTTSProvider)throws->String? {try APICredentialFiles.local.read(service:service,account:account(p))}
    static func hasCredential(_ p:GoogleTTSProvider)->Bool {((try? read(p)) ?? "").isEmpty == false}
    static func safe(_ token:String)throws->String{
        let s=token.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !s.isEmpty,s.utf8.count<=8192,s.utf8.allSatisfy({$0>=33 && $0<=126}) else{throw GoogleTTSError.credential};return s
    }
    static func save(_ value:String,for p:GoogleTTSProvider)throws {try APICredentialFiles.local.save(safe(value),service:service,account:account(p))}
    static func clear(_ p:GoogleTTSProvider)throws {try APICredentialFiles.local.remove(service:service,account:account(p))}
}
/// No shell, no arbitrary executable or user-supplied command; only invoked when Cloud ADC is opted into.
private actor GoogleTTSADC {
    static let shared=GoogleTTSADC()
    private var cached:(String,Date)?
    static func executable()->URL?{
        let fm=FileManager.default
        for path in ["/opt/homebrew/bin/gcloud","/usr/local/bin/gcloud",fm.homeDirectoryForCurrentUser.appendingPathComponent("google-cloud-sdk/bin/gcloud").path]{
            let url=URL(fileURLWithPath:path).resolvingSymlinksInPath()
            guard url.lastPathComponent=="gcloud",fm.isExecutableFile(atPath:url.path),
                  ["/opt/homebrew/","/usr/local/",fm.homeDirectoryForCurrentUser.appendingPathComponent("google-cloud-sdk").path+"/"].contains(where:url.path.hasPrefix) else{continue}
            var st=stat()
            guard lstat(url.path,&st)==0,(st.st_mode & S_IFMT)==S_IFREG,(st.st_uid==getuid() || st.st_uid==0),st.st_mode & 0o022 == 0 else{continue};return url
        };return nil
    }
    func access()async throws->String{
        try Task.checkCancellation()
        if let v=cached,v.1>Date(){return v.0}
        guard let url=Self.executable() else{throw GoogleTTSError.adc}
        let task=Process(),out=Pipe();task.executableURL=url;task.arguments=["auth","application-default","print-access-token","--quiet"]
        task.environment=["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"PATH":"/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin","CLOUDSDK_CORE_DISABLE_PROMPTS":"1"]
        task.standardInput=FileHandle.nullDevice;task.standardOutput=out;task.standardError=FileHandle.nullDevice
        do{try task.run()}catch{throw GoogleTTSError.adc}
        defer{if task.isRunning{task.terminate()};try? out.fileHandleForReading.close()}
        let clock=ContinuousClock(),deadline=clock.now.advanced(by:.seconds(6))
        while task.isRunning{try Task.checkCancellation();guard clock.now<deadline else{throw GoogleTTSError.adc};try await Task.sleep(for:.milliseconds(25))}
        guard task.terminationStatus==0,let data=try out.fileHandleForReading.read(upToCount:8193),data.count<=8192,let raw=String(data:data,encoding:.utf8) else{throw GoogleTTSError.adc}
        let token=try GoogleTTSCredentials.safe(raw);cached=(token,Date().addingTimeInterval(240));return token
    }
    func invalidate(){cached=nil}
}

/// A bounded ephemeral HTTPS exchange. Authorization is never forwarded across a redirect.
/// A dedicated serial delegate queue delivers chunks; one task owns one exchange.
final class GoogleTTSExchange:NSObject,URLSessionDataDelegate,@unchecked Sendable{
    let limit:Int;let lock=NSLock()
    var continuation:CheckedContinuation<(Data,HTTPURLResponse),Error>?
    var session:URLSession?;var task:URLSessionDataTask?;var cancelled=false
    var bytes=Data();var head:HTTPURLResponse?;var failure:Error?
    init(limit:Int){self.limit=limit}
#if GOOGLE_TTS_TEST
    var fixtureProtocol:AnyClass?
#endif
    func run(_ req:URLRequest)async throws->(Data,HTTPURLResponse){
        try Task.checkCancellation()
        return try await withTaskCancellationHandler{
            try await withCheckedThrowingContinuation{cont in
                lock.lock()
                if cancelled {lock.unlock();cont.resume(throwing:CancellationError());return}
                let c=URLSessionConfiguration.ephemeral;c.urlCache=nil;c.urlCredentialStorage=nil;c.httpCookieStorage=nil;c.httpShouldSetCookies=false
#if GOOGLE_TTS_TEST
                if let f=fixtureProtocol {c.protocolClasses=[f]}
#endif
                c.requestCachePolicy = .reloadIgnoringLocalCacheData;c.timeoutIntervalForRequest=req.timeoutInterval;c.timeoutIntervalForResource=req.timeoutInterval+3
                let s=URLSession(configuration:c,delegate:self,delegateQueue:nil);let t=s.dataTask(with:req)
                session=s;task=t;continuation=cont;t.resume();lock.unlock()
            }
        }onCancel:{self.lock.lock();self.cancelled=true;let t=self.task;self.lock.unlock();t?.cancel()}
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,completionHandler:@escaping(URLSession.ResponseDisposition)->Void){
        guard let r=response as? HTTPURLResponse,r.url?.scheme=="https",r.url?.host==dataTask.originalRequest?.url?.host else{failure=GoogleTTSError.invalidResponse;completionHandler(.cancel);return}
        head=r
        guard (200..<300).contains(r.statusCode) else{failure=GoogleTTSError.http(r.statusCode);completionHandler(.cancel);return}
        guard r.expectedContentLength<=Int64(limit) else{failure=GoogleTTSError.oversize;completionHandler(.cancel);return}
        completionHandler(.allow)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data){
        guard failure==nil else{return};guard data.count<=limit-bytes.count else{failure=GoogleTTSError.oversize;dataTask.cancel();return};bytes.append(data)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?){
        lock.lock();let c=continuation;continuation=nil;let stopped=cancelled;self.session=nil;self.task=nil;lock.unlock()
        session.invalidateAndCancel()
        if stopped {c?.resume(throwing:CancellationError())} else if let e=failure ?? error{c?.resume(throwing:e)}else if let h=head{c?.resume(returning:(bytes,h))}else{c?.resume(throwing:GoogleTTSError.invalidResponse)}
    }
}

/// Only uncompressed little-endian PCM16 is accepted; neither compressed codecs nor command-line decoders are invoked.
enum GoogleTTSAudio {
    static let maxPCM=12*1024*1024
    static func wav(_ pcm:Data,rate:Int,channels:Int=1)->Data{
        var d=Data()
        func tag(_ s:String){d.append(contentsOf:s.utf8)}
        func u16(_ n:Int){d.append(UInt8(n&255));d.append(UInt8((n>>8)&255))}
        func u32(_ n:Int){u16(n&65535);u16((n>>16)&65535)}
        tag("RIFF");u32(36+pcm.count);tag("WAVE");tag("fmt ");u32(16);u16(1);u16(channels);u32(rate);u32(rate*channels*2);u16(channels*2);u16(16);tag("data");u32(pcm.count);d.append(pcm);return d
    }
    static func normalize(_ data:Data,raw24:Bool)throws->Data{
        var rate=24000,channels=1;let samples:Data
        if raw24 {samples=data}
        else{
            func u16(_ i:Int)->Int{Int(data[i]) | (Int(data[i+1])<<8)}
            func u32(_ i:Int)->Int{u16(i)|(u16(i+2)<<16)}
            func tag(_ i:Int,_ s:String)->Bool{data[i..<i+4].elementsEqual(s.utf8)}
            guard data.count>=44,data.count<=maxPCM+65536,tag(0,"RIFF"),tag(8,"WAVE"),u32(4)==data.count-8 else{throw GoogleTTSError.invalidAudio}
            var p=12,fmt=false,slice:Range<Int>?
            while p+8<=data.count {
                let n=u32(p+4),a=p+8;guard n<=data.count-a else{throw GoogleTTSError.invalidAudio}
                if tag(p,"fmt "){
                    guard !fmt,n>=16,u16(a)==1,u16(a+14)==16 else{throw GoogleTTSError.invalidAudio}
                    channels=u16(a+2);rate=u32(a+4);guard [1,2].contains(channels),(8000...96000).contains(rate),u16(a+12)==2*channels,u32(a+8)==rate*2*channels else{throw GoogleTTSError.invalidAudio};fmt=true
                } else if tag(p,"data"){guard slice==nil else{throw GoogleTTSError.invalidAudio};slice=a..<a+n}
                p=a+n+(n&1)
            }
            guard p==data.count,fmt,let slice else{throw GoogleTTSError.invalidAudio};samples=data.subdata(in:slice)
        }
        guard !samples.isEmpty,samples.count<=maxPCM,samples.count%(channels*2)==0 else{throw GoogleTTSError.invalidAudio}
        let frames=samples.count/(channels*2),maxFrames=Int(ceil(Double(frames)*32000/Double(rate)))+256
        guard maxFrames<=maxPCM/2 else{throw GoogleTTSError.oversize}
        if rate==32000 && channels==1{return wav(samples,rate:32000)}
        guard let inf=AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:Double(rate),channels:AVAudioChannelCount(channels),interleaved:true),
              let outf=AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:32000,channels:1,interleaved:true),
              let con=AVAudioConverter(from:inf,to:outf),
              let ib=AVAudioPCMBuffer(pcmFormat:inf,frameCapacity:AVAudioFrameCount(frames)),
              let ob=AVAudioPCMBuffer(pcmFormat:outf,frameCapacity:AVAudioFrameCount(maxFrames)),
              let dest=ib.int16ChannelData?.pointee else{throw GoogleTTSError.invalidAudio}
        ib.frameLength=AVAudioFrameCount(frames)
        samples.copyBytes(to:UnsafeMutableRawBufferPointer(start:dest,count:samples.count))
        con.primeMethod = .none
        var supplied=false,err:NSError?
        let status=con.convert(to:ob,error:&err){_,state in
            if supplied {state.pointee = .endOfStream;return nil}
            supplied=true;state.pointee = .haveData;return ib
        }
        guard status != .error,err==nil,ob.frameLength>0,let p=ob.int16ChannelData?.pointee else{throw GoogleTTSError.invalidAudio}
        return wav(Data(bytes:p,count:Int(ob.frameLength)*2),rate:32000)
    }
    static func save(_ wav:Data,root:URL,privateCall:Bool)throws->URL {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let dir=open(root.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);guard dir>=0 else{throw CocoaError(.fileWriteNoPermission)};defer{close(dir)}
        var st=stat();guard fstat(dir,&st)==0,st.st_uid==getuid(),st.st_mode & 0o022==0 else{throw CocoaError(.fileWriteNoPermission)}
        let name=(privateCall ? ".virtualchat-duplex-" : "google-")+UUID().uuidString+".wav",fd=openat(dir,name,O_WRONLY|O_EXCL|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else{throw CocoaError(.fileWriteUnknown)};var keep=false
        defer{close(fd);if !keep{unlinkat(dir,name,0)}}
        try wav.withUnsafeBytes{raw in
            var i=0
            while i<raw.count{try Task.checkCancellation();let n=Darwin.write(fd,raw.baseAddress!.advanced(by:i),raw.count-i)
                if n<0 && errno==EINTR{continue};guard n>0 else{throw CocoaError(.fileWriteUnknown)};i+=n
            }
        }
        try Task.checkCancellation();keep=true;return root.appendingPathComponent(name)
    }
}
enum GoogleTTSClient {
    typealias Object=[String:Any]
    static let maxBody=18*1024*1024
    static func tokenID(_ s:String,limit:Int=128)->Bool { !s.isEmpty && s.utf8.count<=limit && s.utf8.allSatisfy{($0>=65 && $0<=90)||($0>=97 && $0<=122)||($0>=48 && $0<=57)||[45,46,95].contains($0)} }
    static func projectOK(_ s:String)->Bool {s.range(of:"^(?:[a-z][a-z0-9-]{4,28}[a-z0-9]|[0-9]{6,20})$",options:.regularExpression) != nil}
    static func valid(_ p:GoogleTTSProvider,_ v:GoogleTTSPreferences)->Bool{
        switch p{
        case .local:return true
        case .gemini:return ["gemini-3.8-flash-tts","gemini-3.8-flash-lite-tts"].contains(v.geminiModel) && tokenID(v.geminiVoice) && v.geminiStyle.utf8.count<=1024
        case .cloud:return projectOK(v.cloudProject) && tokenID(v.cloudLanguage,limit:35) && (v.cloudVoice.isEmpty || tokenID(v.cloudVoice))
        }
    }
    static func isConfigured(provider p:GoogleTTSProvider,preferences v:GoogleTTSPreferences)->Bool{
        guard valid(p,v) else{return false};if p == .local{return true}
        if p == .cloud && v.cloudAuth == .adc{return GoogleTTSADC.executable() != nil}
        return GoogleTTSCredentials.hasCredential(p)
    }
    static func isRetryable(_ e:Error)->Bool{
        if e is CancellationError{return false}
        if let e=e as? GoogleTTSError{switch e{case .http(let n):return n==408 || n==429 || (500..<600).contains(n);case .interrupted,.invalidAudio:return true;default:return false}}
        if let e=e as? URLError{return [.timedOut,.cannotConnectToHost,.cannotFindHost,.networkConnectionLost,.notConnectedToInternet,.dnsLookupFailed].contains(e.code)};return false
    }
    static func credential(_ p:GoogleTTSProvider,_ v:GoogleTTSPreferences)async throws->String{
        if p == .cloud && v.cloudAuth == .adc{return try await GoogleTTSADC.shared.access()}
        guard let k=try GoogleTTSCredentials.read(p) else{throw GoogleTTSError.credential};return try GoogleTTSCredentials.safe(k)
    }
    static func request(text:String?,provider p:GoogleTTSProvider,preferences v:GoogleTTSPreferences,lowLatency:Bool,token:String,page:String?=nil)throws->URLRequest{
        guard p != .local,valid(p,v) else{throw GoogleTTSError.configuration}
        let secret=try GoogleTTSCredentials.safe(token),g=p == .gemini
        let base=g ? "https://generativelanguage.googleapis.com/v1beta/" : "https://texttospeech.googleapis.com/v1/"
        var u=URLComponents(string:base+(text==nil ? "voices" : (g ? "interactions":"text:synthesize")))!
        if text==nil{
            var q=g ? [URLQueryItem(name:"type",value:"prebuilt"),URLQueryItem(name:"page_size",value:"50")] : [URLQueryItem(name:"languageCode",value:v.cloudLanguage)]
            if g,let page{q.append(URLQueryItem(name:"page_token",value:page))};u.queryItems=q
        }
        var r=URLRequest(url:u.url!);r.timeoutInterval=lowLatency ? 6:35
        r.setValue(g ? secret:"Bearer "+secret,forHTTPHeaderField:g ? "x-goog-api-key":"Authorization")
        if !g{r.setValue(v.cloudProject,forHTTPHeaderField:"x-goog-user-project")}
        guard let text else{return r}
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,text.utf8.count<=5000 else{throw GoogleTTSError.configuration}
        r.httpMethod="POST";r.setValue("application/json",forHTTPHeaderField:"Content-Type")
        r.setValue(g && lowLatency ? "text/event-stream":"application/json",forHTTPHeaderField:"Accept")
        let body:Object
        if g {
            var part:Object=["type":"text","text":text]
            if !v.geminiStyle.isEmpty{part["annotations"]=[["type":"speech_metadata","style":v.geminiStyle]]}
            body=["model":v.geminiModel,"input":[["type":"user_input","content":[part]]],"response_format":["type":"audio"],"generation_config":["speech_config":[["voice":v.geminiVoice]]],"stream":lowLatency,"store":false]
        }else{
            var voice:Object=["languageCode":v.cloudLanguage];if !v.cloudVoice.isEmpty{voice["name"]=v.cloudVoice}
            var b:Object=["input":["text":text],"voice":voice,"audioConfig":["audioEncoding":"LINEAR16","sampleRateHertz":32000]]
            if lowLatency && v.cloudVoice.contains("-Journey-"){b["advancedVoiceOptions"]=["lowLatencyJourneySynthesis":true]};body=b
        };r.httpBody=try JSONSerialization.data(withJSONObject:body);return r
    }
    static func object(_ data:Data)throws->Object{guard let x=(try? JSONSerialization.jsonObject(with:data)) as? Object else{throw GoogleTTSError.invalidResponse};return x}
    static func base64(_ a:Any?)throws->Data{
        guard let s=a as? String,!s.isEmpty,s.utf8.count<=maxBody,let d=Data(base64Encoded:s),!d.isEmpty,d.count<=GoogleTTSAudio.maxPCM+65536 else{throw GoogleTTSError.invalidAudio};return d
    }
    static func decode(_ data:Data,provider p:GoogleTTSProvider,stream:Bool, onUsage: (Int?) -> Void = { _ in })throws->Data {
        var usage = ResponseUsage()
        defer { onUsage(usage.total) }
        guard data.count<=maxBody else{throw GoogleTTSError.oversize}
        if p == .gemini && stream {
            guard let source=String(data:data,encoding:.utf8) else{throw GoogleTTSError.invalidResponse}
            var raw=Data(),done=false;var fields=[Substring]();var lineCount=0
            func flush()throws{
                if fields.isEmpty{return};let payload=fields.joined(separator:"\n");fields.removeAll(keepingCapacity:true)
                if payload=="[DONE]"{return}
                let o=try object(Data(payload.utf8)),type=o["event_type"] as? String
                if type=="error" || type=="interaction.failed" || o["error"] != nil{throw GoogleTTSError.invalidResponse}
                usage.read(o)
                if type=="interaction.complete"{
                    if let s=(o["interaction"] as? Object)?["status"] as? String,s != "completed"{throw GoogleTTSError.interrupted};done=true
                }
                if type=="step.delta",let delta=o["delta"] as? Object,delta["type"] as? String=="audio"{
                    guard !done else{throw GoogleTTSError.invalidResponse}
                    if let mime=delta["mime_type"] as? String,!mime.lowercased().hasPrefix("audio/l16") && !mime.lowercased().hasPrefix("audio/pcm"){throw GoogleTTSError.invalidAudio}
                    let d=try base64(delta["data"]);guard d.count<=GoogleTTSAudio.maxPCM-raw.count else{throw GoogleTTSError.oversize};raw.append(d)
                }
            }
            for line in source.split(omittingEmptySubsequences:false,whereSeparator:\.isNewline){
                lineCount+=1;if lineCount%32==0{try Task.checkCancellation()}
                if line.isEmpty{try flush()}else if line.hasPrefix("data:"){
                    var part=line.dropFirst(5);if part.first==" "{part=part.dropFirst()};fields.append(part)
                }
            }
            try flush();guard done else{throw GoogleTTSError.interrupted}
            return try GoogleTTSAudio.normalize(raw,raw24:true)
        }
        let o=try object(data);let a:Any?
        usage.read(o)
        if p == .cloud {a=o["audioContent"]}
        else {
            if let status=o["status"] as? String,status != "completed"{throw GoogleTTSError.interrupted}
            let parts=(o["steps"] as? [Object] ?? []).filter{$0["type"] as? String=="model_output"}.flatMap{$0["content"] as? [Object] ?? []}.filter{$0["type"] as? String=="audio"}
            guard parts.count==1 else{throw GoogleTTSError.invalidResponse};a=parts[0]["data"]
        }
        return try GoogleTTSAudio.normalize(base64(a),raw24:false)
    }
    static func perform(_ request:URLRequest,limit:Int,provider:GoogleTTSProvider,preferences:GoogleTTSPreferences)async throws->Data{
        do{return try await GoogleTTSExchange(limit:limit).run(request).0}
        catch GoogleTTSError.http(401){if provider == .cloud && preferences.cloudAuth == .adc{await GoogleTTSADC.shared.invalidate()};throw GoogleTTSError.http(401)}
    }
    static func synthesize(text:String,provider p:GoogleTTSProvider,preferences v:GoogleTTSPreferences,lowLatency:Bool,privateCall:Bool,mode:GoogleTTSMode = .speech)async throws->URL{
        try Task.checkCancellation();guard p != .local,valid(p,v),!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,text.utf8.count<=5000 else{throw GoogleTTSError.configuration}
        let key=try await credential(p,v);let r=try request(text:text,provider:p,preferences:v,lowLatency:lowLatency,token:key)
        let data=try await perform(r,limit:maxBody,provider:p,preferences:v);try Task.checkCancellation()
        let wav=try decode(data,provider:p,stream:lowLatency) { total in
            guard let url = r.url else { return }
            let feature: UsageFeature = mode == .chat ? .chatVoice : mode == .call ? .callVoice : .speech
            UsageReport(feature, url: url, model: p == .gemini ? v.geminiModel : "Cloud TTS", total: total).publish()
        }
        return try GoogleTTSAudio.save(wav,root:FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice/outputs",isDirectory:true),privateCall:privateCall)
    }
    static func listVoices(provider p:GoogleTTSProvider,preferences v:GoogleTTSPreferences)async throws->[GoogleTTSVoice]{
        guard p != .local else{return []};guard valid(p,v) else{throw GoogleTTSError.configuration}
        let token=try await credential(p,v);var result=[GoogleTTSVoice](),seen=Set<String>(),pages=Set<String>(),page:String?
        for _ in 0..<8{
            try Task.checkCancellation();let r=try request(text:nil,provider:p,preferences:v,lowLatency:false,token:token,page:page)
            let o=try object(try await perform(r,limit:1024*1024,provider:p,preferences:v))
            guard let rows=o["voices"] as? [Object] else{throw GoogleTTSError.invalidResponse}
            for row in rows{
                guard let id=row[p == .gemini ? "id":"name"] as? String,tokenID(id),seen.insert(id).inserted else{continue}
                let display=(row["display_name"] as? String).map{String($0.prefix(128))} ?? id
                let langs=(row["languageCodes"] as? [String]) ?? (row["language_code"] as? String).map{[$0]} ?? []
                result.append(GoogleTTSVoice(id:id,displayName:display,languageCodes:langs.filter{tokenID($0,limit:35)}))
            }
            guard p == .gemini,let next=o["next_page_token"] as? String,!next.isEmpty,next.utf8.count<2048,pages.insert(next).inserted else{break};page=next
        };return result
    }
}

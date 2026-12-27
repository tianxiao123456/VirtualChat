import Foundation
import Combine
import AppKit
import Darwin
import CryptoKit

private struct ChromeIssue: LocalizedError {
    var detail: String
    init(_ detail:String){self.detail=detail}
    var errorDescription:String?{detail}
}
private final class ChromeLocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
}

enum WorkSearchEngine:String,CaseIterable,Identifiable {
    case bing,duckDuckGo
    var id:String { rawValue }
    var displayName:String {self == .bing ? "Bing" : "DuckDuckGo"}
    var endpoint:String {self == .bing ? "https://www.bing.com/search" : "https://html.duckduckgo.com/html/"}
}

/// Only a child launched by this controller may be retired. TERM first for
/// Chromium profile cleanup; if still running after the deadline, kill exactly
/// that child (or its own isolated process group), never the user's Chrome.
private final class ChromeRetirement:@unchecked Sendable {
    let process:Process, directory:URL?, id=UUID()
    private let group=DispatchGroup()
    init(process:Process,directory:URL?,launched:Bool){
        self.process=process;self.directory=directory
        group.enter()
        if launched,process.isRunning{process.terminate()}
        if launched{
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+1.5){
                if process.isRunning{
                    let pid=process.processIdentifier
                    if getpgid(pid)==pid && getpgrp() != pid{_ = Darwin.kill(-pid,SIGKILL)}
                    else{_ = Darwin.kill(pid,SIGKILL)}
                }
            }
        }
        DispatchQueue.global(qos:.utility).async{[self] in
            if launched{process.waitUntilExit()}
            if let directory{try? FileManager.default.removeItem(at:directory)}
            group.leave()
        }
    }
    func notify(_ done:@escaping @Sendable()->Void){group.notify(queue:.global(qos:.utility),execute:done)}
    // App termination must wait for the already signalled isolated worker.
    func wait(){_=group.wait(timeout:.now()+2.5)}
}

/// Local-only controller. The model never receives a CDP endpoint, script evaluator or profile.
@MainActor final class WorkChrome: ObservableObject {
    @Published private(set) var isRunning=false
    @Published private(set) var runtimeDescription=""
    @Published private(set) var releasedForIdle=false
    @Published private(set) var operationActive=false
    @Published private(set) var lightweightEngineInstalled=WorkChrome.hasLightweightEngine
    private static var retiring:[UUID:ChromeRetirement]=[:]
    static var lightweightEnginePath: String {
#if arch(arm64)
        let arch="mac-arm64"
#else
        let arch="mac-x64"
#endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/VirtualChatCompanion/ChromiumRuntime/159.0.8154.112/chrome-headless-shell-"+arch+"/chrome-headless-shell").path
    }
    private static func safeOwnedPath(_ path:String, directory:Bool) -> Bool {
        var st=stat()
        guard lstat(path,&st)==0,st.st_uid==getuid(),st.st_mode & 0o022 == 0,
            st.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else{return false}
        return directory || FileManager.default.isExecutableFile(atPath:path)
    }
    static var hasLightweightEngine: Bool {
        let bin=URL(fileURLWithPath:lightweightEnginePath)
        guard safeOwnedPath(bin.path,directory:false) else{return false}
        var dir=bin.deletingLastPathComponent()
        for _ in 0..<6 {
            guard safeOwnedPath(dir.path,directory:true) else{return false}
            dir=dir.deletingLastPathComponent()
        }
        return true
    }
    private static func verifyLightweightEngine() throws {
        guard hasLightweightEngine else{throw ChromeIssue("独立 Chromium 组件权限或文件异常，请检查官方安装说明。")}
        let bin=URL(fileURLWithPath:lightweightEnginePath)
        let handle=try FileHandle(forReadingFrom:bin);defer{try? handle.close()}
        var hash=SHA256()
        while let chunk=try handle.read(upToCount:1024*1024), !chunk.isEmpty {hash.update(data:chunk)}
        let actual=hash.finalize().map{String(format:"%02x",$0)}.joined()
#if arch(arm64)
        let expected="c01383e99875e796823e462bc00809b55b04d0047abd57f0bfecd5364a7b58d1"
#else
        let receipt=bin.deletingLastPathComponent().appendingPathComponent("runtime-sha256.txt").path
        var st=stat()
        guard lstat(receipt,&st)==0,st.st_uid==getuid(),st.st_mode & 0o022==0,st.st_mode&S_IFMT==S_IFREG,st.st_size<256 else{throw ChromeIssue("缺少可信安装校验记录，请重新执行官方组件安装。")}
        let expected=try String(contentsOfFile:receipt,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
#endif
        guard actual==expected else{throw ChromeIssue("独立 Chromium 文件校验失败，请重新安装官方组件。")}
    }
    static let runtimeInstallURL="https://googlechromelabs.github.io/chrome-for-testing/"

    @Published private(set) var currentURL=""
    @Published var searchEngine:WorkSearchEngine = .bing
    private var process:Process?, directory:URL?, ws:URLSessionWebSocketTask?, session:URLSession?
    private var receiver:Task<Void,Never>?, expiry:[Int:Task<Void,Never>]=[:]
    private var pending:[Int:CheckedContinuation<[String:Any],Error>]=[:], sequence=0
    private var termination:NSObjectProtocol?, currentOrigin="", debugPort=0, generation=UUID()
    private var trail:[String]=[], actions:[String:(String,String,String,String)]=[:]
    private var allowedLocal=false
    private var launched=false
    private var loadedIDs:[String]=[]
    private var loadWaits:[String:CheckedContinuation<Void,Never>]=[:]
    private var loadTimeouts:[String:Task<Void,Never>]=[:]
    // Idle reclamation is opt-in for the long-lived work browser only.
    // A visited page can contain DOM state, form input, cookies or history;
    // never destroy or implicitly reload one merely because it is hidden.
    private let managesIdleResources:Bool
    private let idleDelay:Duration
    private var visiblePanels=Set<UUID>()
    private var workBusy=false
    private var activeOperations=0
    private var navigationAttempted=false
    private var idleTask:Task<Void,Never>?
    private var idleGeneration=UUID()
    init(managesIdleResources:Bool=false,idleDelay:Duration = .seconds(150)){
        self.managesIdleResources=managesIdleResources;self.idleDelay=idleDelay
        termination=NotificationCenter.default.addObserver(forName:NSApplication.willTerminateNotification,object:nil,queue:.main){[weak self] _ in MainActor.assumeIsolated{
            self?.stop()
            // Only run at actual application termination, not UI close.
            for retired in Self.retiring.values{retired.wait()}
        }}
    }
    deinit{
        if let termination{NotificationCenter.default.removeObserver(termination)}
        idleTask?.cancel();receiver?.cancel()
        expiry.values.forEach{$0.cancel()};loadTimeouts.values.forEach{$0.cancel()}
        ws?.cancel(with:.goingAway,reason:nil);session?.invalidateAndCancel()
        // A transient voice-discovery controller may disappear without an
        // explicit stop. Its process still belongs exclusively to this object.
        if let process{_ = ChromeRetirement(process:process,directory:directory,launched:launched)}
        else if let directory{try? FileManager.default.removeItem(at:directory)}
    }
    func panelDidAppear(_ id:UUID){visiblePanels.insert(id);refreshRuntimeAvailability();scheduleIdle()}
    func refreshRuntimeAvailability(){
        let found=Self.hasLightweightEngine
        if found != lightweightEngineInstalled{lightweightEngineInstalled=found}
    }
    /// Explicit memory pressure may reclaim only a never-navigated blank page.
    func trimIdleResources(){
        guard canReclaimEmptySession else{return}
        stop();releasedForIdle=true
    }
    func panelDidDisappear(_ id:UUID){visiblePanels.remove(id);scheduleIdle()}
    func setWorkBusy(_ value:Bool){guard workBusy != value else{return};workBusy=value;scheduleIdle()}
    private func beginOperation(){
        activeOperations+=1
        if !operationActive{operationActive=true}
        scheduleIdle()
    }
    private func endOperation(){
        activeOperations=max(0,activeOperations-1)
        if activeOperations==0{operationActive=false}
        scheduleIdle()
    }
    private var canReclaimEmptySession:Bool{
        managesIdleResources && isRunning && visiblePanels.isEmpty && !workBusy &&
        activeOperations==0 && pending.isEmpty && !navigationAttempted &&
        currentURL.isEmpty && trail.isEmpty
    }
    private func cancelIdle(){idleGeneration=UUID();idleTask?.cancel();idleTask=nil}
    private func scheduleIdle(){
        cancelIdle()
        guard canReclaimEmptySession else{return}
        let token=idleGeneration
        let delay=idleDelay
        idleTask=Task{[weak self] in
            do{try await Task.sleep(for:delay)}catch{return}
            guard let self,!Task.isCancelled,self.idleGeneration==token,self.canReclaimEmptySession else{return}
            self.stop()
            self.releasedForIdle=true
        }
    }
    private static let binary="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    func start() async throws {
        beginOperation();defer{endOperation()}
        if isRunning{return}
        refreshRuntimeAvailability()
        guard process == nil else{throw ChromeIssue("浏览器正在启动")}
        let installed=FileManager.default.fileExists(atPath:Self.lightweightEnginePath)
        if installed {try Self.verifyLightweightEngine()}
        let light=Self.hasLightweightEngine
        let engine=light ? Self.lightweightEnginePath : Self.binary
        guard FileManager.default.isExecutableFile(atPath:engine) else{throw ChromeIssue("缺少独立 Chromium 运行组件。请从官方 Chrome for Testing 获取 headless shell；若未安装，亦可使用应用程序内 Google Chrome 的隔离临时实例。")}
        runtimeDescription=light ? "独立 Chromium Headless Shell" : "Google Chrome（隔离临时实例，后备）"
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("virtualchat-chrome-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let p=Process(), runID=UUID(); generation=runID; directory=dir;process=p
        p.executableURL=URL(fileURLWithPath:engine)
        p.arguments=["--headless","--user-data-dir="+dir.path,"--remote-debugging-address=127.0.0.1","--remote-debugging-port=0","--no-first-run","--no-default-browser-check","--disable-background-networking","--disable-extensions","--disable-sync","--disable-component-update","--disable-breakpad","--disable-crash-reporter","--disable-default-apps","--disable-quic","--disable-notifications","--disable-features=Translate,MediaRouter,OptimizationHints,AutofillServerCommunication","--password-store=basic","--window-size=1152,768","--mute-audio","about:blank"]
        p.environment=["HOME":dir.path,"TMPDIR":dir.path,"PATH":"/usr/bin:/bin"]
        p.standardError=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice
        p.terminationHandler={ [weak self] _ in Task{@MainActor in if self?.generation==runID{self?.stop()}} }
        let cfg=URLSessionConfiguration.ephemeral;cfg.httpShouldSetCookies=false;cfg.urlCache=nil;cfg.urlCredentialStorage=nil;cfg.timeoutIntervalForRequest=8;cfg.connectionProxyDictionary=["HTTPEnable":false,"HTTPSEnable":false,"SOCKSEnable":false]
        let net=URLSession(configuration:cfg,delegate:ChromeLocalOnly(),delegateQueue:nil);session=net
        do {
            try p.run();launched=true
            var socketURL:URL?
            for _ in 0..<120 {
                try Task.checkCancellation()
                guard p.isRunning, generation==runID else{throw ChromeIssue("Chrome 已退出")}
                if let portText=try? String(contentsOf:dir.appendingPathComponent("DevToolsActivePort"),encoding:.utf8).split(separator:"\n").first,let port=Int(portText), (1...65535).contains(port),
                   let endpoint=URL(string:"http://127.0.0.1:\(port)/json/list"),
                   let (data,_)=try? await net.data(from:endpoint),data.count<1_000_000,
                   let rows=try? JSONSerialization.jsonObject(with:data) as? [[String:Any]],
                   let row=rows.first(where:{$0["type"] as? String=="page" && $0["url"] as? String=="about:blank"}),
                   let raw=row["webSocketDebuggerUrl"] as? String,let url=URL(string:raw),url.scheme=="ws",url.host=="127.0.0.1",url.port==port,url.path.hasPrefix("/devtools/page/") {socketURL=url;debugPort=port;break}
                try await Task.sleep(nanoseconds:75_000_000)
            }
            guard let socketURL,generation==runID else{throw ChromeIssue("无法连接专用 Chrome 会话")}
            let sock=net.webSocketTask(with:socketURL);sock.maximumMessageSize=8_388_608;ws=sock;sock.resume()
            receiver=Task{[weak self] in
                do{while !Task.isCancelled {
                    let m=try await sock.receive();guard let self,self.generation==runID else{return}
                    let d:Data;switch m{case .string(let s):d=Data(s.utf8);case .data(let v):d=v;@unknown default:continue}
                    if let msg=try JSONSerialization.jsonObject(with:d) as? [String:Any]{self.receive(msg)}
                }}catch{if self?.generation==runID{self?.stop()}}
            }
            _=try await rpc("Page.enable")
            _=try await rpc("Page.setLifecycleEventsEnabled",["enabled":true])
            _=try await rpc("Page.setDownloadBehavior",["behavior":"deny"])
            _=try await rpc("Emulation.setScriptExecutionDisabled",["value":true])
            _=try await rpc("Fetch.enable",["patterns":[["urlPattern":"*","requestStage":"Request"]]])
            releasedForIdle=false;isRunning=true
        } catch{if generation==runID{stop()};throw error}
    }
    func stop(){
        cancelIdle();releasedForIdle=false;navigationAttempted=false
        generation=UUID();receiver?.cancel();receiver=nil;ws?.cancel(with:.goingAway,reason:nil);ws=nil
        session?.invalidateAndCancel();session=nil
        let waits=pending;pending.removeAll();expiry.values.forEach{$0.cancel()};expiry.removeAll()
        waits.values.forEach{$0.resume(throwing:ChromeIssue("Chrome 会话已结束"))}
        let loading=loadWaits;loadWaits.removeAll()
        loadTimeouts.values.forEach{$0.cancel()};loadTimeouts.removeAll()
        loading.values.forEach{$0.resume()};loadedIDs=[]
        let p=process;process=nil
        let didLaunch=launched;launched=false
        if let p {
            let retired=ChromeRetirement(process:p,directory:directory,launched:didLaunch)
            Self.retiring[retired.id]=retired
            let id=retired.id
            retired.notify{Task{@MainActor in Self.retiring.removeValue(forKey:id)}}
        }else if let dir=directory{try? FileManager.default.removeItem(at:dir)}
        directory=nil;isRunning=false;runtimeDescription="";currentURL="";currentOrigin="";allowedLocal=false;debugPort=0;trail=[];actions=[:]
    }
    private func rpc(_ method:String,_ params:[String:Any]=[:]) async throws->[String:Any] {
        guard let socket=ws else{throw ChromeIssue("请先开启工作区浏览器")}
        try Task.checkCancellation();sequence+=1;let id=sequence
        let data=try JSONSerialization.data(withJSONObject:["id":id,"method":method,"params":params])
        let message=String(decoding:data,as:UTF8.self)
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation{cont in
                pending[id]=cont
                expiry[id]=Task{[weak self] in do{try await Task.sleep(nanoseconds:method=="Page.navigate" ? 45_000_000_000 : 8_000_000_000);self?.fail(id)}catch{}}
                Task{[weak self] in do{try await socket.send(.string(message))}catch{self?.fail(id)}}
            }
        },onCancel:{Task{@MainActor [weak self] in self?.fail(id)}})
    }
    private func fail(_ id:Int){expiry.removeValue(forKey:id)?.cancel();pending.removeValue(forKey:id)?.resume(throwing:ChromeIssue("操作取消、超时或连接中断"))}
    private func receive(_ msg:[String:Any]){
        if let id=msg["id"] as? Int{
            expiry.removeValue(forKey:id)?.cancel()
            guard let c=pending.removeValue(forKey:id) else{return}
            if let result=msg["result"] as? [String:Any]{c.resume(returning:result)}else{c.resume(throwing:ChromeIssue("Chrome 未执行此操作"))};return
        }
        if msg["method"] as? String=="Page.lifecycleEvent",let params=msg["params"] as? [String:Any],params["name"] as? String=="load",let loader=params["loaderId"] as? String {
            loadedIDs.append(loader)
            if loadedIDs.count>32{loadedIDs.removeFirst(loadedIDs.count-32)}
            finishLoad(loader);return
        }
        guard msg["method"] as? String=="Fetch.requestPaused",let args=msg["params"] as? [String:Any],let request=args["request"] as? [String:Any],let raw=request["url"] as? String,let id=args["requestId"] as? String else{return}
        let type=args["resourceType"] as? String ?? ""
        let allow=(try? validated(raw,local:allowedLocal)).map{origin($0)==currentOrigin}==true && ["Document","Stylesheet","Image","Font"].contains(type) && request["method"] as? String=="GET"
        let runID=generation
        Task{[weak self] in guard let self,self.generation==runID else{return};do{
            if allow{_=try await self.rpc("Fetch.continueRequest",["requestId":id])}else{_=try await self.rpc("Fetch.failRequest",["requestId":id,"errorReason":"BlockedByClient"])}
        }catch{}}
    }
    private func finishLoad(_ loader:String){
        loadTimeouts.removeValue(forKey:loader)?.cancel()
        loadWaits.removeValue(forKey:loader)?.resume()
    }
    private func waitForLoad(_ loader:String) async{
        guard !loadedIDs.contains(loader),!Task.isCancelled else{return}
        await withTaskCancellationHandler(operation:{
            await withCheckedContinuation{(c:CheckedContinuation<Void,Never>) in
                if loadedIDs.contains(loader)||Task.isCancelled{c.resume();return}
                finishLoad(loader)
                loadWaits[loader]=c
                loadTimeouts[loader]=Task{[weak self] in
                    do{try await Task.sleep(for:.seconds(2))}catch{return}
                    self?.finishLoad(loader)
                }
            }
        },onCancel:{Task{@MainActor [weak self] in self?.finishLoad(loader)}})
    }
    private func origin(_ u:URL)->String{"\(u.scheme ?? "")://\(u.host ?? ""):\(u.port ?? (u.scheme=="https" ? 443 : 80))"}
    private func validated(_ raw:String,local:Bool)throws->URL{
        guard raw.utf8.count<=4096,!raw.contains("\\"),let u=URL(string:raw),["http","https"].contains(u.scheme?.lowercased() ?? ""),let h=u.host?.lowercased(),u.user==nil,u.password==nil,u.port != debugPort || debugPort==0 else{throw ChromeIssue("仅允许不含凭据的 HTTP/HTTPS 网页")}
        if local && ["localhost","127.0.0.1","[::1]","::1"].contains(h){return u}
        guard h.range(of:"^[a-z0-9-]+(\\.[a-z0-9-]+)*\\.[a-z]{2,63}$",options:.regularExpression) != nil,!["localhost","local","internal","lan","home","test","invalid"].contains(String(h.split(separator:".").last ?? "")),u.port==nil || [80,443].contains(u.port!) else{throw ChromeIssue("不可访问内网地址或非标准端口")}
        return u
    }
    func navigate(url:String,allowLoopback:Bool=false) async throws{
        beginOperation();defer{endOperation()}
        let u=try validated(url,local:allowLoopback)
        guard isRunning else{throw ChromeIssue("请先启动专用 Chrome")}
        // Once any real navigation has been attempted, retain this process
        // until explicit Stop, even if the first load fails or is interrupted.
        navigationAttempted=true
        allowedLocal=allowLoopback;currentOrigin=origin(u);actions.removeAll()
        let runID=generation
        let res: [String:Any]
        do {res=try await rpc("Page.navigate",["url":u.absoluteString])}
        catch { if generation==runID{_=try? await rpc("Page.stopLoading")};throw ChromeIssue("网页连接超时或取消。请检查网络、系统代理及目标站点可用性。") }
        guard generation==runID,isRunning else{throw ChromeIssue("Chrome 会话已结束")}
        if res["errorText"] != nil || res["isDownload"] as? Bool==true{throw ChromeIssue("页面被拦截或无法打开：" + (res["errorText"] as? String ?? "下载已禁用"))}
        currentURL=u.absoluteString;if trail.last != currentURL{trail.append(currentURL)}
        if let loader=res["loaderId"] as? String {await waitForLoad(loader)}
        try Task.checkCancellation()
        guard generation==runID,isRunning else{throw ChromeIssue("Chrome 会话已结束")}
    }
    func search(query:String) async throws{
        let s=query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !s.isEmpty,s.count<=300 else{throw ChromeIssue("搜索文本为空或过长")}
        var c=URLComponents(string:searchEngine.endpoint)!;c.queryItems=[URLQueryItem(name:"q",value:s)]
        try await navigate(url:c.url!.absoluteString)
    }
    private func evaluate(_ expr:String) async throws->Any{
        let v=try await rpc("Runtime.evaluate",["expression":expr,"returnByValue":true,"timeout":1500,"userGesture":false])
        guard v["exceptionDetails"]==nil,let result=v["result"] as? [String:Any],let value=result["value"] else{throw ChromeIssue("网页内容不可读取")};return value
    }
    private static let extract=#"""
    (()=>{const visible=e=>{let r=e.getBoundingClientRect();return r.width>0&&r.height>0&&getComputedStyle(e).visibility!=='hidden'},els=Array.from(document.querySelectorAll('a[href]:not([download]),input[type="search"]')).slice(0,500);
    const items=els.map((e,i)=>({i:i,t:e.tagName==='A'?'link':'search',label:(e.innerText||e.getAttribute('aria-label')||e.placeholder||'搜索框').trim().slice(0,100),href:e.tagName==='A'?e.href:''})).filter(o=>visible(els[o.i])).slice(0,80);
    return {url:location.href,title:document.title.slice(0,200),text:(document.body?.innerText||'').slice(0,4500),items,sensitive:!!document.querySelector('input[type=password],input[autocomplete^="cc-"],input[autocomplete="one-time-code"]')};})()
    """#
    private func page() async throws->[String:Any]{
        guard !currentURL.isEmpty,let obj=try await evaluate(Self.extract) as? [String:Any],let raw=obj["url"] as? String,let u=try? validated(raw,local:allowedLocal),origin(u)==currentOrigin,obj["sensitive"] as? Bool==false else{throw ChromeIssue("登录、支付或未授权网页不可操作")};return obj
    }
    func snapshot() async throws -> String {
        beginOperation();defer{endOperation()}
        let obj=try await page();actions=[:];let token=String(UUID().uuidString.prefix(6))
        var lines=[obj["title"] as? String ?? "",obj["text"] as? String ?? ""]
        for item in obj["items"] as? [[String:Any]] ?? [] {
            guard let ix=item["i"] as? Int,let t=item["t"] as? String,let label=item["label"] as? String else{continue}
            let href=item["href"] as? String ?? ""
            if t=="link" && (try? validated(href,local:allowedLocal))==nil{continue}
            let key="\(token)-\(ix)";actions[key]=(t,href,obj["url"] as? String ?? "",label);lines.append("[\(key)] \(t) · \(label)")
        };return lines.joined(separator:"\n")
    }
    private func linkDestination(_ raw:String)->String {
        guard let u=URL(string:raw),let host=u.host?.lowercased(),let components=URLComponents(url:u,resolvingAgainstBaseURL:false) else{return raw}
        if ["duckduckgo.com","html.duckduckgo.com"].contains(host),u.path=="/l/",
           let destination=components.queryItems?.first(where:{$0.name=="uddg"})?.value,
           (try? validated(destination,local:false)) != nil {return destination}
        if ["bing.com","www.bing.com"].contains(host),u.path=="/ck/a",
           let encoded=components.queryItems?.first(where:{$0.name=="u"})?.value,encoded.hasPrefix("a1") {
            var b64=String(encoded.dropFirst(2)).replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
            b64 += String(repeating:"=",count:(4-b64.count%4)%4)
            if let data=Data(base64Encoded:b64),let destination=String(data:data,encoding:.utf8),
                (try? validated(destination,local:false)) != nil {return destination}
        }
        return raw
    }
    func voiceSearchLinks() async throws->[VoiceSearchLink]{
        beginOperation();defer{endOperation()}
        _=try await page()
        let expr=#"""
        (()=>Array.from(document.querySelectorAll('#b_results .b_algo h2 a[href],a.result__a[href],.result__title a[href]')).slice(0,30).map(e=>({title:(e.innerText||e.title||'').trim().slice(0,180),url:e.href})))()
        """#
        guard let raw=try await evaluate(expr) as? [[String:Any]] else{return []}
        return VoiceDiscoveryRules.unique(raw.compactMap{row in
            guard let t=row["title"] as? String,let u=row["url"] as? String else{return nil}
            return VoiceSearchLink(title:t,url:linkDestination(u))
        })
    }
    func voiceDownloadLinks() async throws->[VoiceSearchLink]{
        beginOperation();defer{endOperation()}
        _=try await page()
        let expr=#"""
        (()=>Array.from(document.querySelectorAll('a[href]')).slice(0,500).map(e=>({title:(e.innerText||e.title||e.getAttribute('aria-label')||'').trim().slice(0,180),url:e.href})))()
        """#
        guard let raw=try await evaluate(expr) as? [[String:Any]] else{return []}
        return VoiceDiscoveryRules.unique(raw.compactMap{row in
            guard let t=row["title"] as? String,let u=row["url"] as? String,let parsed=URL(string:u) else{return nil}
            return VoiceSearchLink(title:t.isEmpty ? parsed.lastPathComponent:t,url:linkDestination(u))
        }).filter(VoiceDiscoveryRules.direct)
    }
    func elementSummary(elementID:String) throws -> String {
        guard let a=actions[elementID] else{throw ChromeIssue("元素已过期，请刷新摘要")}
        return "\(a.0) · \(a.3) · \(a.0=="link" ? linkDestination(a.1) : a.2)"
    }
    private func action(_ id:String,kind:String) async throws->(Int,String){
        guard let a=actions[id],a.0==kind,let ix=Int(id.split(separator:"-").last ?? "") else{throw ChromeIssue("请刷新网页摘要后选择有效元素")}
        let o=try await page();guard o["url"] as? String==a.2,(o["items"] as? [[String:Any]])?.contains(where:{$0["i"] as? Int==ix && $0["t"] as? String==kind && ($0["href"] as? String ?? "")==a.1})==true else{throw ChromeIssue("页面已变动，请刷新摘要")};return(ix,a.1)
    }
    func click(elementID:String) async throws{beginOperation();defer{endOperation()};let (_,href)=try await action(elementID,kind:"link");let dest=linkDestination(href);try await navigate(url:dest,allowLoopback:allowedLocal && URL(string:dest).map{origin($0)==currentOrigin}==true)}
    func typeText(elementID:String,text:String) async throws{
        beginOperation();defer{endOperation()}
        guard !text.isEmpty,text.count<=300,!text.contains("\n"),text.range(of:"(?i)(sk-|bearer |-----BEGIN |password=|token=|api[_-]?key=)|(?:[0-9][ -]?){13,19}",options:.regularExpression)==nil else{throw ChromeIssue("仅可填写普通搜索词")}
        let (ix,_)=try await action(elementID,kind:"search")
        let val=String(decoding:try JSONEncoder().encode(text),as:UTF8.self)
        let ok=try await evaluate("(()=>{let e=document.querySelectorAll('a[href]:not([download]),input[type=search]')[\(ix)];if(!e||e.type!=='search'||e.disabled||e.readOnly||/(password|card|otp|token|secret|密码|支付)/i.test([e.name,e.id,e.placeholder,e.autocomplete].join(' ')))return false;e.value=\(val);return true})()")
        guard ok as? Bool==true else{throw ChromeIssue("只能填写非敏感搜索框")}
    }
    func screenshot() async throws->Data{beginOperation();defer{endOperation()};_=try await page();let r=try await rpc("Page.captureScreenshot",["format":"jpeg","quality":78,"captureBeyondViewport":false]);guard let v=r["data"] as? String,v.utf8.count<6_000_000,let d=Data(base64Encoded:v) else{throw ChromeIssue("无法生成截图")};return d}
    func back() async throws{guard trail.count>1 else{throw ChromeIssue("没有上一页")};let dest=trail[trail.count-2];let local=allowedLocal && URL(string:dest).map{origin($0)==currentOrigin}==true;trail.removeLast();try await navigate(url:dest,allowLoopback:local)}
    func reload() async throws{try await navigate(url:currentURL,allowLoopback:allowedLocal)}
}

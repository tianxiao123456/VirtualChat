import Foundation

/// Official Hugging Face Hub model metadata. Separate from search engine pages:
/// no access token, no model code execution, no guessing download locations.
enum VoiceHubDiscovery {
    private final class NoRedirect:NSObject,URLSessionTaskDelegate {
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
    }
    private static func fetch(_ url:URL) async throws -> Any {
        guard url.host=="huggingface.co",url.scheme=="https" else{throw VoiceDiscoveryError.message("模型平台地址无效")}
        let config=URLSessionConfiguration.ephemeral;config.httpShouldSetCookies=false;config.urlCredentialStorage=nil;config.timeoutIntervalForRequest=12;config.timeoutIntervalForResource=18
        let session=URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil);defer{session.invalidateAndCancel()}
        let (stream,response)=try await session.bytes(from:url)
        guard let http=response as? HTTPURLResponse,http.statusCode==200,response.expectedContentLength<2_000_000 else{throw VoiceDiscoveryError.message("模型平台暂不可用")}
        var data=Data();for try await byte in stream{if data.count>=2_000_000{throw VoiceDiscoveryError.message("模型平台返回过多数据")};data.append(byte)}
        return try JSONSerialization.jsonObject(with:data)
    }
    static func validRepo(_ raw:String)->Bool {
        let parts=raw.split(separator:"/",omittingEmptySubsequences:false)
        return parts.count==2 && parts.allSatisfy{!$0.hasPrefix(".") && !$0.hasSuffix(".") && $0.range(of:#"^[A-Za-z0-9_.-]{1,96}$"#,options:.regularExpression) != nil}
    }
    static func isGated(_ entry:[String:Any])->Bool {
        guard let value=entry["gated"] else{return false}
        if let b=value as? Bool{return b}
        return true
    }
    static func modelLinks(_ response:Any)->[VoiceSearchLink]{
        guard let rows=response as? [[String:Any]] else{return []}
        return rows.compactMap{row in
            guard let id=(row["modelId"] ?? row["id"]) as? String,validRepo(id),row["private"] as? Bool != true,!isGated(row) else{return nil}
            let tags=row["tags"] as? [String] ?? []
            let signal=(id+" "+tags.joined(separator:" ")).lowercased()
            guard signal.contains("rvc") || signal.contains("sovits") || signal.contains("voice-conversion") else{return nil}
            return .init(title:id,url:"https://huggingface.co/"+id)
        }
    }
    static func search(_ term:String) async throws->[VoiceSearchLink] {
        var c=URLComponents(string:"https://huggingface.co/api/models")!
        c.queryItems=[.init(name:"search",value:String(term.prefix(180))),.init(name:"limit",value:"30"),.init(name:"full",value:"true")]
        return modelLinks(try await fetch(c.url!))
    }
    static func directLink(source:VoiceSearchLink,metadata:Any)->VoiceSearchLink?{
        guard let u=URL(string:source.url),u.host=="huggingface.co",
              let repo=Optional(u.path.split(separator:"/").prefix(2).map(String.init).joined(separator:"/")),validRepo(repo),!["spaces","datasets","models"].contains(repo.split(separator:"/").first.map(String.init) ?? ""),
              let dict=metadata as? [String:Any],dict["private"] as? Bool != true,!isGated(dict),
              let sha=dict["sha"] as? String,sha.range(of:#"^[A-Fa-f0-9]{40}$"#,options:.regularExpression) != nil else{return nil}
        let files=(dict["siblings"] as? [[String:Any]] ?? []).compactMap{$0["rfilename"] as? String}.filter{!$0.hasPrefix("/") && !$0.contains("\\") && !$0.split(separator:"/").contains(where:{$0.hasPrefix(".")})}
        let zips=files.filter{$0.lowercased().hasSuffix(".zip")}
        let pths=files.filter{$0.lowercased().hasSuffix(".pth")}
        let hasGPT=files.contains{$0.lowercased().hasSuffix(".ckpt")}
        let name:String
        if zips.count==1{name=zips[0]}
        else if !hasGPT,pths.count==1{name=pths[0]}
        else{return nil}
        var c=URLComponents(string:"https://huggingface.co")!
        c.path="/"+repo+"/resolve/"+sha+"/"+name
        guard let url=c.url else{return nil}
        let link=VoiceSearchLink(title:(name as NSString).lastPathComponent,url:url.absoluteString)
        return VoiceDiscoveryRules.direct(link) ? link:nil
    }
    static func download(source:VoiceSearchLink) async throws -> VoiceSearchLink? {
        guard let url=URL(string:source.url),url.host=="huggingface.co" else{return nil}
        let repo=url.path.split(separator:"/").prefix(2).map(String.init).joined(separator:"/")
        guard validRepo(repo) else{return nil}
        let api=URL(string:"https://huggingface.co/api/models/"+repo)!
        return directLink(source:source,metadata:try await fetch(api))
    }
}

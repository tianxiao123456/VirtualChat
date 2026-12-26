import Foundation

struct VoiceSearchLink:Codable,Equatable,Identifiable,Sendable {
    var id:String{url}
    let title:String
    let url:String
}
struct VoiceDiscoveryResult:Identifiable,Equatable,Sendable {
    let source:VoiceSearchLink
    var download:VoiceSearchLink?
    var id:String{source.id}
}
enum VoiceDiscoveryError:LocalizedError {
    case message(String)
    var errorDescription:String?{if case .message(let value)=self{return value};return nil}
}
enum VoiceDiscoveryRules {
    static let maximumBytes:Int64=512*1024*1024
    static func query(_ term:String,international:Bool)->String{
        String(term.trimmingCharacters(in:.whitespacesAndNewlines).prefix(180))+(international ? " GPT-SoVITS RVC voice model download":" GPT-SoVITS RVC 声库 模型 下载")
    }
    static func browserURL(_ term:String)->URL?{
        guard !term.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return nil}
        var c=URLComponents(string:"https://www.bing.com/search")!
        c.queryItems=[.init(name:"q",value:query(term,international:false))]
        return c.url
    }
    static func publicURL(_ raw:String)->URL?{
        guard raw.utf8.count<=2048,let c=URLComponents(string:raw),let host=c.host?.lowercased(),
              c.scheme=="https",c.user==nil,c.password==nil,c.port==nil,
              host.range(of:#"^[a-z0-9-]+(\.[a-z0-9-]+)+$"#,options:.regularExpression) != nil,
              let tld=host.split(separator:".").last,tld.allSatisfy({$0.isLetter}),!["local","internal","lan","home","test","invalid"].contains(tld.lowercased()),
              !(c.queryItems ?? []).contains(where:{ item in let key=item.name.lowercased();return ["token","key","auth","signature","password","secret","credential","x-amz","access"].contains(where:{key.contains($0)}) }) else{return nil}
        return c.url
    }
    static func downloadHost(_ url:URL)->Bool{
        guard let host=url.host?.lowercased(),url.scheme=="https",url.user==nil,url.password==nil,url.port==nil else{return false}
        return ["huggingface.co","github.com","release-assets.githubusercontent.com","objects.githubusercontent.com","cdn-lfs.huggingface.co","cdn-lfs-us-1.huggingface.co","cdn-lfs.hf.co","cdn-lfs-us-1.hf.co","cas-bridge.xethub.hf.co","modelscope.cn","www.modelscope.cn"].contains(host)
    }
    static func direct(_ link:VoiceSearchLink)->Bool{
        guard let u=publicURL(link.url),downloadHost(u),["zip","pth"].contains(u.pathExtension.lowercased()) else{return false}
        let host=u.host ?? ""
        return (host=="huggingface.co" && u.path.contains("/resolve/")) ||
               (host=="github.com" && u.path.contains("/releases/download/")) ||
               ["release-assets.githubusercontent.com","objects.githubusercontent.com"].contains(host) ||
               (host.contains("modelscope.cn") && u.path.contains("/resolve/"))
    }
    static func unique(_ items:[VoiceSearchLink])->[VoiceSearchLink]{
        var seen=Set<String>()
        return items.filter{publicURL($0.url) != nil && !$0.title.isEmpty && seen.insert($0.url).inserted}
    }
    static func ranked(_ raw:String,items:[VoiceSearchLink])->[VoiceSearchLink]{
        let clean=raw.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"` ` `",with:"```")
        let json=clean.hasPrefix("```") ? clean.split(separator:"\n").dropFirst().dropLast().joined(separator:"\n"):clean
        guard let obj=(try? JSONSerialization.jsonObject(with:Data(json.utf8))) as? [String:Any],let ids=obj["ids"] as? [Int] else{return []}
        var seen=Set<Int>()
        return Array(ids.filter{items.indices.contains($0) && seen.insert($0).inserted}.prefix(5)).map{items[$0]}
    }
}

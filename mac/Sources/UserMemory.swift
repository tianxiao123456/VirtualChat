import Foundation
import SwiftUI

enum UserMemoryCategory: String, Codable, CaseIterable {
    case correction="更新与更正", preference="偏好与约束", identity="自我描述", decision="决定与约定", project="项目与进行中事项", goal="目标与计划", fact="用户陈述", outcome="助手曾报告的结果"
    var priority:Int {
        switch self {
        case .correction:return 8
        case .preference:return 7
        case .identity:return 6
        case .decision:return 5
        case .project:return 4
        case .goal:return 3
        case .fact:return 2
        case .outcome:return 1
        }
    }
}
struct UserMemoryEntry: Codable, Equatable {
    var category:UserMemoryCategory
    var text:String
    var role:String
    var order:Int
}
struct UserMemoryRecord: Codable, Identifiable, Equatable {
    var id:UUID
    var sourceID:UUID?
    var updatedAt:Date
    var processedCount:Int
    var boundary:UUID?
    var entries:[UserMemoryEntry]
}
struct UserMemoryExport: Codable {
    let version:Int
    let records:[UserMemoryRecord]
}
private struct UserMemoryArchive: Codable {
    var version=1
    var enabled=true
    var records:[UserMemoryRecord]=[]
    var clearedThrough:[String:Int]=[:]
    var permittedDestinations:[String]=[]
}
struct UserMemoryError: LocalizedError {
    let text:String
    init(_ text:String){self.text=text}
    var errorDescription:String?{text}
}

/// Inspectable, deterministic local extraction. No model call or background
/// transmission. We never write attachment bodies, system messages, or key fields.
enum UserMemoryExtractor {
    static let maxEntries=120
    static let maxText=420
    private static let secretMarkers=["api key","apikey","api_key","access token","bearer ","secret key","secret_key","password","密码","私钥","验证码","访问令牌","密钥","authorization","token=","-----begin ","sk-","ghp_","github_pat_"]
    private static let secretPattern=try! NSRegularExpression(pattern:"(?i)(?:[A-Z0-9_\u{002D}]{32,}|[0-9]{17}[0-9X]|[0-9]{11,})")
    static func safe(_ value:String)->Bool {
        let low=value.lowercased()
        return !secretMarkers.contains(where:{low.contains($0)}) &&
            secretPattern.firstMatch(in:value,range:NSRange(value.startIndex...,in:value))==nil
    }
    private static func category(_ text:String,role:String)->UserMemoryCategory? {
        if role=="assistant" {
            return ["已完成","已确认","通过测试","已保存","已修复","已合并","结论","待确认","未完成","仍需","建议","不建议"].contains(where:{text.contains($0)}) ? .outcome:nil
        }
        guard role=="user" else{return nil}
        let t=text.lowercased()
        if ["更正","之前说错","改成","改为","不是","其实","不再","取消","以后改","更新为"].contains(where:{t.contains($0)}){return .correction}
        if ["喜欢","偏好","讨厌","不喜欢","希望","尽量","默认","一直","每次","必须","不要","要求","习惯","风格","优先","记住","以后"].contains(where:{t.contains($0)}){return .preference}
        if ["我叫","叫我","我的名字","我住","我的生日","我是","我使用","我用","我的设备","我的工作","我的职业","我的专业","我在"].contains(where:{t.contains($0)}){return .identity}
        if ["确定","决定","就按","确认","约好","同意","约定","选择","保留","采用","最终"].contains(where:{t.contains($0)}){return .decision}
        if ["项目","仓库","版本","正在","进度","接下来","待办","完成","问题","修复","功能","开发","文件","模型","素材","继续"].contains(where:{t.contains($0)}){return .project}
        if ["计划","打算","目标","想要","想做","下次","明天","需要","准备","试着"].contains(where:{t.contains($0)}){return .goal}
        return .fact
    }
    static func summarize(_ conversation:SavedConversation,from offset:Int=0)->UserMemoryRecord {
        var all:[UserMemoryEntry]=[]
        let skip=Set(["嗯","哦","好","好的","可以","谢谢","收到","ok","okay","继续","停","没问题","行","对","是的"])
        var seen=Set<String>()
        let start=min(max(0,offset),conversation.messages.count)
        for index in start..<conversation.messages.count {
            let msg=conversation.messages[index]
            guard msg.role=="user" || msg.role=="assistant",!msg.content.isEmpty else{continue}
            // Drop credential-bearing messages completely; avoid splitting a password/key
            // from its label. Ignore source attachments, even where they contain text.
            guard safe(msg.content) else{continue}
            let phrases=msg.content.split(whereSeparator:{"。！？；;!?\n\r".contains($0)})
            for phrase in phrases.prefix(32) {
                let cleaned=phrase.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines)
                guard cleaned.count>=3,!skip.contains(cleaned.lowercased()),safe(cleaned),
                      let cat=category(cleaned,role:msg.role) else{continue}
                var remaining=cleaned[...]
                var count=0
                while !remaining.isEmpty && count<5 {
                    let part=String(remaining.prefix(maxText))
                    remaining=remaining.dropFirst(part.count);count+=1
                    let key=msg.role+"|"+part
                    guard seen.insert(key).inserted else{continue}
                    all.append(.init(category:cat,text:part,role:msg.role,order:index))
                }
            }
        }
        // Retain the most important details, favoring more recent user corrections.
        // Chronological output preserves the direction of conflicting decisions.
        let ranked=all.enumerated().sorted {
            if $0.element.category.priority != $1.element.category.priority {return $0.element.category.priority > $1.element.category.priority}
            if $0.element.order != $1.element.order{return $0.element.order > $1.element.order}
            return $0.offset < $1.offset
        }.prefix(maxEntries).sorted{$0.offset<$1.offset}.map(\.element)
        return .init(id:conversation.id,sourceID:conversation.id,updatedAt:conversation.updatedAt,
            processedCount:conversation.messages.count,boundary:conversation.messages.last?.id,entries:ranked)
    }
}

/// Store only memory records in a separate bundle-scoped, private file.
/// In particular, this layer never receives the Work conversation store.
final class UserMemoryStore {
    static let maxArchiveBytes=16*1024*1024
    static let maxContextCharacters=18000
    private let url:URL
    private var archive:UserMemoryArchive
    private var last:Data?
    static func defaultURL()throws->URL {
        try ConversationStore.defaultArchiveURL().deletingLastPathComponent().appendingPathComponent("user-memory-v1.json")
    }
    init(url:URL?=nil)throws {
        self.url=try url ?? Self.defaultURL()
        if FileManager.default.fileExists(atPath:self.url.path) {
            let bytes=try Data(contentsOf:self.url)
            let value=try JSONDecoder().decode(UserMemoryArchive.self,from:bytes)
            guard bytes.count<=Self.maxArchiveBytes,value.version==1 else{throw UserMemoryError("长期记忆格式无法读取，原文件未覆盖。")}
            archive=value;last=bytes
        }else{archive=UserMemoryArchive();last=nil}
    }
    var enabled:Bool{archive.enabled}
    var records:[UserMemoryRecord]{archive.records.filter{!$0.entries.isEmpty}}
    private func commit(_ next:UserMemoryArchive)throws {
        guard let bytes=try? JSONEncoder().encode(next),bytes.count<=Self.maxArchiveBytes else{throw UserMemoryError("长期记忆容量已达上限，请导出后整理。")}
        let disk=try? Data(contentsOf:url)
        guard disk==last else{throw UserMemoryError("长期记忆已被另一实例更改；请重启后重试。")}
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try bytes.write(to:url,options:.atomic)
        try? FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        archive=next;last=bytes
    }
    func setEnabled(_ value:Bool)throws {
        guard value != archive.enabled else{return}
        var next=archive;next.enabled=value;try commit(next)
    }
    func sync(_ conversations:[SavedConversation])throws {
        let ids=Set(conversations.map(\.id))
        var next=archive
        next.records.removeAll{record in record.sourceID.map{!ids.contains($0)} ?? false}
        next.clearedThrough=next.clearedThrough.filter{UUID(uuidString:$0.key).map{ids.contains($0)} ?? false}
        if next.enabled {
            for item in conversations where !item.messages.isEmpty {
                let offset=next.clearedThrough[item.id.uuidString] ?? 0
                if item.messages.count<=offset {continue}
                if let index=next.records.firstIndex(where:{$0.sourceID==item.id}) {
                    let record=next.records[index]
                    if record.processedCount==item.messages.count && record.boundary==item.messages.last?.id {continue}
                    next.records[index]=UserMemoryExtractor.summarize(item,from:offset)
                }else{next.records.append(UserMemoryExtractor.summarize(item,from:offset))}
            }
        }
        if next.records != archive.records || next.clearedThrough != archive.clearedThrough {try commit(next)}
    }
    func clear(conversations:[SavedConversation])throws {
        var next=archive;next.records=[]
        next.clearedThrough=Dictionary(uniqueKeysWithValues:conversations.map{($0.id.uuidString,$0.messages.count)})
        next.permittedDestinations=[];try commit(next)
    }
    func clearPermissions()throws {
        var next=archive;next.permittedDestinations=[];try commit(next)
    }
    private func destination(_ raw:String)throws->String{try ChatAPI.endpoint(raw).absoluteString}
    func permitted(_ raw:String)->Bool {
        guard let dest=try? destination(raw) else{return false}
        return archive.permittedDestinations.contains(dest)
    }
    func permit(_ raw:String)throws {
        let dest=try destination(raw)
        guard !archive.permittedDestinations.contains(dest) else{return}
        var next=archive;next.permittedDestinations.append(dest);try commit(next)
    }
    func context(excluding conversationID:UUID?)->String? {
        guard archive.enabled else{return nil}
        let relevant=records.filter{$0.sourceID==nil || $0.sourceID != conversationID}
            .sorted{$0.updatedAt > $1.updatedAt}
        var lines:[String]=[]
        var seen=Set<String>()
        var remaining=Self.maxContextCharacters
        // First cover distinct conversations. Then allocate remaining room by the
        // importance of the extracted details, newest conversations first.
        func append(_ entry:UserMemoryEntry,record:UserMemoryRecord) {
            let key=entry.role+"|"+entry.text
            guard !seen.contains(key),UserMemoryExtractor.safe(entry.text) else{return}
            let origin=record.sourceID==nil ? "导入，未验证" : (entry.role=="assistant" ? "助手报告，未核实" : "用户陈述")
            let line="["+record.updatedAt.formatted(.iso8601.year().month().day().dateSeparator(.dash))+"｜"+entry.category.rawValue+"｜"+origin+"] "+entry.text
            guard line.count+1<=remaining else{return}
            remaining-=line.count+1;seen.insert(key);lines.append(line)
        }
        for record in relevant {
            let top=record.entries.sorted {
                if $0.category.priority != $1.category.priority{return $0.category.priority>$1.category.priority}
                return $0.order>$1.order
            }.prefix(2)
            for entry in top{append(entry,record:record)}
        }
        for category in UserMemoryCategory.allCases.sorted(by:{$0.priority>$1.priority}) {
            for record in relevant {
                for entry in record.entries.reversed() where entry.category==category {append(entry,record:record)}
            }
        }
        return lines.isEmpty ? nil:lines.joined(separator:"\n")
    }
    func exportData()throws->Data {
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        // Never include provider permissions or clearing watermarks in exports.
        return try encoder.encode(UserMemoryExport(version:1,records:records))
    }
    static func decodeImport(_ data:Data)throws->UserMemoryExport {
        guard data.count<=maxArchiveBytes else{throw UserMemoryError("记忆文件超出 16 MiB。")}
        let value=try JSONDecoder().decode(UserMemoryExport.self,from:data)
        guard value.version==1,value.records.count<=1500,
              value.records.allSatisfy({$0.entries.count<=UserMemoryExtractor.maxEntries &&
                  $0.entries.allSatisfy({!$0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
                  $0.text.count<=UserMemoryExtractor.maxText && ["user","assistant"].contains($0.role) &&
                  $0.order>=0 && UserMemoryExtractor.safe($0.text)})}) else{throw UserMemoryError("记忆文件格式、内容或容量不符合要求。")}
        return value
    }
    func merge(_ value:UserMemoryExport)throws {
        // Imported records must remain distinct from local chat identities.
        let validated=try Self.decodeImport(JSONEncoder().encode(value))
        var next=archive
        for record in validated.records where !record.entries.isEmpty {
            if next.records.contains(where:{$0.entries==record.entries}){continue}
            next.records.append(.init(id:UUID(),sourceID:nil,updatedAt:record.updatedAt,
                processedCount:0,boundary:nil,entries:record.entries))
        }
        // New imported personal data should not go to a previously approved provider
        // without a fresh user decision.
        next.permittedDestinations=[]
        try commit(next)
    }
}

@MainActor final class LongMemoryController:ObservableObject {
    @Published private(set) var enabled=true
    @Published private(set) var records:[UserMemoryRecord]=[]
    @Published var issue=""
    private let store:UserMemoryStore?
    init(url:URL?=nil) {
        do{store=try UserMemoryStore(url:url)}catch{store=nil;issue=error.localizedDescription}
        refresh()
    }
    private func refresh(){enabled=store?.enabled ?? false;records=store?.records ?? []}
    func sync(_ chats:[SavedConversation]){
        do{try store?.sync(chats);refresh();if store != nil{issue=""}}catch{issue="长期记忆未更新："+error.localizedDescription}
    }
    func setEnabled(_ value:Bool,chats:[SavedConversation]){
        do{try store?.setEnabled(value);if value{try store?.sync(chats)};refresh();issue=""}catch{issue=error.localizedDescription}
    }
    func context(excluding id:UUID?)->String?{issue.isEmpty ? store?.context(excluding:id):nil}
    func permitted(_ url:String)->Bool{store?.permitted(url) ?? false}
    func permit(_ url:String)throws{guard let store else{throw UserMemoryError("长期记忆归档不可用。")};try store.permit(url)}
    func clear(_ chats:[SavedConversation]){
        do{try store?.clear(conversations:chats);refresh();issue=""}catch{issue=error.localizedDescription}
    }
    func revokePermissions(){do{try store?.clearPermissions();issue=""}catch{issue=error.localizedDescription}}
    func exportData()throws->Data{guard let store else{throw UserMemoryError("记忆不可用。")};return try store.exportData()}
    func merge(_ file:UserMemoryExport)throws{guard let store else{throw UserMemoryError("记忆不可用。")};try store.merge(file);refresh();issue=""}
}

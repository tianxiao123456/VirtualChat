import Foundation
@main struct Smoke {
    @MainActor static func main() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("virtualchat-user-memory-"+UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let url=root.appendingPathComponent("memory.json")
        let store=try UserMemoryStore(url:url)
        var a=SavedConversation(messages:[
            ChatMessage(role:"user",content:"我喜欢茉莉花。每次都用简洁的中文。正在开发小型花园工具。计划明天更新。"),
            ChatMessage(role:"assistant",content:"已确认花园工具设计。"),
            ChatMessage(role:"user",content:"密码为 fixture-secret-not-real，不要保存。"),
            ChatMessage(role:"assistant",content:"普通聊天"),
            ChatMessage(role:"user",content:"改成周末更新。",attachments:[ChatAttachment(displayName:"example.txt",kind:.text,mimeType:"text/plain",text:"ATTACHMENT_CONTENT_EXCLUDED")]),
            ChatMessage(role:"assistant",content:"已确认周末更新。")
        ])
        let b=SavedConversation(messages:[ChatMessage(role:"user",content:"我叫测试用户。偏好浅色。"),ChatMessage(role:"assistant",content:"收到。")])
        try store.sync([a,b])
        precondition(store.records.count==2)
        let context=store.context(excluding:b.id)!
        precondition(context.contains("我喜欢茉莉花") && context.contains("改成周末更新") && context.contains("助手报告，未核实"))
        precondition(!context.contains("测试用户") && !context.contains("fixture-secret") && !context.contains("ATTACHMENT_CONTENT_EXCLUDED"))
        let base="http://127.0.0.1:"+CommandLine.arguments[1]
        let settings=APISettings(baseURL:base+"/a",model:"memory-fixture")
        precondition(!store.permitted(settings.baseURL))
        _=try await ChatAPI.reply(settings:settings,apiKey:"",messages:[ChatMessage(role:"user",content:"未授权")],persona:"模拟人设",userMemory:store.permitted(settings.baseURL) ? context:nil)
        try store.permit(settings.baseURL)
        precondition(store.permitted(settings.baseURL) && !store.permitted(base+"/b"))
        _=try await ChatAPI.reply(settings:settings,apiKey:"",messages:[ChatMessage(role:"user",content:"已授权")],persona:"模拟人设",userMemory:store.permitted(settings.baseURL) ? context:nil)
        let reopen=try UserMemoryStore(url:url)
        precondition(reopen.permitted(settings.baseURL) && reopen.context(excluding:b.id)==context)
        let data=try reopen.exportData()
        precondition(!String(decoding:data,as:UTF8.self).contains("permittedDestinations"))
        let file=try UserMemoryStore.decodeImport(data)
        let imported=try UserMemoryStore(url:root.appendingPathComponent("import.json"))
        try imported.permit(settings.baseURL)
        try imported.merge(file)
        precondition(!imported.permitted(settings.baseURL) && imported.records.count==2 && imported.records.allSatisfy{$0.sourceID==nil})
        try imported.merge(file);precondition(imported.records.count==2)
        let broken=Data("{\"version\":99,\"records\":[]}".utf8)
        do{_=try UserMemoryStore.decodeImport(broken);fatalError("accepted unsupported schema")}catch{}
        try reopen.setEnabled(false);precondition(reopen.context(excluding:nil)==nil)
        try reopen.setEnabled(true);precondition(reopen.context(excluding:nil) != nil)
        try reopen.sync([b]);precondition(reopen.records.count==1 && reopen.context(excluding:b.id)==nil)
        try reopen.sync([a,b])
        try reopen.clear(conversations:[a,b]);precondition(reopen.context(excluding:nil)==nil)
        try reopen.sync([a,b]);precondition(reopen.records.isEmpty)
        a.messages += [ChatMessage(role:"user",content:"以后用浅蓝色主题。"),ChatMessage(role:"assistant",content:"好的。")]
        try reopen.sync([a,b])
        precondition(reopen.records.count==1 && reopen.context(excluding:b.id)?.contains("浅蓝色主题")==true)
        precondition(reopen.context(excluding:b.id)?.contains("茉莉花")==false)
        print("PASS local detailed categories, redaction, cross-chat isolation, endpoint permissions, restart, imports/dedup, exports, toggle, deletion, clear watermark")
    }
}

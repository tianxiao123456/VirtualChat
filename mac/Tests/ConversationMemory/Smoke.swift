import Foundation
@main struct Smoke {
    static func main() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("archive.json")
        defer { try? FileManager.default.removeItem(at:url.deletingLastPathComponent()) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = try ConversationStore(defaults:defaults,archiveURL:url)
        let id = store.selectedID
        let settings = APISettings(baseURL: "http://127.0.0.1:" + CommandLine.arguments[1] + "/v1", model:"memory-fixture")
        for i in 1...14 {
            let before = store.selected
            let context = ConversationMemory.context(before.memory,in:before.messages)
            let content = i == 1 ? "我喜欢茉莉花" : "测试消息" + String(i)
            let turn = ChatMessage(role:"user",content:content)
            let reply = try await ChatAPI.reply(settings:settings,apiKey:"",messages:context.messages+[turn],persona:"模拟人设",conversationMemory:context.memory)
            let messages = before.messages + [turn,ChatMessage(role:"assistant",content:reply)]
            try store.updateMessages(messages,for:id)
            let changed = try store.compactMemory(for:id)
            precondition(changed == (i % 7 == 0))
            precondition(store.selected.messages == messages)
            if i % 7 == 0 {
                precondition(store.selected.memory?.last?.through == i*2)
                precondition(store.selected.memory?.last?.summary.contains("我喜欢茉莉花") == true)
            }
        }
        let saved = store.selected.messages
        var regenerated = saved
        regenerated[27] = ChatMessage(role:"assistant",content:"重生成独特回复")
        try store.updateMessages(regenerated,for:id)
        precondition(store.selected.memory?.last?.through == 14)
        let regeneratedMemory = try store.compactMemory(for:id)
        precondition(regeneratedMemory && store.selected.memory?.last?.through == 28)
        precondition(store.selected.memory?.last?.summary.contains("重生成独特回复") == true)
        let unchanged = try store.compactMemory(for:id)
        precondition(!unchanged)
        let other = try store.create()
        precondition(other != id && store.selected.memory == nil)
        precondition(ConversationMemory.context(store.selected.memory,in:store.selected.messages).memory == nil)
        let reopened = try ConversationStore(defaults:defaults,archiveURL:url)
        try reopened.select(id)
        precondition(reopened.selected.messages == regenerated)
        precondition(reopened.selected.memory?.last?.through == 28)
        try reopened.remove(id)
        precondition(reopened.selected.memory == nil)
        let large = (1...28).flatMap { i in
            [ChatMessage(role:"user",content:i == 1 ? "记住我喜欢茉莉花" : String(repeating:"常规消息",count:1000)),
             ChatMessage(role:"assistant",content:String(repeating:"回复",count:1000))]
        }
        try reopened.updateMessages(large,for:other)
        let compacted = try reopened.compactMemory(for:other)
        precondition(compacted && reopened.selected.memory?.last?.through == 56)
        precondition(reopened.selected.memory!.last!.summary.count<=6000)
        precondition(reopened.selected.memory!.last!.summary.contains("记住我喜欢茉莉花"))
        precondition(reopened.selected.messages==large)
        print("PASS 7/14 threshold, rolling memory, regeneration, restart, isolated/deleted memory, long history and preferences")
    }
}

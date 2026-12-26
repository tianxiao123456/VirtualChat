import Foundation
import Darwin

private enum TestFailure: Error { case failed(String) }

@main struct StoreTests {
    static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw TestFailure.failed(message) }
    }
    static func expectFailure(_ message: String, _ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw TestFailure.failed(message)
    }
    static func main() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("virtualchat-conversations-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let suite = "org.virtualchat.app.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let firstMessages = [ChatMessage(role: "user", content: "你好\n旧版会话 🌿"),
                             ChatMessage(role: "assistant", content: "这是旧版的回复")]
        let original = try JSONEncoder().encode(firstMessages)
        defaults.set(original, forKey: ConversationStore.legacyKey)
        let archive = base.appendingPathComponent("state/conversations-v1.json")
        let store = try ConversationStore(defaults: defaults, archiveURL: archive)
        try check(store.conversations.count == 1, "legacy migration count")
        try check(store.selected.messages == firstMessages, "legacy messages including UUID restored")
        try check(store.selected.title == "你好 旧版会话 🌿", "multiline auto-title normalized")
        try check(defaults.data(forKey: ConversationStore.legacyKey) == original, "legacy intact")
        let oldID = store.selectedID
        let secondID = try store.create()
        try check(try store.create() == secondID, "repeated new chat reuses hidden empty draft slot")
        try check(secondID != oldID && store.selected.messages.isEmpty, "create blank")
        let secondMessages = [ChatMessage(role: "user", content: "学习 SwiftUI and CAFÉ"),
                              ChatMessage(role: "assistant", content: "课程回复")]
        try store.updateMessages(secondMessages, for: secondID)
        try check(store.selected.title == "学习 SwiftUI and CAFÉ", "automatic title")
        try check(store.search("swiftui").map(\.id) == [secondID], "case insensitive title search")
        try check(store.search("cafe").map(\.id) == [secondID], "diacritic insensitive search")
        try check(store.search("旧版的回复").map(\.id) == [oldID], "message body search")
        try check(store.search("   ").count == 2, "blank query all")
        try store.rename(secondID, title: "  学习\n记录  ")
        try store.updateMessages(secondMessages + [ChatMessage(role: "user", content: "今天继续")], for: secondID)
        try check(store.selected.title == "学习 记录", "manual name persists")
        try check(store.selected.messages.count == 3, "updates stable")
        try check(store.conversations.first(where: { $0.id == oldID })?.messages == firstMessages, "other history unchanged")
        try expectFailure("empty title accepted") { try store.rename(secondID, title: " ") }
        try expectFailure("overlong title accepted") { try store.rename(secondID, title: String(repeating: "a", count: 81)) }
        try check(store.selected.title == "学习 记录", "invalid rename no effect")
        let markdown = try store.markdown(for: secondID)
        try check(markdown.hasPrefix("# 学习 记录\n"), "markdown title")
        try check(markdown.contains("## 你") && markdown.contains("## VirtualChat 伙伴 AI") && markdown.contains("课程回复"), "markdown roles/text")
        let exportDecoder = JSONDecoder()
        exportDecoder.dateDecodingStrategy = .iso8601
        let exported = try exportDecoder.decode(SavedConversation.self, from: store.json(for: secondID))
        try check(exported.id == secondID && exported.messages == store.selected.messages && exported.title == store.selected.title, "JSON export round-trip")
        try store.select(oldID)
        let reopened = try ConversationStore(defaults: defaults, archiveURL: archive)
        try check(reopened.selectedID == oldID && reopened.selected.messages == firstMessages, "selection restored on restart")
        try check(reopened.conversations.count == 2, "migration not repeated")
        try reopened.rename(oldID, title: "来自第二实例")
        let newerDisk = try Data(contentsOf: archive)
        let staleSnapshot = store.conversations
        try expectFailure("stale instance overwrite") { try store.rename(oldID, title: "不应该保存") }
        try check(store.conversations == staleSnapshot, "failed write keeps in-memory state")
        try check(Data(contentsOf: archive) == newerDisk, "failed write keeps newer disk state")

        let live = try ConversationStore(defaults: defaults, archiveURL: archive)
        try live.remove(secondID)
        try check(live.selectedID == oldID && live.conversations.count == 1, "remove unselected")
        let unknown = UUID()
        try expectFailure("unknown ID selection") { try live.select(unknown) }
        try expectFailure("unknown ID update") { try live.updateMessages([], for: unknown) }
        try expectFailure("unknown ID remove") { try live.remove(unknown) }
        try expectFailure("unknown ID export") { _ = try live.json(for: unknown) }
        let oldSet = live.conversations
        let oldDisk = try Data(contentsOf: archive)
        #if os(macOS)
        if geteuid() != 0 {
            let dir = archive.deletingLastPathComponent()
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
            try expectFailure("write under unwritable directory accepted") { try live.rename(oldID, title: "不能写入") }
            try check(live.conversations == oldSet, "write failure kept snapshot")
            try check(Data(contentsOf: archive) == oldDisk, "write failure kept disk")
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        #endif
        try live.remove(oldID)
        try check(live.conversations.count == 1 && live.selectedID != oldID && live.selected.messages.isEmpty, "remove last gives blank")
        let blankID = live.selectedID
        let longText = String(repeating: "叶", count: 50)
        try live.updateMessages([ChatMessage(role: "user", content: longText)], for: blankID)
        try check(live.selected.title == String(repeating: "叶", count: 42) + "…", "long title truncation")
        try check(defaults.data(forKey: ConversationStore.legacyKey) == original, "legacy preserved after all operations")

        let corrupt = base.appendingPathComponent("corrupt.json")
        let badBytes = Data("not JSON".utf8)
        try badBytes.write(to: corrupt)
        try expectFailure("corrupt archive overwritten") { _ = try ConversationStore(defaults: defaults, archiveURL: corrupt) }
        try check(Data(contentsOf: corrupt) == badBytes, "corrupt archive bytes unchanged")
        var malformed = try JSONSerialization.jsonObject(with: Data(contentsOf: archive)) as! [String: Any]
        malformed["selectedID"] = UUID().uuidString
        let invalidSchema = try JSONSerialization.data(withJSONObject: malformed)
        try invalidSchema.write(to: corrupt)
        try expectFailure("invalid selected id accepted") { _ = try ConversationStore(defaults: defaults, archiveURL: corrupt) }
        try check(Data(contentsOf: corrupt) == invalidSchema, "invalid archive schema unchanged")

        // Invalid legacy data must not create an empty archive, but an existing good archive
        // still wins over the legacy copy (which is intentionally left untouched).
        defaults.set(badBytes, forKey: ConversationStore.legacyKey)
        let fresh = base.appendingPathComponent("fresh.json")
        try expectFailure("bad legacy accepted") { _ = try ConversationStore(defaults: defaults, archiveURL: fresh) }
        try check(!fm.fileExists(atPath: fresh.path), "failed migration created no archive")
        try check(defaults.data(forKey: ConversationStore.legacyKey) == badBytes, "failed migration retained bytes")
        let loaded = try ConversationStore(defaults: defaults, archiveURL: archive)
        try check(loaded.selectedID == blankID, "existing archive preferred")
        defaults.removeObject(forKey: ConversationStore.legacyKey)
        let empty = try ConversationStore(defaults: defaults, archiveURL: fresh)
        try check(empty.conversations.count == 1 && empty.selected.messages.isEmpty, "new install blank chat")
        print("PASS: legacy migration; title generation + rename; create/select/update/remove; search; Markdown/JSON; restart; stale archive conflict; corrupt/failed migration; isolated defaults.")
    }
}

import Foundation
import Darwin

private enum TestError: Error { case failed(String) }
private func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw TestError.failed(message) }
}
private func rejects(_ label: String, _ body: () throws -> Void) throws {
    do { try body() } catch { return }
    throw TestError.failed("Accepted " + label)
}
private func privateMode(_ url: URL, type: mode_t) throws {
    var info = stat()
    try check(lstat(url.path, &info) == 0, "lstat failed")
    try check((info.st_mode & S_IFMT) == type, "wrong object type")
    try check((info.st_mode & 0o077) == 0 && info.st_uid == geteuid(), "storage is not private")
}
@main struct WorkPersonaSmoke {
    static func main() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("virtualchat-work-persona-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("private", isDirectory:true)
        let url = root.appendingPathComponent("persona-v1.json")
        let original = "你叫伙伴，温和幽默，擅长植物科普；普通话。独一无二秘密 sk-testSecret123456789"
        let originalCopy = original
        let store = try WorkPersonaStore(storeURL: url)
        try check(!FileManager.default.fileExists(atPath:url.path), "empty init unexpectedly wrote")
        try store.updatePreferences("先列清单。\n先列清单；检查结果。")
        let pendingData = try Data(contentsOf:url)
        try check(!String(decoding: pendingData, as:UTF8.self).contains("fingerprint"), "compiled before send")
        try privateMode(root, type:S_IFDIR)
        try privateMode(url, type:S_IFREG)

        let id = UUID(), second = UUID(), third = UUID()
        let first = try store.promptForSession(id: id, original: original)
        try check(first.contains("伙伴") && first.contains("轻松调侃") && first.contains("亲切") &&
                  first.contains("自然中文"), "original style extraction incorrect")
        try check(first.components(separatedBy:"先列清单").count == 2 && first.contains("检查结果"), "compaction did not deduplicate")
        try check(!first.contains("testSecret") && !first.contains("独一无二秘密"), "original text escaped into prompt")
        try check(original == originalCopy, "original modified")
        let firstDisk = try Data(contentsOf:url)
        try check(!String(decoding:firstDisk, as:UTF8.self).contains("testSecret"), "original secret persisted")
        let before = try FileManager.default.attributesOfItem(atPath:url.path)
        let existing = try store.promptForSession(id:id, original:"完全不同，幽默和温和都没有")
        let after = try FileManager.default.attributesOfItem(atPath:url.path)
        try check(first == existing && before[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber,
                  "same-session snapshot rewrote or changed")

        try store.updatePreferences("精确记录测试。")
        let unchangedFirst = try store.promptForSession(id:id, original:"不同人设")
        try check(unchangedFirst == first, "preference edit changed live session")
        let next = try store.promptForSession(id:second, original:"严肃的工作助手")
        try check(next.contains("精确记录测试") && !next.contains("先列清单"), "pending revision was not compiled")
        try check(!next.contains("伙伴") && !next.contains("亲切"), "old style retained for new original")
        try check(store.preferenceText == "精确记录测试。", "editable prefs lost")

        let reopened = try WorkPersonaStore(storeURL:url)
        try check(reopened.preferenceText == store.preferenceText, "preference restart lost")
        try check(try reopened.promptForSession(id:id, original:"new") == first, "old prompt restart lost")
        try check(try reopened.promptForSession(id:second, original:original) == next, "new prompt restart lost")
        let sameTemplate = try reopened.promptForSession(id:third, original:"严肃的工作助手")
        try check(sameTemplate == next, "same-version new session differed")
        try rejects("stale writer") { try store.updatePreferences("另一实例") }
        try check(try WorkPersonaStore(storeURL:url).preferenceText == "精确记录测试。", "stale write modified disk")
        try reopened.removeSession(id:third)
        let retried = try reopened.promptForSession(id:third, original:original)
        try check(retried.contains("伙伴"), "deleted snapshot should not remain")

        let secrets = ["API Key: abcdefgh", "密码=secretpassword", "Bearer abcdefghijk",
                       "sk-testSecret123456789", "-----BEGIN OPENSSH PRIVATE KEY-----", "ghp_11111111111111111111"]
        let beforeReject = try Data(contentsOf:url)
        for secret in secrets { try rejects("secret") { try reopened.updatePreferences(secret) } }
        try rejects("oversize") { try reopened.updatePreferences(String(repeating:"文",count:1201)) }
        try rejects("control") { try reopened.updatePreferences("bad\u{0}data") }
        try check(try Data(contentsOf:url) == beforeReject, "rejected edit modified archive")
        let long = Array(repeating:"不同的条目",count:30).enumerated().map { "\($0.offset): \($0.element)" }.joined(separator:"；")
        try reopened.updatePreferences(long)
        let longPrompt = try reopened.promptForSession(id:UUID(),original:original)
        try check(longPrompt.count <= 1300, "compilation not bounded")

        // Separate private store: corrupt, symlink, and insecure permissions are refused.
        let badRoot = base.appendingPathComponent("bad",isDirectory:true)
        try FileManager.default.createDirectory(at:badRoot,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let corrupt = badRoot.appendingPathComponent("corrupt.json")
        let invalid = Data("{definitely not valid json".utf8)
        try invalid.write(to:corrupt)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:corrupt.path)
        try rejects("corrupt") { _ = try WorkPersonaStore(storeURL:corrupt) }
        try check(try Data(contentsOf:corrupt) == invalid, "corrupt file changed")
        let link = badRoot.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:url)
        try rejects("symlink") { _ = try WorkPersonaStore(storeURL:link) }
        let insecure = badRoot.appendingPathComponent("insecure.json")
        try firstDisk.write(to:insecure)
        try FileManager.default.setAttributes([.posixPermissions:0o644],ofItemAtPath:insecure.path)
        try rejects("public readable") { _ = try WorkPersonaStore(storeURL:insecure) }

        // Capacity is explicit; no silent eviction of historical prompts.
        let capacityDir = base.appendingPathComponent("capacity",isDirectory:true)
        let capacityURL = capacityDir.appendingPathComponent("persona.json")
        let cap = try WorkPersonaStore(storeURL:capacityURL)
        let ids = (0..<WorkPersonaStore.maxSessions).map { _ in UUID() }
        for id in ids { _ = try cap.promptForSession(id:id,original:"伙伴") }
        try rejects("capacity") { _ = try cap.promptForSession(id:UUID(),original:"伙伴") }
        try check(try cap.promptForSession(id:ids[0],original:"changed").contains("伙伴"), "old session evicted")
        try cap.removeSession(id:ids[0])
        _ = try cap.promptForSession(id:UUID(),original:"new")

        print("PASS WorkPersona: pending preference, local compaction, immutable session snapshots/restart, private 0700/0600, credential rejecting, atomic/instance conflict, corrupt/symlink/public storage rejection, explicit capacity cleanup")
    }
}

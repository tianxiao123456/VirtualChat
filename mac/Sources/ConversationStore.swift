import Foundation

/// A local conversation. IDs are stable across renaming, exports and app restarts.
struct SavedConversation: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String = "新对话"
    var messages: [ChatMessage] = []
    var updatedAt: Date = Date()
    /// Automatically derived titles may track the first user message; manual names never do.
    var titleIsManual: Bool = false
    /// Optional so that older archives decode unchanged. Original messages are never removed.
    var memory: [ConversationMemoryCheckpoint]? = nil
}

struct ConversationMemoryCheckpoint: Codable, Equatable {
    let through: Int
    let boundaryID: UUID
    let summary: String
    static let maxCharacters = 6000
    func valid(in messages: [ChatMessage]) -> Bool {
        through > 0 && through <= messages.count &&
        messages[through-1].id == boundaryID &&
        messages[through-1].role == "assistant" &&
        !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        summary.count <= Self.maxCharacters
    }
}

/// Local, extractive memory: no background network request, generated inference,
/// or attachment contents. Keep user preferences and recent context as verbatim excerpts.
enum ConversationMemory {
    static let interval = 7
    struct Plan {
        let previous: ConversationMemoryCheckpoint?
        let through: Int
        let boundaryID: UUID
        let messages: [ChatMessage]
    }
    struct Context {
        let messages: [ChatMessage]
        let memory: String?
    }
    static func latest(_ checkpoints: [ConversationMemoryCheckpoint]?, in messages: [ChatMessage]) -> ConversationMemoryCheckpoint? {
        checkpoints?.filter { $0.valid(in: messages) }.max { $0.through < $1.through }
    }
    static func next(_ checkpoints: [ConversationMemoryCheckpoint]?, in messages: [ChatMessage]) -> Plan? {
        let prior = latest(checkpoints, in: messages)
        let start = prior?.through ?? 0
        var count = 0
        for index in start..<messages.count {
            if messages[index].role == "user" { count += 1 }
            if count >= interval && messages[index].role == "assistant" {
                return Plan(previous: prior, through: index+1, boundaryID: messages[index].id,
                            messages: Array(messages[start...index]))
            }
        }
        return nil
    }
    static func context(_ checkpoints: [ConversationMemoryCheckpoint]?, in history: [ChatMessage]) -> Context {
        let prior = latest(checkpoints, in: history)
        return Context(messages: Array(history.dropFirst(prior?.through ?? 0).suffix(24)),
                       memory: prior?.summary)
    }
    private static let priority = ["记住","偏好","喜欢","不喜欢","希望","以后","必须","不要","叫我","我叫","我的","约定","决定","目标","要求","习惯","下次","更正","改成","计划","正在","需要","答应","约好"]
    private static func important(_ line: String) -> Bool {
        line.hasPrefix("用户：") && priority.contains { line.contains($0) }
    }
    private static func excerpt(_ value: String, limit: Int) -> String {
        let compact = value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        // Do not make a persistent summary of obvious credential-bearing messages.
        let lower = compact.lowercased()
        if ["api key", "apikey", "access token", "bearer ", "密码", "私钥", "验证码"].contains(where: { lower.contains($0) }) {
            return "[含凭据相关内容，未写入摘要；原消息仍在历史]"
        }
        guard compact.count > limit else { return compact }
        // Preserve a preference/decision sentence if it is inside a long message.
        let phrases = compact.split(whereSeparator: { "。！？；.!?;".contains($0) })
        let selected = phrases.first { phrase in priority.contains { phrase.contains($0) } }
        if let selected {
            let prefix = String(compact.prefix(limit / 3))
            let middle = String(selected.prefix(limit / 3))
            let tail = String(compact.suffix(limit / 3))
            return prefix + " … " + middle + " … " + tail
        }
        return String(compact.prefix(limit * 2 / 3)) + " … " + String(compact.suffix(limit / 3))
    }
    static func summarize(_ plan: Plan) -> String {
        let fresh = plan.messages.compactMap { item -> String? in
            guard item.role == "user" || item.role == "assistant" else { return nil }
            let text = excerpt(item.content, limit: item.role == "user" ? 230 : 150)
            let attachment = item.attachments.isEmpty ? "" : " [附有 " + String(item.attachments.count) + " 个附件，原文件内容不写入记忆]"
            let line = (item.role == "user" ? "用户：" : "AI：") + text + attachment
            return line
        }
        let previous = plan.previous?.summary.split(separator: "\n").map(String.init) ?? []
        // Keep the newest complete seven-turn block; retain important older user
        // snippets before other older context, in chronological order.
        var seen = Set(fresh)
        let older = previous.reversed().filter { seen.insert($0).inserted }.reversed()
        let candidates = Array(older)
        var chosen = Set<Int>()
        var remaining = ConversationMemoryCheckpoint.maxCharacters - fresh.joined(separator: "\n").count - 1
        for index in candidates.indices.reversed().filter({ important(candidates[$0]) }) +
            candidates.indices.reversed().filter({ !important(candidates[$0]) }) {
            let cost = candidates[index].count + 1
            if cost <= remaining { chosen.insert(index); remaining -= cost }
        }
        return (candidates.indices.filter { chosen.contains($0) }.map { candidates[$0] } + fresh).joined(separator: "\n")
    }
}

private struct ConversationArchive: Codable {
    var version = 1
    var selectedID: UUID
    var conversations: [SavedConversation]
}

private enum ConversationFailure: LocalizedError {
    case corruptArchive, corruptLegacy, notFound, invalidTitle, externallyChanged, writeFailed, archiveLimit
    var errorDescription: String? {
        switch self {
        case .corruptArchive: return "多会话归档无法读取。原文件已保留，未覆盖。"
        case .corruptLegacy: return "旧版聊天记录无法迁移。原记录已保留。"
        case .notFound: return "这条会话已不存在。"
        case .invalidTitle: return "会话名称不能为空，且不能超过 80 字。"
        case .externallyChanged: return "本机聊天记录已被另一实例修改或移走，请重启应用。未覆盖原文件。"
        case .writeFailed: return "本机聊天记录保存失败。已保留原归档。"
        case .archiveLimit: return "本机聊天归档已接近 64 MiB。请先导出并清理不需要的旧会话；原归档不会被覆盖。"
        }
    }
}

/// Single-owner state (the SwiftUI StudioModel owns this instance on its main actor).
/// All mutations commit an atomic archive before publishing the new in-memory snapshot.
/// A failed or corrupt migration never clears the legacy defaults key.
final class ConversationStore {
    static let legacyKey = "virtualchat.studio.history.v1"
    private let archiveURL: URL
    private let fileManager: FileManager
    private var archive: ConversationArchive
    private var lastSavedData: Data

    /// Application Support is scoped to the actual bundle ID: preview/test bundles do not touch
    /// the production bundle's records. Tests may override the entire destination and defaults.
    static func defaultArchiveURL(fileManager: FileManager = .default) throws -> URL {
        let support = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                          appropriateFor: nil, create: false)
        let bundleID = Bundle.main.bundleIdentifier ?? "org.virtualchat.app.unbundled"
        return support.appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("conversations-v1.json", isDirectory: false)
    }

    init(defaults: UserDefaults = .standard, archiveURL: URL? = nil, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        let destination = try archiveURL ?? Self.defaultArchiveURL(fileManager: fileManager)
        self.archiveURL = destination
        if fileManager.fileExists(atPath: destination.path) {
            do {
                let data = try Data(contentsOf: destination)
                let decoded = try JSONDecoder().decode(ConversationArchive.self, from: data)
                try Self.check(decoded)
                self.archive = decoded
                self.lastSavedData = data
            } catch {
                // Do not automatically recreate the archive, even if an older legacy history exists.
                throw ConversationFailure.corruptArchive
            }
        } else {
            let oldMessages: [ChatMessage]
            if defaults.object(forKey: Self.legacyKey) != nil {
                guard let data = defaults.data(forKey: Self.legacyKey),
                      let messages = try? JSONDecoder().decode([ChatMessage].self, from: data) else {
                    throw ConversationFailure.corruptLegacy
                }
                oldMessages = messages
            } else {
                oldMessages = []
            }
            let item = SavedConversation(title: Self.automaticTitle(messages: oldMessages), messages: oldMessages)
            let value = ConversationArchive(selectedID: item.id, conversations: [item])
            let bytes = try Self.encode(value)
            do {
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
                // If another process completed migration meanwhile, do not clobber it.
                guard !fileManager.fileExists(atPath: destination.path) else {
                    throw ConversationFailure.externallyChanged
                }
                // The production parent directory is app-specific and private, and write uses
                // a sibling temporary file and atomic rename. Keep the legacy original intact.
                try bytes.write(to: destination, options: .atomic)
            } catch let failure as ConversationFailure {
                throw failure
            } catch {
                throw ConversationFailure.writeFailed
            }
            self.archive = value
            self.lastSavedData = bytes
        }
    }

    var conversations: [SavedConversation] { Self.ordered(archive.conversations) }
    var selectedID: UUID { archive.selectedID }
    // check() establishes that this exact ID exists on decoding and every commit.
    var selected: SavedConversation { archive.conversations.first { $0.id == archive.selectedID }! }

    @discardableResult
    func create() throws -> UUID {
        // Empty conversations are draft slots, not history. Resume an existing
        // unused slot instead of accumulating blank rows.
        if selected.messages.isEmpty { return selectedID }
        if let empty=conversations.first(where:{$0.messages.isEmpty}) {try select(empty.id);return empty.id}
        let item = SavedConversation()
        var next = archive
        next.conversations.append(item)
        next.selectedID = item.id
        try commit(next)
        return item.id
    }

    func select(_ id: UUID) throws {
        guard archive.conversations.contains(where: { $0.id == id }) else { throw ConversationFailure.notFound }
        guard id != archive.selectedID else { return }
        var next = archive
        next.selectedID = id
        try commit(next)
    }

    func rename(_ id: UUID, title: String) throws {
        let name = title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !name.isEmpty, name.count <= 80 else { throw ConversationFailure.invalidTitle }
        guard let index = archive.conversations.firstIndex(where: { $0.id == id }) else { throw ConversationFailure.notFound }
        var next = archive
        next.conversations[index].title = name
        next.conversations[index].titleIsManual = true
        next.conversations[index].updatedAt = Date()
        try commit(next)
    }

    func updateMessages(_ messages: [ChatMessage], for id: UUID) throws {
        guard let index = archive.conversations.firstIndex(where: { $0.id == id }) else { throw ConversationFailure.notFound }
        guard archive.conversations[index].messages != messages else { return }
        var next = archive
        next.conversations[index].messages = messages
        // A regenerated reply invalidates its checkpoint. Keep compatible earlier
        // checkpoints so the same seven-turn interval is rebuilt, not counted twice.
        if let oldMemory = next.conversations[index].memory {
            let oldMessages = archive.conversations[index].messages
            next.conversations[index].memory = oldMemory.filter { checkpoint in
                checkpoint.valid(in: messages) &&
                oldMessages.prefix(checkpoint.through).elementsEqual(messages.prefix(checkpoint.through))
            }
        }
        next.conversations[index].updatedAt = Date()
        if !next.conversations[index].titleIsManual {
            next.conversations[index].title = Self.automaticTitle(messages: messages)
        }
        try commit(next)
    }

    /// Build all available complete seven-turn blocks locally, then commit once.
    /// A storage failure leaves the previous archive and summary intact.
    @discardableResult
    func compactMemory(for id: UUID) throws -> Bool {
        guard let index = archive.conversations.firstIndex(where: { $0.id == id }) else { throw ConversationFailure.notFound }
        let item = archive.conversations[index]
        var checkpoints = (item.memory ?? []).filter { $0.valid(in: item.messages) }
        var changed = false
        while let plan = ConversationMemory.next(checkpoints, in: item.messages) {
            let summary = ConversationMemory.summarize(plan)
            guard !summary.isEmpty, summary.count <= ConversationMemoryCheckpoint.maxCharacters else { break }
            checkpoints.append(.init(through: plan.through, boundaryID: plan.boundaryID, summary: summary))
            checkpoints = Array(checkpoints.sorted { $0.through < $1.through }.suffix(2))
            changed = true
        }
        guard changed else { return false }
        var next = archive
        next.conversations[index].memory = checkpoints
        try commit(next)
        return true
    }

    /// The UI must confirm deletion. An archive always contains at least one conversation.
    func remove(_ id: UUID) throws {
        guard archive.conversations.contains(where: { $0.id == id }) else { throw ConversationFailure.notFound }
        var next = archive
        next.conversations.removeAll { $0.id == id }
        if next.conversations.isEmpty {
            let replacement = SavedConversation()
            next.conversations = [replacement]
            next.selectedID = replacement.id
        } else if next.selectedID == id {
            next.selectedID = Self.ordered(next.conversations)[0].id
        }
        try commit(next)
    }

    func search(_ query: String) -> [SavedConversation] {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return conversations }
        return conversations.filter { item in
            item.title.localizedStandardContains(cleaned)
                || item.messages.contains { $0.content.localizedStandardContains(cleaned) || $0.attachments.contains { $0.displayName.localizedStandardContains(cleaned) } }
        }
    }

    /// Creates export content only. The caller must let the user choose a save destination.
    func markdown(for id: UUID) throws -> String {
        let item = try lookup(id)
        let escapedTitle = item.title.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "#", with: "\\#")
        var parts = ["# " + escapedTitle, "更新时间：" + ISO8601DateFormatter().string(from: item.updatedAt)]
        for message in item.messages {
            let role: String
            switch message.role {
            case "user": role = "你"
            case "assistant": role = "VirtualChat 伙伴 AI"
            default: role = "其他消息"
            }
            parts.append("## " + role)
            if let quote=message.replyTo {parts.append(quote.markdown)}
            parts.append(message.content)
            if !message.attachments.isEmpty { parts.append("附件："+message.attachments.map(\.displayName).joined(separator:"、")) }
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    func json(for id: UUID) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(lookup(id))
    }

    private func lookup(_ id: UUID) throws -> SavedConversation {
        guard let item = archive.conversations.first(where: { $0.id == id }) else { throw ConversationFailure.notFound }
        return item
    }

    private static func automaticTitle(messages: [ChatMessage]) -> String {
        guard let first = messages.first(where: {
            $0.role == "user" && (!$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.attachments.isEmpty)
        }) else { return "新对话" }
        let compact = first.content.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? (first.attachments.first?.displayName ?? "新对话") : first.content.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return compact.count > 42 ? String(compact.prefix(42)) + "…" : compact
    }

    private static func ordered(_ items: [SavedConversation]) -> [SavedConversation] {
        items.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private static func check(_ value: ConversationArchive) throws {
        let ids = value.conversations.map(\.id)
        guard value.version == 1, !ids.isEmpty, Set(ids).count == ids.count,
              ids.contains(value.selectedID) else { throw ConversationFailure.corruptArchive }
    }

    private static func encode(_ value: ConversationArchive) throws -> Data {
        try check(value)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private func commit(_ next: ConversationArchive) throws {
        let bytes = try Self.encode(next)
        guard bytes.count<=64*1024*1024 || bytes.count<=lastSavedData.count else {throw ConversationFailure.archiveLimit}
        // Don't overwrite a newer archive from another app instance or an external restore.
        guard let disk = try? Data(contentsOf: archiveURL), disk == lastSavedData else {
            throw ConversationFailure.externallyChanged
        }
        do {
            try bytes.write(to: archiveURL, options: .atomic)
        } catch {
            throw ConversationFailure.writeFailed
        }
        self.archive = next
        self.lastSavedData = bytes
    }
}

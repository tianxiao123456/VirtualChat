import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum QuickTemplateMode { case work, chat }
enum SessionTemplates {
    static func items(_ mode: QuickTemplateMode) -> [(String,String)] {
        switch mode {
        case .work: return [
            ("解释项目","请说明这个项目的入口、主要模块和运行方式，并列出相关文件。"),
            ("排查问题","请复现这个问题，定位原因，并列出最小修复方案："),
            ("规划改动","先不要改文件。请列出实现步骤、受影响文件和验收标准："),
            ("代码审查","请审查当前改动，优先列出可能导致回归的问题，注明文件、位置和复现条件。"),
            ("验证改动","请运行与当前改动相关的测试，说明哪些通过、哪些失败、哪些未验证。"),
            ("整理文档","请根据现有代码检查文档，整理安装、运行和常见问题说明。")]
        case .chat: return [("聊聊今天","今天有件事想跟你聊聊："),("帮我想点子","陪我一起想三个点子吧，主题是："),("一起回顾","帮我回顾一下我们刚才聊的重点。")]
        }
    }
}
struct PublicSessionTranscript: Encodable {
    struct Entry: Encodable { let role:String; let text:String; let attachments:[String]; let replyTo:ChatReplyReference? }
    let version = 1
    let title:String
    let messages:[Entry]
    init(_ source:[ChatMessage], title:String) {
        self.title = title
        messages = source.compactMap { m in
            guard ["user","assistant"].contains(m.role) else {return nil}
            let names = m.role == "user" ? m.attachments.map {
                (($0.displayName.replacingOccurrences(of:"\\",with:"/") as NSString).lastPathComponent)
                    .components(separatedBy:.controlCharacters).joined()
            }.filter { !$0.isEmpty && $0 != "." && $0 != ".." && $0 != "/" } : []
            return Entry(role:m.role,text:m.content,attachments:names,replyTo:m.replyTo)
        }
    }
    static func summary(_ source:[ChatMessage]) -> (messageCount:Int,characterCount:Int,latestReply:String?) {
        var count=0, characters=0
        var latest:String?
        for m in source where m.role == "user" || m.role == "assistant" {
            count += 1; characters += m.content.count
            if m.role == "assistant", !m.content.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { latest=m.content }
        }
        return (count,characters,latest)
    }
    var latestReply:String? { messages.last { $0.role == "assistant" && !$0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }?.text }
    var characterCount:Int { messages.reduce(0) { $0 + $1.text.count } }
    func encoded(markdown:Bool) throws -> Data {
        if markdown {
            let body = messages.map { item in
                let names = item.attachments.isEmpty ? "" : "\n\n附件：" + item.attachments.joined(separator:"、")
                return "## " + (item.role == "user" ? "用户" : "助手") + "\n\n" + (item.replyTo.map{$0.markdown+"\n\n"} ?? "") + item.text + names
            }
            return Data((["# " + title] + body).joined(separator:"\n\n").utf8)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        return try encoder.encode(self)
    }
}
struct ConversationQuickTemplates: View {
    let mode: QuickTemplateMode
    let onInsert:(String)->Void
    var disabled:Bool = false
    var body:some View {
        Menu {
            ForEach(SessionTemplates.items(mode),id:\.0) { item in Button(item.0) { onInsert(item.1) } }
        } label: { Image(systemName:"text.badge.plus") }.accessibilityLabel("快捷模板")
        .disabled(disabled).help("将模板填入输入框，不会自动发送")
    }
}
struct WorkSessionActions: View {
    let messages:[ChatMessage]
    let title:String
    let onInsert:(String)->Void
    var disabled:Bool = false
    var showsTitle:Bool = false
    @State private var failure:String?
    private var transcript:PublicSessionTranscript { .init(messages,title:title) }
    var body:some View {
        // The menu only needs counts and the latest visible reply. Keep the
        // complete attachment projection lazy until the user exports.
        let summary = PublicSessionTranscript.summary(messages)
        return Menu {
            Section("填入草稿") {
                ForEach(SessionTemplates.items(.work),id:\.0) { item in Button(item.0) { onInsert(item.1) }.disabled(disabled) }
            }
            Divider()
            Button("复制最近回复") {
                guard let text = summary.latestReply else { return }
                let board = NSPasteboard.general; board.clearContents(); board.setString(text,forType:.string)
            }.disabled(summary.latestReply == nil)
            Menu("导出会话") {
                Button("Markdown 文档…") { save(true) }; Button("JSON 文件…") { save(false) }
            }.disabled(summary.messageCount == 0)
            Divider()
            Text("\(summary.messageCount) 条消息 · 正文 \(summary.characterCount) 字符")
        } label: {
            if showsTitle {
                HStack(spacing:9) {
                    Image(systemName:"text.badge.plus").frame(width:19)
                    Text("填入草稿")
                    Spacer(minLength:0)
                }.padding(.horizontal,8).padding(.vertical,5)
            } else { Image(systemName:"ellipsis.circle") }
        }.menuStyle(.borderlessButton).accessibilityLabel(showsTitle ? "填入草稿" : "会话操作")
        .help("工作模板、复制回复及导出可见对话")
        .alert("导出未完成",isPresented:Binding(get:{failure != nil},set:{ if !$0 {failure=nil} })) {
            Button("好") { failure=nil }
        } message: { Text(failure ?? "") }
    }
    @MainActor private func save(_ markdown:Bool) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = markdown ? [UTType(filenameExtension:"md") ?? .plainText] : [.json]
        panel.canCreateDirectories = true
        let base = title.components(separatedBy:CharacterSet(charactersIn:"/\\:").union(.controlCharacters)).joined(separator:"-")
        panel.nameFieldStringValue = String((base.isEmpty ? "工作会话" : base).prefix(80)) + (markdown ? ".md" : ".json")
        panel.message = "仅导出可见对话和已添加的附件文件名，不包含附件内容。"
        guard panel.runModal() == .OK, let url=panel.url else {return}
        do {
            let data = try transcript.encoded(markdown:markdown)
            if FileManager.default.fileExists(atPath:url.path) {
                let alert=NSAlert(); alert.messageText="替换已有文件？"; alert.informativeText=url.lastPathComponent
                alert.addButton(withTitle:"取消"); alert.addButton(withTitle:"替换")
                guard alert.runModal() == .alertSecondButtonReturn else {return}
                try data.write(to:url,options:.atomic)
            } else {try data.write(to:url,options:.withoutOverwriting)}
        } catch {failure=error.localizedDescription}
    }
}

import SwiftUI
import AppKit
import UniformTypeIdentifiers

private struct AttachmentNotice: Identifiable {
    let id = UUID()
    let message: String
}

private func attachmentSize(_ item: ChatAttachment) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file)
}

private func typeName(_ item: ChatAttachment) -> String {
    switch item.kind { case .text: return "文本"; case .pdf: return "PDF 文本"; case .image: return "图片" }
}

private struct AttachmentPreview: View {
    let item: ChatAttachment
    let destination: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(item.displayName).font(.headline).lineLimit(1)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("发送时将把以下内容提交给" + destination + "；当前仅在本机预览。")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            if let data = item.imageData, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let text = item.text {
                ScrollView { Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            } else { Text("无法显示预览").foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }.padding(18).frame(width: 440, height: 350)
    }
}

@MainActor struct AttachmentControls: View {
    @Binding var attachments: [ChatAttachment]
    let disabled: Bool
    @State private var notice: AttachmentNotice?
    @State private var busy = false
    @State private var importJob: Task<Void,Never>?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                Button("添加文件…", systemImage: "paperclip") { pick(imagesOnly: false) }
                Button("添加图片…", systemImage: "photo") { pick(imagesOnly: true) }
                Divider()
                Button("粘贴剪贴板文字", systemImage: "doc.on.clipboard") { paste() }
            } label: {
                Image(systemName: "plus").font(.system(size: 17, weight: .regular))
                    .frame(width: 30, height: 30)
                    .background(.quaternary.opacity(hovering ? 0.95 : 0), in: Circle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("添加文件等内容")
            .onHover { hovering = $0 }
            .disabled(disabled || busy)
            .opacity(busy ? 0 : 1)
            .overlay { if busy { ProgressView().controlSize(.small).accessibilityLabel("正在读取附件") } }
            .help(disabled ? "正在生成，暂时不能添加附件" : "添加文件、图片或剪贴板文字；不会自动发送")
        }
        .alert(item: $notice) { Alert(title: Text("未添加附件"), message: Text($0.message), dismissButton: .default(Text("好"))) }
        .onChange(of: disabled) { _, value in if value { importJob?.cancel() } }
        .onDisappear { importJob?.cancel() }
    }

    private func paste() {
        guard !disabled, !busy else { return }
        guard let value = NSPasteboard.general.string(forType: .string) else { notice = .init(message:"剪贴板里没有文字。"); return }
        do {
            let next = attachments + [try AttachmentLoader.pastedText(value)]
            try AttachmentLoader.validateBatch(next)
            attachments = next
        } catch { notice = .init(message:error.localizedDescription) }
    }
    private func pick(imagesOnly: Bool) {
        guard !disabled, !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if imagesOnly { panel.allowedContentTypes = [.image] }
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        busy = true
        importJob = Task { @MainActor in
            defer { busy = false }
            do {
                let added = try await Self.load(urls, existingCount: attachments.count)
                try Task.checkCancellation()
                let next = attachments + added
                try AttachmentLoader.validateBatch(next)
                attachments = next
            } catch is CancellationError {} catch { notice = .init(message:error.localizedDescription) }
        }
    }
    static func load(_ urls: [URL], existingCount: Int) async throws -> [ChatAttachment] {
        guard urls.count + existingCount <= 6 else { throw NSError(domain:"Attachments",code:1,userInfo:[NSLocalizedDescriptionKey:"每条消息最多添加 6 个附件。"]) }
        return try await Task.detached {
            var added = [ChatAttachment]()
            for url in urls {
                guard url.isFileURL else { throw NSError(domain:"Attachments",code:2,userInfo:[NSLocalizedDescriptionKey:"仅支持本机文件。"]) }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                added.append(try AttachmentLoader.load(url))
                try AttachmentLoader.validateBatch(added)
            }
            return added
        }.value
    }
}

struct AttachmentStrip: View {
    @Binding var attachments: [ChatAttachment]
    let disabled: Bool
    let destination: String
    @State private var preview: ChatAttachment?

    var body: some View {
        HStack(spacing: 6) {
            if !attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(attachments) { item in
                            HStack(spacing: 5) {
                                Button { preview = item } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: item.kind == .image ? "photo" : "doc.text")
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(verbatim: item.displayName).lineLimit(1).truncationMode(.middle)
                                            Text(typeName(item) + " · " + attachmentSize(item)).font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }.frame(maxWidth: 145, alignment: .leading)
                                }.buttonStyle(.plain).help("预览将发送的内容：" + item.displayName)
                                Button { attachments.removeAll { $0.id == item.id } } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).disabled(disabled)
                                    .accessibilityLabel("移除" + item.displayName)
                            }.padding(.horizontal, 7).padding(.vertical, 3)
                             .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }.scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true)
                Button { attachments.removeAll() } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).disabled(disabled).help("清空草稿附件").accessibilityLabel("清空草稿附件")
            }
        }
        .sheet(item: $preview) { AttachmentPreview(item: $0, destination: destination) }
    }
}

private struct AttachmentDropModifier: ViewModifier {
    @Binding var attachments: [ChatAttachment]
    let disabled: Bool
    @State private var targeted = false
    @State private var loading = false
    @State private var notice: AttachmentNotice?
    @State private var job: Task<Void,Never>?
    func body(content: Content) -> some View {
        content.overlay {
            if targeted && !disabled {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2,dash:[6,4])).allowsHitTesting(false)
            }
        }.onDrop(of: [UTType.fileURL.identifier], isTargeted: $targeted) { providers in
            guard !disabled, !loading, !providers.isEmpty else { return false }
            guard providers.count + attachments.count <= 6 else { notice = .init(message:"每条消息最多添加 6 个附件。"); return false }
            loading = true
            job = Task { @MainActor in
                defer { loading = false }
                do {
                    var urls = [URL]()
                    for provider in providers {
                        let url: URL = try await withCheckedThrowingContinuation { cont in
                            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options:nil) { value,error in
                                if let u = value as? URL { cont.resume(returning:u) }
                                else if let d = value as? Data, let u = URL(dataRepresentation:d,relativeTo:nil) { cont.resume(returning:u) }
                                else { cont.resume(throwing:error ?? NSError(domain:"Attachments",code:3,userInfo:[NSLocalizedDescriptionKey:"无法读取拖入的文件。"])) }
                            }
                        }
                        urls.append(url)
                    }
                    try Task.checkCancellation()
                    let added = try await AttachmentControls.load(urls, existingCount: attachments.count)
                    try Task.checkCancellation()
                    let next = attachments + added
                    try AttachmentLoader.validateBatch(next)
                    attachments = next
                } catch is CancellationError {} catch { notice = .init(message:error.localizedDescription) }
            }
            return true
        }.onChange(of: disabled) { _, state in if state { job?.cancel() } }
        .onDisappear { job?.cancel() }
        .alert(item:$notice) { Alert(title:Text("未添加附件"),message:Text($0.message),dismissButton:.default(Text("好"))) }
    }
}

extension View {
    func attachmentDropTarget(attachments: Binding<[ChatAttachment]>, disabled: Bool) -> some View {
        modifier(AttachmentDropModifier(attachments: attachments, disabled: disabled))
    }
}

import SwiftUI
/// Shows only attachment metadata in the visible chat bubble, not its contents.
struct MessageAttachmentsBadge:View {
    let attachments:[ChatAttachment]
    var body:some View {
        VStack(alignment:.leading,spacing:5) {
            ForEach(attachments) { item in
                Label {
                    VStack(alignment:.leading,spacing:2) {
                        Text(verbatim:item.displayName).lineLimit(1).font(.callout.weight(.medium))
                        Text(ByteCountFormatter.string(fromByteCount:Int64(item.byteCount),countStyle:.file)).font(.caption2).foregroundStyle(.secondary)
                    }
                } icon:{ Image(systemName:item.kind == .image ? "photo" : "doc.text").foregroundStyle(.secondary) }
            }
        }.padding(9).background(.quaternary,in:RoundedRectangle(cornerRadius:10))
    }
}

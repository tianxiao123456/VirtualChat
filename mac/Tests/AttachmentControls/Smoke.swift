import AppKit
import SwiftUI

@main struct AttachmentControlsSmoke {
    @MainActor static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("demo.txt")
        try "仅用于测试的附件".write(to: url, atomically: true, encoding: .utf8)
        let old = try AttachmentLoader.pastedText("既有草稿")
        var draft = [old]
        do {
            let new = try await AttachmentControls.load([url,dir.appendingPathComponent("absent.txt")],existingCount:draft.count)
            draft += new
            fatalError("Missing file accepted")
        } catch { precondition(draft == [old]) }
        do {
            _ = try await AttachmentControls.load([url,url],existingCount:5)
            fatalError("Too many files accepted")
        } catch {}
        let additions = try await AttachmentControls.load([url],existingCount:1)
        precondition(additions.count == 1 && additions[0].text == "仅用于测试的附件")
        draft += additions
        let controls = AttachmentControls(attachments:.constant(draft), disabled:false)
        _ = AttachmentStrip(attachments:.constant(draft), disabled:false,destination:"示例服务").body
        _ = controls.body
        _ = Text("示例").attachmentDropTarget(attachments:.constant(draft),disabled:true)
        print("Attachment controls smoke: OK (batch rollback, cap, file load, SwiftUI composition)")
    }
}

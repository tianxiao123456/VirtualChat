import Foundation
import AppKit
import PDFKit
@main struct Run {
 static func main() async throws {
    let dir=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
    let old=Data("{\"id\":\"6BF7E145-7B2F-4D0F-B932-058002C79856\",\"role\":\"user\",\"content\":\"old\"}".utf8)
    let decoded=try JSONDecoder().decode(ChatMessage.self,from:old);precondition(decoded.attachments.isEmpty)
    let source=dir.appendingPathComponent("example.md");try Data("synthetic sample".utf8).write(to:source)
    let a=try AttachmentLoader.load(source);precondition(a.text=="synthetic sample")
    let link=dir.appendingPathComponent("symlink.md");try FileManager.default.createSymbolicLink(at:link,withDestinationURL:source)
    precondition((try? AttachmentLoader.load(link))==nil)
    precondition((try? AttachmentLoader.pastedText(String(repeating:"z",count:262145)))==nil)
    precondition((try? AttachmentLoader.validateBatch(Array(repeating:a,count:7)))==nil)
    let img=dir.appendingPathComponent("pixel.png")
    let png=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:4,pixelsHigh:4,bitsPerSample:8,samplesPerPixel:3,hasAlpha:false,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    try png.representation(using:.png,properties:[:])!.write(to:img)
    let image=try AttachmentLoader.load(img);precondition(image.kind == .image && image.imageData!.starts(with:[255,216,255]))
    let msg=ChatMessage(role:"user",content:"",attachments:[a,image])
    let round=try JSONDecoder().decode(ChatMessage.self,from:JSONEncoder().encode(msg)); precondition(round==msg)
    let cfg=APISettings(baseURL:CommandLine.arguments[2],model:"synthetic")
    let result=try await ChatAPI.reply(settings:cfg,apiKey:"",messages:[decoded,msg],persona:"test");precondition(result=="pass")
    print("Attachment files, validation, legacy archive, mixed request passed")
 }
}

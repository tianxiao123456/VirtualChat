import Foundation
import Darwin
import ImageIO
import UniformTypeIdentifiers
import PDFKit

private struct AttachmentFailure:LocalizedError {
    let errorDescription:String?
    init(_ text:String){errorDescription=text}
}

enum AttachmentLoader {
    static func validateBatch(_ items:[ChatAttachment]) throws { try ChatAttachment.validate(items) }
    private static func named(_ name:String)->String {
        let clean=String(name.unicodeScalars.filter{!CharacterSet.controlCharacters.contains($0) && $0 != "/" && $0 != "\\"})
        return clean.isEmpty ? "附件" : clean
    }
    static func pastedText(_ text:String,name:String="粘贴内容") throws -> ChatAttachment {
        try makeText(text, name:name, kind:.text, mime:"text/plain")
    }
    private static func makeText(_ text:String,name:String,kind:ChatAttachment.Kind,mime:String)throws -> ChatAttachment {
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              !text.unicodeScalars.contains(where:{$0.value<32 && ![9,10,13].contains($0.value)}) else {throw AttachmentFailure("内容为空或不是受支持的文本。")}
        let a=ChatAttachment(displayName:named(name),kind:kind,mimeType:mime,text:text)
        try validateBatch([a]); return a
    }
    static func load(_ url:URL)throws -> ChatAttachment {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host=="localhost" else {throw AttachmentFailure("只能添加在本机选择的文件。")}
        let scoped=url.startAccessingSecurityScopedResource(); defer {if scoped {url.stopAccessingSecurityScopedResource()}}
        let name=url.lastPathComponent, ext=url.pathExtension.lowercased()
        guard !name.hasPrefix(".") else {throw AttachmentFailure("不导入隐藏文件。")}
        let textTypes=Set("txt log md markdown json jsonl csv tsv yaml yml toml xml html css js jsx ts tsx py swift c h cpp hpp m mm rs go java kt sh sql rb ini conf r vue svelte".split(separator:" ").map(String.init))
        let images=Set(["jpg","jpeg","png","heic","heif","webp","tif","tiff","gif","bmp"])
        guard textTypes.contains(ext) || ext=="pdf" || images.contains(ext) else {throw AttachmentFailure("不支持该文件类型；请选择文本、代码、PDF 或静态图片。")}
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd>=0 else {throw AttachmentFailure("文件不可读取，或为符号链接。")}
        let file=FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        defer {try? file.close()}
        var st=stat()
        let limit=textTypes.contains(ext) ? 262144 : 12582912
        guard fstat(fd,&st)==0, (st.st_mode & S_IFMT)==S_IFREG, st.st_size>0, st.st_size<=Int64(limit) else {throw AttachmentFailure("只能读取普通文件；文本上限 256 KiB，图片和 PDF 源文件上限 12 MiB。")}
        var bytes=Data()
        while bytes.count<=limit {
            guard let block=try file.read(upToCount:min(65536,limit+1-bytes.count)), !block.isEmpty else {break}
            bytes.append(block)
        }
        guard bytes.count<=limit else {throw AttachmentFailure("文件超出导入上限。")}
        if textTypes.contains(ext) {
            guard let t=String(data:bytes,encoding:.utf8) else {throw AttachmentFailure("仅支持 UTF-8 编码的文本。")}
            return try makeText(t,name:name,kind:.text,mime:UTType(filenameExtension:ext)?.preferredMIMEType ?? "text/plain")
        }
        if ext=="pdf" {
            guard bytes.starts(with:Data("%PDF-".utf8)), let doc=PDFDocument(data:bytes), !doc.isEncrypted, (1...24).contains(doc.pageCount) else {throw AttachmentFailure("仅支持未加密、最多 24 页的文本 PDF。")}
            var text=""
            for i in 0..<doc.pageCount {
                let part=doc.page(at:i)?.string ?? ""
                guard text.utf8.count+part.utf8.count+1<=262144 else {throw AttachmentFailure("PDF 提取文本超过 256 KiB。")}
                text.append(part);text.append("\n")
            }
            return try makeText(text,name:name,kind:.pdf,mime:"application/pdf")
        }
        guard let src=CGImageSourceCreateWithData(bytes as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let type=CGImageSourceGetType(src) as String?, ["public.jpeg","public.png","public.heic","public.heif","org.webmproject.webp","public.tiff","com.compuserve.gif","com.microsoft.bmp"].contains(type),
              CGImageSourceGetCount(src)==1, let props=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any],
              let w=props[kCGImagePropertyPixelWidth as String] as? Int, let h=props[kCGImagePropertyPixelHeight as String] as? Int,
              w>0,h>0,w<=32768,h<=32768,w*h<=48000000,
              let thumb=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:1280] as CFDictionary) else {throw AttachmentFailure("图片无效、超过 4800 万像素或并非静态图片。")}
        let output=NSMutableData()
        guard let dest=CGImageDestinationCreateWithData(output,UTType.jpeg.identifier as CFString,1,nil) else {throw AttachmentFailure("无法创建图片预览。")}
        CGImageDestinationAddImage(dest,thumb,[kCGImageDestinationLossyCompressionQuality:0.80] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {throw AttachmentFailure("图片转换失败。")}
        let a=ChatAttachment(displayName:named(name),kind:.image,mimeType:"image/jpeg",imageData:output as Data)
        try validateBatch([a]); return a
    }
}

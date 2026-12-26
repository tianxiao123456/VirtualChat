import AppKit
import ImageIO
import UniformTypeIdentifiers

struct MarkError: LocalizedError {
    var errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

struct CustomMarkDraft: Codable {
    var original: Data?
    var image: Data?
    var changed = false
    static func current() -> Self { CustomMarkStore.current }
}

enum CustomMarkStore {
    static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("VirtualChatVoice/PrivateMarks/custom.plist")
    static var current: CustomMarkDraft {
        guard let d = try? Data(contentsOf:file), var draft = try? PropertyListDecoder().decode(CustomMarkDraft.self, from:d) else { return CustomMarkDraft() }
        draft.changed = false
        return draft
    }
    static func commit(_ draft: CustomMarkDraft) throws {
        guard draft.changed else { return }
        let dir = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        let data = try PropertyListEncoder().encode(draft)
        try data.write(to:file,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        UserDefaults.standard.set(UUID().uuidString, forKey:"studio.customMark.revision")
    }
}

enum MarkPixels {
    static func load(_ url:URL) throws -> Data {
        let attrs = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard attrs.isRegularFile == true, (attrs.fileSize ?? Int.max) <= 24*1024*1024 else { throw MarkError("请选择不超过 24 MB 的静态图片。") }
        guard let src = CGImageSourceCreateWithURL(url as CFURL,nil), CGImageSourceGetCount(src)==1,
              let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w>0,h>0,w<=16384,h<=16384,w*h<=64000000,
              let thumb = CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:512] as CFDictionary)
        else { throw MarkError("无法读取这张静态图片，或尺寸过大。") }
        return try encode(thumb)
    }
    static func encode(_ image:CGImage, jpeg:Bool=false) throws -> Data {
        let out=NSMutableData()
        guard let dest=CGImageDestinationCreateWithData(out,jpeg ? UTType.jpeg.identifier as CFString : UTType.png.identifier as CFString,1,nil) else {throw MarkError("无法创建缩略图。")}
        CGImageDestinationAddImage(dest,image,nil)
        guard CGImageDestinationFinalize(dest) else {throw MarkError("图片编码失败。")}
        return out as Data
    }
    static func decode(_ data:Data) throws -> CGImage {
        guard let src=CGImageSourceCreateWithData(data as CFData,nil), let im=CGImageSourceCreateImageAtIndex(src,0,nil),im.width<=512,im.height<=512 else {throw MarkError("图标数据无效。")}
        return im
    }
    static func parse(_ text:String) throws -> [Int] {
        struct Answer: Decodable {let rgb:[Int];let confident:Bool}
        guard text.utf8.count<2048, let a=try? JSONDecoder().decode(Answer.self,from:Data(text.utf8)),a.confident,a.rgb.count==3,a.rgb.allSatisfy({(0...255).contains($0)}) else {throw MarkError("视觉模型未能可靠识别纯色背景，原图已保留。")}
        return a.rgb
    }
    static func cut(_ data:Data, color:[Int]?=nil) throws -> Data {
        let im=try decode(data),w=im.width,h=im.height, n=w*h
        guard w>=3,h>=3,let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),let raw=ctx.data else {throw MarkError("图标尺寸过小。")}
        ctx.draw(im,in:CGRect(x:0,y:0,width:w,height:h))
        let p=raw.assumingMemoryBound(to:UInt8.self)
        let edges=(0..<w).flatMap{[$0,(h-1)*w+$0]} + (1..<h-1).flatMap{[$0*w,$0*w+w-1]}
        var groups=[Int:[Int]]()
        for i in edges where p[i*4+3]>=248 {
            let r=Int(p[i*4]),g=Int(p[i*4+1]),b=Int(p[i*4+2]),k=(r>>4)*256+(g>>4)*16+(b>>4)
            var v=groups[k] ?? [0,0,0,0]; v[0]+=r;v[1]+=g;v[2]+=b;v[3]+=1;groups[k]=v
        }
        guard let mode=groups.values.max(by:{$0[3]<$1[3]}) else {throw MarkError("边缘已经透明，未改动原图。")}
        let c=color ?? (0..<3).map{mode[$0]/mode[3]}
        guard c.count==3 else {throw MarkError("背景颜色无效。")}
        func matches(_ i:Int)->Bool {
            let a=Int(p[i*4+3]); guard a>=248 else {return false}
            return (0..<3).allSatisfy{abs(Int(p[i*4+$0])*255/a-c[$0])<=17}
        }
        let seeds=edges.filter(matches)
        guard seeds.count*5>=edges.count else {throw MarkError("边缘没有足够的匹配色，未修改。")}
        var seen=[Bool](repeating:false,count:n), q=[Int]()
        func add(_ i:Int){if !seen[i] && matches(i) {seen[i]=true;q.append(i)}}
        for i in seeds {add(i)}
        var j=0
        while j<q.count {let i=q[j];j+=1;if i%w>0{add(i-1)};if i%w<w-1{add(i+1)};if i>=w{add(i-w)};if i<n-w{add(i+w)}}
        guard q.count<n, (0..<n).contains(where:{!seen[$0] && p[$0*4+3]>16}) else {throw MarkError("未检测到可保留的主体。")}
        for i in q {for k in 0..<4{p[i*4+k]=0}}
        guard let output=ctx.makeImage() else {throw MarkError("抠图失败。")}
        return try encode(output)
    }
}

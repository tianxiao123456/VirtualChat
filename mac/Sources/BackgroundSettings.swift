import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

struct BackgroundPref: Codable, Equatable {
    var selection = "automatic"
    var customPath = ""
    var opacity = 0.17
    var layout = "portrait"
}
struct BackgroundArtwork: Codable, Identifiable {
    var id: String
    var title: String
    var file: String
    var source: String
}
enum BackgroundStore {
    static let assets: [BackgroundArtwork] = {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("Backgrounds") else { return [] }
        if let d = try? Data(contentsOf: root.appendingPathComponent("catalog.json")), let catalog = try? JSONDecoder().decode([BackgroundArtwork].self, from: d) {
            return catalog.filter { URL(fileURLWithPath: $0.file).lastPathComponent == $0.file && FileManager.default.isReadableFile(atPath: root.appendingPathComponent($0.file).path) }
        }
        return ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["png","jpg","jpeg","webp"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { BackgroundArtwork(id:$0.lastPathComponent, title:$0.deletingPathExtension().lastPathComponent, file:$0.lastPathComponent, source:"") }
    }()
    static func chosen(_ pref: BackgroundPref) -> BackgroundArtwork? {
        pref.selection == "automatic" ? assets.first : assets.first { $0.id == pref.selection }
    }
    static func url(_ pref: BackgroundPref) -> URL? {
        if pref.selection == "none" { return nil }
        if pref.selection == "custom" { return pref.customPath.isEmpty ? nil : URL(fileURLWithPath: pref.customPath) }
        guard let item = chosen(pref) else { return nil }
        return Bundle.main.resourceURL?.appendingPathComponent("Backgrounds").appendingPathComponent(item.file)
    }
    // Bounds decoded memory, not compressed file size. The two entries are
    // the active background and at most one settings preview.
    private static let imageCache: NSCache<NSString,NSImage> = {
        let cache=NSCache<NSString,NSImage>();cache.countLimit=2;cache.totalCostLimit=20*1024*1024
        return cache
    }()
    static func trimDecodedCache() { imageCache.removeAllObjects() }
    static func image(_ pref: BackgroundPref) -> NSImage? {
        guard let u = url(pref) else { return nil }
        let key = u.path as NSString
        if let found = imageCache.object(forKey: key) { return found }
        guard let source=CGImageSourceCreateWithURL(u as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              let cg=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:2000,kCGImageSourceShouldCacheImmediately:true] as CFDictionary) else{return nil}
        let image=NSImage(cgImage:cg,size:NSSize(width:CGFloat(cg.width),height:CGFloat(cg.height)))
        imageCache.setObject(image,forKey:key,cost:cg.bytesPerRow*cg.height)
        return image
    }
    static func importImage(_ url: URL) throws -> String {
        let fm = FileManager.default
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= 60 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:2000
              ] as CFDictionary) else {
            throw NSError(domain:"VirtualChatBackground",code:1,userInfo:[NSLocalizedDescriptionKey:"请选择 60 MB 以下的可读取图片。"])
        }
        let dir = try fm.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            .appendingPathComponent("VirtualChatCompanion/Backgrounds",isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        let target = dir.appendingPathComponent(UUID().uuidString + ".png")
        guard let dest = CGImageDestinationCreateWithURL(target as CFURL,UTType.png.identifier as CFString,1,nil) else {
            throw NSError(domain:"VirtualChatBackground",code:2,userInfo:[NSLocalizedDescriptionKey:"无法保存背景图。"])
        }
        CGImageDestinationAddImage(dest,thumbnail,nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain:"VirtualChatBackground",code:3,userInfo:[NSLocalizedDescriptionKey:"背景图片保存失败。"])
        }
        return target.path
    }
}
struct ArtworkLayer: View {
    let pref: BackgroundPref
    var body: some View {
        GeometryReader { geo in
            if let art = BackgroundStore.image(pref) {
                let alpha = min(0.28,max(0.04,pref.opacity))
                if pref.layout == "fill" {
                    Image(nsImage: art).resizable().scaledToFill().frame(width:geo.size.width,height:geo.size.height)
                        .clipped().opacity(alpha*0.85)
                } else {
                    Image(nsImage: art).resizable().scaledToFit()
                        .frame(width:geo.size.width*0.67,height:geo.size.height*0.94, alignment:.bottomTrailing)
                        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
                        .mask(LinearGradient(stops:[.init(color:.clear,location:0),.init(color:.clear,location:0.24),.init(color:.black,location:0.58),.init(color:.black,location:1)],startPoint:.leading,endPoint:.trailing))
                        .opacity(alpha)
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
struct BackgroundSettingsView: View {
    @Binding var background: BackgroundPref
    @State private var error = ""
    var body: some View {
        Section("背景图") {
            Picker("背景", selection:$background.selection) {
                Text("自动 · VirtualChat 伙伴精选").tag("automatic")
                Text("无背景图").tag("none")
                ForEach(BackgroundStore.assets) { item in Text(item.title).tag(item.id) }
                Text("自定义图片").tag("custom")
            }
            if background.selection == "custom" {
                HStack {
                    Text(background.customPath.isEmpty ? "尚未添加图片" : "已导入自定义图片").foregroundStyle(.secondary)
                    Spacer()
                    Button("选择图片…") { choose() }
                }
            }
            Button { choose() } label: { Label("导入自定义背景图",systemImage:"photo.badge.plus") }
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.caption) }
            if background.selection != "none" {
                Picker("布局", selection:$background.layout) {
                    Text("右侧立绘").tag("portrait"); Text("全幅背景").tag("fill")
                }.pickerStyle(.segmented)
                HStack {
                    Text("透明度")
                    Slider(value:$background.opacity,in:0.04...0.28,step:0.01)
                    Text(String(Int((background.opacity*100).rounded())) + "%").font(.caption.monospacedDigit()).frame(width:42).fixedSize(horizontal:true,vertical:false)
                }
                ZStack(alignment:.leading) {
                    RoundedRectangle(cornerRadius:12).fill(Color(nsColor:.windowBackgroundColor))
                    ArtworkLayer(pref:background).clipShape(RoundedRectangle(cornerRadius:12))
                    VStack(alignment:.leading,spacing:8) {
                        Text("背景效果预览").font(.headline)
                        Text("文字始终清晰可读。").foregroundStyle(.secondary).font(.caption)
                    }.padding(15)
                }.frame(height:125).overlay(RoundedRectangle(cornerRadius:12).strokeBorder(.primary.opacity(0.1)))
                if let source = BackgroundStore.chosen(background)?.source, let link = URL(string:source), link.scheme == "https" {
                    Link("立绘来源",destination:link).font(.caption)
                }
                Text("背景仅影响应用内容区；聊天气泡、输入框与编辑器保持清晰。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func choose() {
        let panel = NSOpenPanel(); panel.title="选择背景图"; panel.allowedContentTypes=[.image]; panel.canChooseDirectories=false; panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { background.customPath = try BackgroundStore.importImage(url); background.selection = "custom"; error="" }
        catch { self.error = error.localizedDescription }
    }
}

import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers
@main struct BackdropFixture {
    @MainActor static func main() throws {
        let root=URL(fileURLWithPath:CommandLine.arguments[1]);let source=root.appendingPathComponent("large.png")
        let cs=CGColorSpaceCreateDeviceRGB();let c=CGContext(data:nil,width:3000,height:2500,bitsPerComponent:8,bytesPerRow:0,space:cs,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red:0.2,green:0.7,blue:0.3,alpha:0.8);c.fill(CGRect(x:0,y:0,width:3000,height:2500));let image=c.makeImage()!
        let dest=CGImageDestinationCreateWithURL(source as CFURL,UTType.png.identifier as CFString,1,nil)!;CGImageDestinationAddImage(dest,image,nil);precondition(CGImageDestinationFinalize(dest))
        var pref=BackgroundPref();pref.selection="custom";pref.customPath=source.path
        let first=BackgroundStore.image(pref)!;let second=BackgroundStore.image(pref)!
        precondition(first===second);precondition(first.size.width==2000 && first.size.height<2000)
        pref.selection="none";precondition(BackgroundStore.image(pref)==nil)
        print("PASS custom large background decode capped to 2000px, cache reuse and none")
    }
}

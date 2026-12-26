import AppKit
@main struct Smoke {
    static func main() throws {
        let ctx=CGContext(data:nil,width:9,height:9,bitsPerComponent:8,bytesPerRow:36,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        ctx.setFillColor(CGColor(srgbRed:1,green:1,blue:1,alpha:1));ctx.fill(CGRect(x:0,y:0,width:9,height:9))
        ctx.setFillColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1));ctx.fill(CGRect(x:2,y:2,width:5,height:5))
        ctx.setFillColor(CGColor(srgbRed:1,green:1,blue:1,alpha:1));ctx.fill(CGRect(x:4,y:4,width:1,height:1))
        ctx.clear(CGRect(x:3,y:3,width:1,height:1))
        let input=try MarkPixels.encode(ctx.makeImage()!)
        let c=try MarkPixels.parse("{\"rgb\":[255,255,255],\"confident\":true}")
        for color in [nil,c] as [[Int]?] {
            let im=try MarkPixels.decode(MarkPixels.cut(input,color:color))
            ctx.clear(CGRect(x:0,y:0,width:9,height:9));ctx.draw(im,in:CGRect(x:0,y:0,width:9,height:9))
            let b=ctx.data!.assumingMemoryBound(to:UInt8.self)
            precondition(b[3]==0 && b[(4*9+4)*4]==255 && b[(4*9+4)*4+3]==255)
            precondition((0..<81).filter{b[$0*4+3]>0}.count==24)
        }
        for bad in ["{}", "{\"rgb\":[256,2,3],\"confident\":true}", "{\"rgb\":[1,2,3],\"confident\":false}"] {
            precondition((try? MarkPixels.parse(bad))==nil)
        }
        print("PASS: local + mocked API RGB; exterior cleared; enclosed matching color and existing alpha preserved; malformed responses rejected")
    }
}

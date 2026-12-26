import Foundation
import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
@main struct Smoke {
    @MainActor static func main() throws {
        let colors=["#000000","#FFFFFF","#FF0000","#00FF00","#0000FF","#9A6BD4","#407852","#FFD67A"]
        for hex in colors{
            let rgb=StudioRGB(hex:hex)!
            precondition(rgb.hex==hex)
            let hsv=rgb.hsv
            precondition(StudioRGB.hsv(hsv.h,hsv.s,hsv.v).hex==hex)
            precondition(rgb.readable(dark:false).contrast(against:.init(0.97,0.97,0.98))>=4.5)
            precondition(rgb.readable(dark:true).contrast(against:.init(0.14,0.14,0.15))>=4.5)
        }
        precondition(StudioRGB(hex:"GHIJKL")==nil && StudioRGB(hex:"#123")==nil)
        var pixels=[UInt8]()
        for _ in 0..<100{pixels += [0,0,0,0]}
        for _ in 0..<45{pixels += [30,180,90,255]}
        for _ in 0..<20{pixels += [255,255,255,255]}
        for _ in 0..<3{pixels += [255,0,0,255]}
        let color=StudioToneMatcher.dominant(pixels)!
        precondition(color.hsv.h>0.27 && color.hsv.h<0.48)
        precondition(StudioToneMatcher.dominant([0,0,0,0])==nil)
        var tone=StudioTonePreference();precondition(!tone.isCustom)
        tone.setManual(.init(0.7,0.2,0.4));tone.autoMatch=true;tone.matchedHex=color.hex;precondition(tone.isCustom)
        precondition(tone.rgb.hex==color.hex)
        let saved=try JSONEncoder().encode(tone);precondition(StudioTonePreference.load(saved)==tone)
        tone.setManual(.init(0,0.5,1));precondition(!tone.autoMatch && tone.matchedHex==nil && tone.isCustom)
        let remembered=tone.manualHex;tone.restoreApple();precondition(!tone.isCustom && tone.manualHex==remembered)
        var automatic=StudioTonePreference()
        automatic.setAuto(true,background:BackgroundPref(selection:"none"));precondition(automatic.isCustom)
        automatic.setAuto(false,background:BackgroundPref(selection:"none"));precondition(!automatic.isCustom)
        let old=Data("{\"manualHex\":\"#407852\",\"autoMatch\":false}".utf8)
        precondition(!StudioTonePreference.load(old).isCustom)
        let selected=Data("{\"manualHex\":\"#7B63A7\",\"autoMatch\":false}".utf8)
        precondition(StudioTonePreference.load(selected).isCustom)
        precondition(StudioTonePreference.load(Data("broken".utf8))==StudioTonePreference())
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent("tone-fixture-"+UUID().uuidString+".png")
        defer{try? FileManager.default.removeItem(at:temp)}
        let ctx=CGContext(data:nil,width:40,height:40,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red:0.65,green:0.22,blue:0.75,alpha:1);ctx.fill(CGRect(x:0,y:0,width:40,height:40))
        let dest=CGImageDestinationCreateWithURL(temp as CFURL,UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(dest,ctx.makeImage()!,nil);precondition(CGImageDestinationFinalize(dest))
        tone.autoMatch=true;tone.match(BackgroundPref(selection:"custom",customPath:temp.path))
        precondition(tone.rgb.hsv.h>0.7 && tone.rgb.hsv.h<0.9)
        tone.match(BackgroundPref(selection:"none"));precondition(tone.matchedHex==nil)
        print("PASS: HEX/HSV round-trip, light/dark contrast, transparent-pixel filtering, real PNG matching, automatic fallback, persistence")
    }
}

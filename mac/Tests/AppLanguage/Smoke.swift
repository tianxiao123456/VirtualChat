import AppKit
import Foundation
import SwiftUI
import Vision

@main struct Smoke {
    @MainActor static func main() {
        let expected: [AppLanguage:String] = [.simplifiedChinese:"设置", .traditionalChinese:"設置", .english:"Settings", .japanese:"設定", .french:"Réglages", .korean:"설정", .german:"Einstellungen"]
        precondition(AppLanguage.allCases.count == 7)
        let key = "设置"
        func render(_ view: Text, locale: Locale) -> Data? {
            let renderer = ImageRenderer(content:view.font(.system(size:22)).environment(\.locale, locale).frame(width:280,height:80).background(Color.white).foregroundStyle(Color.black))
            return renderer.nsImage?.tiffRepresentation
        }
        var rasterCount=0;var exact=0
        for lang in AppLanguage.allCases {
            let value=AppLanguage.localized(key,locale:lang.locale)
            precondition(value == expected[lang], "\(lang.rawValue): \(value)")
            let title=AppLanguage.localized("工作区",locale:lang.locale)
            precondition(!title.isEmpty)
            let direct=render(Text("设置"),locale:lang.locale)
            let dynamic=render(Text(LocalizedStringKey(key)),locale:lang.locale)
            let explicit=render(Text(verbatim:value),locale:lang.locale)
            if let direct,let dynamic,let explicit {
                rasterCount+=1
                if direct==explicit && dynamic==explicit {exact += 1}
                print("SwiftUI \(lang.rawValue) direct/dynamic =",direct==explicit, dynamic==explicit)
                if direct != explicit {
                    for candidate in AppLanguage.allCases {
                        let candidateValue=AppLanguage.localized(key,locale:candidate.locale)
                        if render(Text(verbatim:candidateValue), locale:lang.locale)==direct { print("SwiftUI fallback appears as",candidate.rawValue,candidateValue) }
                    }
                    let d=NSBitmapImageRep(data:direct),e=NSBitmapImageRep(data:explicit)
                    if let d,let e {
                        print("Raster sizes",d.pixelsWide,d.pixelsHigh,e.pixelsWide,e.pixelsHigh)
                        for (index,bitmap) in [d,e].enumerated() {
                            let imageURL=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("build/language-test-ja-\(index).png")
                            if let png=bitmap.representation(using:.png,properties:[:]) { try? png.write(to:imageURL) }
                            if let cg=bitmap.cgImage {
                                let request=VNRecognizeTextRequest()
                                request.recognitionLevel = .accurate
                                request.recognitionLanguages = ["ja-JP"]
                                try? VNImageRequestHandler(cgImage:cg).perform([request])
                                print("Japanese OCR",request.results?.compactMap{$0.topCandidates(1).first?.string} ?? [])
                            }
                        }
                    }
                }
            }
            print("PASS \(lang.displayName): \(value) / \(title)")
        }
        precondition(AppLanguage.resolve("zh_HK") == .traditionalChinese)
        precondition(AppLanguage.resolve("en_US") == .english)
        precondition(AppLanguage.resolve("unknown") == .simplifiedChinese)
        print("Readable localized resources: 7/7; SwiftUI raster comparison \(exact)/\(rasterCount).")
    }
}

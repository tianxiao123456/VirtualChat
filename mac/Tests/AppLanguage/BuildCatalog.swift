import Foundation
// Source catalogue keys are original Simplified Chinese UI literals. Traditional
// Chinese uses Foundation's ICU Hans-Hant transliterator; review regional wording separately.
let arg = CommandLine.arguments
guard arg.count == 3 else { fatalError("usage: build-catalog <catalog.tsv> <Resources>") }
let input=try String(contentsOfFile:arg[1], encoding:.utf8)
let resources=URL(fileURLWithPath:arg[2], isDirectory:true)
let languages=["zh-Hans","zh-Hant","en","ja","fr","ko","de"]
var lines=[String:[String]]()
var allKeys=Set<String>()
func escape(_ value:String)->String {
    value.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"").replacingOccurrences(of:"\n",with:"\\n")
}
for (i,line) in input.split(whereSeparator:\.isNewline).enumerated() {
    let fields=line.split(separator:"|",omittingEmptySubsequences:false).map(String.init)
    guard fields.count == 6, !fields.contains(where:{$0.isEmpty}) else { fatalError("Malformed catalogue row \(i+1)") }
    let key=fields[0]
    guard allKeys.insert(key).inserted else {fatalError("Duplicate key: \(key)")}
    guard let traditional=key.applyingTransform(StringTransform("Hans-Hant"), reverse:false) else {fatalError("Traditional conversion unavailable")}
    let translations=[key,traditional]+fields.dropFirst()
    for (lang,translation) in zip(languages,translations) {
        lines[lang,default:[]].append("\"\(escape(key))\" = \"\(escape(translation))\";")
    }
}
for language in languages {
    let directory=resources.appendingPathComponent(language+".lproj",isDirectory:true)
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    try (lines[language]!.sorted().joined(separator:"\n")+"\n").write(to:directory.appendingPathComponent("Localizable.strings"),atomically:true,encoding:.utf8)
}
print("Generated \(allKeys.count) keys × \(languages.count) languages")

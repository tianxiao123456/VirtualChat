import Foundation
import NaturalLanguage

/// Incremental raw-text segmentation for the speech queue. The visible reply and
/// conversational history remain the original API text. Every raw character is
/// retained in a returned segment or in tail; speech-only normalization happens
/// after the boundary is chosen.
struct CallSpeechSegmenter {
    private(set) var tail = ""
    private var first: Bool
    private var previousUnits=0
    private var budgetHint:Int?
    init(first: Bool = true) { self.first = first }

    mutating func consume(_ delta: String, final: Bool = false, settled: Bool = false, naturalBudget:Int?=nil) -> [String] {
        budgetHint=naturalBudget
        tail += delta
        var segments = [String]()
        // A nonstream fallback can deliver a large answer in one callback.
        // Scan a bounded leading window and advance a Substring cursor so
        // each phrase does not copy/rescan the entire remaining response.
        var remainder=tail[...]
        while !remainder.isEmpty {
            let end=remainder.index(remainder.startIndex,offsetBy:384,limitedBy:remainder.endIndex) ?? remainder.endIndex
            let limited=end != remainder.endIndex
            var chars=Array(remainder[..<end])
            let budget=first ? nil:(budgetHint ?? (previousUnits>0 && previousUnits<=8 ? 12:nil))
            var cut=Self.cut(chars,first:first,final:final && !limited,settled:settled && !limited,naturalBudget:budget)
            if cut == nil && limited {
                // An unusually long atomic URL/code block may cross the
                // window. Inspect the whole token only in this exceptional
                // case, preserving its real boundary.
                chars=Array(remainder)
                cut=Self.cut(chars,first:first,final:final,settled:settled,naturalBudget:budget)
            }
            guard let cut,cut>0,cut<=chars.count else{
                if final{segments.append(String(remainder));remainder=remainder[remainder.endIndex...]}
                break
            }
            let boundary=remainder.index(remainder.startIndex,offsetBy:cut)
            let raw=String(remainder[..<boundary])
            remainder=remainder[boundary...]
            segments.append(raw)
            if raw.contains(where:{$0.isLetter || $0.isNumber}){first=false;previousUnits=Self.workloadUnits(raw)}
        }
        tail=String(remainder)
        return segments
    }
    /// A clear East Asian sentence stop at a delta edge may settle after a
    /// tiny coalescing window. Ambiguous periods, partial URLs and decimals
    /// never settle without lexical lookahead or explicit response completion.
    var hasSettlingBoundary: Bool {
        guard !tail.isEmpty else { return false }
        let chars = Array(tail)
        let budget=first ? nil:(budgetHint ?? (previousUnits>0 && previousUnits<=8 ? 12:nil))
        return Self.cut(chars, first: first, final: false, settled: true,naturalBudget:budget) != nil
    }
    /// Permit a very short opening acknowledgement to coalesce into the
    /// next natural clause, but never indefinitely wait for a provider.
    var settlingDelayMilliseconds:Int{
        guard first else{return 65}
        var m=Measure()
        for c in tail{m.add(c)}
        // Only shorten the wait for a complete first sentence with an
        // unambiguous CJK stop. Keep the coalescing window for short fillers.
        if (4...8).contains(m.east),m.words==0,let last=tail.last,"。！？".contains(last){return 24}
        return (m.words==0 && m.east>0 && m.east<=2) || (m.east==0 && m.words==1) ? 160:65
    }
    /// A bounded, content-free synthesis-work estimate, not a time guarantee.
    /// Han/kana/Hangul count per grapheme; words/letters cover English.
    static func workloadUnits(_ text:String)->Int{
        var m=Measure()
        for c in text{m.add(c)}
        return max(1,m.east+max(3*m.words,(m.letters+2)/3))
    }

    private enum SpanKind { case url, code }
    private struct Span {
        let range: Range<Int>
        let kind: SpanKind
        let openAtEdge: Bool
    }
    private static let hardPunctuation: Set<Character> = Set("。！？!?…")
    private static let mediumPunctuation: Set<Character> = Set("；;：:\n")
    private static let weakPunctuation: Set<Character> = Set("，,、")
    private static let closers: Set<Character> = Set("”’」』）》】〕〉）)]}\"'")
    private static let westernAbbreviations:Set<String> = [
        "mr","mrs","ms","dr","prof","sr","jr","st","mt","vs","no","fig","eq","e.g","i.e",
        "etc","approx","inc","ltd","co","dept","vol","pp","a.m","p.m","u.s","u.k",
        "jan","feb","mar","apr","jun","jul","aug","sep","sept","oct","nov","dec","al","cf"
    ]

    private static func ascii(_ c: Character) -> Unicode.Scalar? {
        guard c.unicodeScalars.count == 1, let scalar = c.unicodeScalars.first, scalar.value < 128 else { return nil }
        return scalar
    }
    private static func asciiAlnum(_ c: Character) -> Bool {
        guard let u=ascii(c)?.value else { return false }
        return (48...57).contains(u) || (65...90).contains(u) || (97...122).contains(u)
    }
    private static func asciiLetter(_ c:Character)->Bool{
        guard let u=ascii(c)?.value else{return false}
        return (65...90).contains(u)||(97...122).contains(u)
    }
    private static func asciiDigit(_ c:Character)->Bool{
        guard let u=ascii(c)?.value else{return false}
        return (48...57).contains(u)
    }
    private static func eastAsian(_ c: Character) -> Bool {
        c.unicodeScalars.contains {
            (0x3400...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) ||
            (0x20000...0x323AF).contains($0.value) || (0x3040...0x30FF).contains($0.value) ||
            (0xAC00...0xD7AF).contains($0.value)
        }
    }
    private static func emoji(_ c:Character)->Bool{
        c.unicodeScalars.contains{$0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value>127) || $0.value==0xFE0F || $0.value==0x200D || $0.value==0x20E3}
    }
    private static func hasPrefix(_ a:[Character],_ i:Int,_ literal:String)->Bool{
        let chars=Array(literal)
        guard i+chars.count<=a.count else{return false}
        return String(a[i..<i+chars.count]).lowercased()==literal
    }
    private static func urlChar(_ c:Character)->Bool{
        asciiAlnum(c) || "-._~:/?#[]@!$&'()*+,;=%".contains(c)
    }
    /// URLs are ASCII/percent-encoded URI tokens. Preserve trailing ordinary
    /// punctuation and adjacent Chinese text. Never classify a terminal period
    /// while the URI is still being streamed.
    private static func spans(_ a:[Character], final:Bool)->[Span]{
        var result=[Span](),i=0
        while i<a.count{
            if a[i]=="`",i+2<a.count,a[i+1]=="`",a[i+2]=="`"{
                var j=i+3
                while j+2<a.count && !(a[j]=="`" && a[j+1]=="`" && a[j+2]=="`"){j+=1}
                let closed=j+2<a.count
                let end=closed ? j+3:a.count
                result.append(.init(range:i..<end,kind:.code,openAtEdge:!closed && !final))
                i=end;continue
            }
            var prefix=0
            if a[i]=="h" || a[i]=="H" {
                if hasPrefix(a,i,"https://"){prefix=8}
                else if hasPrefix(a,i,"http://"){prefix=7}
            }else if (a[i]=="w" || a[i]=="W") && hasPrefix(a,i,"www."){prefix=4}
            if prefix>0{
                var j=i+prefix
                while j<a.count && urlChar(a[j]){j+=1}
                let open=(j==a.count && !final)
                var end=j
                if !open{
                    // Preserve punctuation belonging to the surrounding sentence.
                    var opens=0,closes=0,brackets=0,bracketCloses=0
                    for c in a[i..<end]{
                        switch c{case "(":opens+=1;case ")":closes+=1;case "[":brackets+=1;case "]":bracketCloses+=1;default:break}
                    }
                    while end>i+prefix{
                        let c=a[end-1]
                        if ".,!?;:".contains(c){end-=1;continue}
                        if c==")",closes>opens{closes-=1;end-=1;continue}
                        if c=="]",bracketCloses>brackets{bracketCloses-=1;end-=1;continue}
                        break
                    }
                }
                if end>i+prefix || open{
                    result.append(.init(range:i..<end,kind:.url,openAtEdge:open))
                    i=end;continue
                }
            }
            i+=1
        }
        return result
    }

    private struct Measure {
        var east=0
        var words=0
        var letters=0
        var inWord=false
        var units:Int{east+3*words}
        mutating func add(_ c:Character){
            if eastAsian(c){east+=1;inWord=false}
            else if c.isLetter || c.isNumber{
                letters+=1
                if !inWord{words+=1};inWord=true
            }else if c=="'" || c=="’" || c=="-" || c=="."{ /* don't split a contraction, number or abbreviation */ }
            else{inWord=false}
        }
        mutating func addProtected(){words+=1;letters+=4;inWord=false}
        var strong:Bool{east>=5 || words>=3 || units>=7}
        var shortSentence:Bool{east>=3 || words>=2}
        func weak(_ first:Bool,_ naturalBudget:Int?)->Bool{
            if first{return east>=7 || words>=4 || units>=10}
            guard let naturalBudget else{return east>=22 || words>=8 || units>=25}
            // If the preceding WAV is short, an existing comma/semicolon at
            // ~8–18 units is a useful natural stop. No invented punctuation.
            let threshold=max(8,min(22,naturalBudget-2))
            return units>=threshold
        }
    }

    private static func priorWord(_ a:[Character],_ i:Int)->String{
        var j=i
        while j>0 && (asciiAlnum(a[j-1]) || a[j-1]=="."){j-=1}
        return String(a[j..<i]).lowercased()
    }
    private static func listMarker(_ a:[Character],_ i:Int)->Bool{
        // Numeric/letter or Chinese ordinal at the start of a numbered line.
        var j=i
        while j>0 && !a[j-1].isNewline{j-=1}
        let prefix=Array(a[j..<i].drop(while:{$0.isWhitespace}))
        guard !prefix.isEmpty,prefix.count<=3 else{return false}
        if prefix.allSatisfy(asciiDigit){return true}
        if prefix.count==1,prefix[0].isLetter,!eastAsian(prefix[0]){return true}
        return prefix.allSatisfy{"一二三四五六七八九十".contains($0)}
    }
    private static func validPeriod(_ a:[Character],_ i:Int,final:Bool)->Bool{
        if i>0, i+1<a.count, asciiAlnum(a[i-1]), asciiAlnum(a[i+1]){return false}
        if listMarker(a,i){return false}
        let prior=priorWord(a,i)
        if westernAbbreviations.contains(prior){return false}
        let parts=prior.split(separator:".",omittingEmptySubsequences:true)
        if parts.count>=1,parts.allSatisfy({$0.count==1 && $0.first.map(asciiLetter)==true}){return false}
        // A lone dot at a delta boundary may be decimal, initialism or domain.
        if i+1==a.count && !final{return false}
        if i>0,a[i-1]==".",i+1==a.count,!final{return false}
        return true
    }
    private static func decimalComma(_ a:[Character],_ i:Int,final:Bool)->Bool{
        guard i>0,asciiDigit(a[i-1]) else{return false}
        if i+1==a.count{return !final}
        return asciiDigit(a[i+1])
    }

    private static func attachedEnd(_ a:[Character],after i:Int)->Int{
        var j=i+1, sawWhitespace=false
        while j<a.count {
            let ch=a[j]
            if ch.isWhitespace{ sawWhitespace=true;j+=1;continue }
            if sawWhitespace { break }
            if hardPunctuation.contains(ch) || ch=="." || closers.contains(ch) || emoji(ch) { j+=1;continue }
            break
        }
        return j
    }
    private static func hasContent(_ a:[Character],from i:Int)->Bool{
        guard i<a.count else{return false}
        return a[i...].contains{$0.isLetter || $0.isNumber}
    }

    private static func cut(_ a:[Character],first:Bool,final:Bool,settled:Bool,naturalBudget:Int?=nil)->Int?{
        guard !a.isEmpty else{return nil}
        let protected=spans(a,final:final)
        var mask=Array(repeating:false,count:a.count)
        for span in protected{for i in span.range{mask[i]=true}}
        var measure=Measure(),units=Array(repeating:0,count:a.count+1)
        var i=0,spanIndex=0
        var unsettledTerminalEdge=false
        while i<a.count{
            if spanIndex<protected.count,protected[spanIndex].range.lowerBound==i{
                let span=protected[spanIndex];measure.addProtected()
                for j in span.range{units[j+1]=measure.units}
                i=span.range.upperBound;spanIndex+=1;continue
            }
            let ch=a[i]
            measure.add(ch);units[i+1]=measure.units
            let settledEastAsianPeriod=settled && i>0 && eastAsian(a[i-1])
            let tinyEnglishStop=settled && first && ch=="." &&
                ["ok","okay","yes","no","sure","thanks","hello","bye"].contains(priorWord(a,i)) &&
                measure.words==1 && measure.east==0
            let isPeriod=ch=="." && validPeriod(a,i,final:final || settledEastAsianPeriod || tinyEnglishStop)
            let strong=hardPunctuation.contains(ch) || isPeriod
            let medium=mediumPunctuation.contains(ch) || ch.isNewline
            let weak=weakPunctuation.contains(ch)
            if strong || medium || weak{
                // Do not rediscover an inner dot of an ellipsis as a new
                // boundary, nor split decimal/thousands numbers or list marks.
                if ch=="." && i>0 && a[i-1]=="." {i+=1;continue}
                if (ch=="," || ch=="，" || ch==".") && decimalComma(a,i,final:final){i+=1;continue}
                if (ch=="、" || ch==".") && listMarker(a,i){i+=1;continue}
                if ch==":" && ["http","https"].contains(priorWord(a,i)){i+=1;continue}
                let end=attachedEnd(a,after:i)
                let edge=end==a.count
                let trailingSpace=a.last?.isWhitespace==true
                // A group of sentence stops, quotes and emoji can span
                // arbitrary provider deltas; settle only after a small pause.
                let hasEllipsis = ch=="…" || (ch=="." && i+2<a.count && a[i+1]=="." && a[i+2]==".")
                let periodClosed=(i+1<a.count && (closers.contains(a[i+1]) || emoji(a[i+1])))
                let confirmedStrong = !edge || final || trailingSpace ||
                    (settled && (ch != "." || hasEllipsis || periodClosed || settledEastAsianPeriod || tinyEnglishStop))
                let tinyOpening=first && edge && settled && measure.units>0 && (ch != "." || settledEastAsianPeriod || tinyEnglishStop)
                let sufficient=strong ? (measure.strong || (first && measure.east>=4 && "。！？".contains(ch)) || (edge && settled && measure.shortSentence) || tinyOpening) :
                    (medium ? (ch.isNewline ? measure.strong : measure.weak(first,naturalBudget)) : measure.weak(first,naturalBudget))
                let confirmed=strong ? confirmedStrong :
                    (!edge || final || trailingSpace || (first && ch=="，") || settled)
                if sufficient && strong && edge && !confirmedStrong{unsettledTerminalEdge=true}
                if sufficient && confirmed{
                    // Keep the final tiny suffix with its current phrase instead
                    // of scheduling another inference for only punctuation.
                    if final,!hasContent(a,from:end){return a.count}
                    if final,end<a.count,a.count<90,Self.workloadUnits(String(a[end...]))<=3{return a.count}
                    if end>i,i+1<a.count && mask[i+1] && end>i+1{i+=1;continue}
                    return end
                }
            }
            i+=1
        }
        let soft=first ? 26:48
        let hard=first ? 110:190
        // A strong stop that arrives as the last delta character needs only
        // the bounded settling window. Cutting at an arbitrary earlier
        // lexical threshold now creates an extremely short leftover WAV.
        if unsettledTerminalEdge,a.count<hard,!settled,!final{return nil}
        // Natural punctuation wins. For punctuation-free answers, prefer a
        // previous lexical boundary instead of waiting indefinitely or
        // splitting an English word. A pathological single token has a
        // grapheme-safe hard bound, except open URLs/code which remain atomic.
        guard measure.units>=soft || a.count>=hard else{return nil}
        let wanted=first ? 22:42
        let minUnits=first ? 10:16
        let cap=min(a.count-1,hard-8)
        guard cap>0 else{return nil}
        let protectedCuts: Set<Int> = Set(protected.flatMap{span in
            // A complete URI/code may end on a boundary; an open one cannot.
            Array((span.range.lowerBound+1)..<span.range.upperBound) + (span.openAtEdge ? [span.range.upperBound] : [])
        })
        func safe(_ cut:Int)->Bool{
            guard cut>0,cut<=cap,!protectedCuts.contains(cut),units[cut]>=minUnits else{return false}
            let next=a[cut]
            return !hardPunctuation.contains(next) && !mediumPunctuation.contains(next) && !weakPunctuation.contains(next) &&
                !closers.contains(next) && !emoji(next)
        }
        var candidates=[Int]()
        for j in 1...cap where a[j-1].isWhitespace && safe(j){candidates.append(j)}
        if a.contains(where:eastAsian){
            // Use Apple's local tokenizer only on the rare hard-fallback
            // path, not for every network delta or normal sentence boundary.
            let raw=String(a),tokenizer=NLTokenizer(unit:.word)
            tokenizer.string=raw
            tokenizer.enumerateTokens(in:raw.startIndex..<raw.endIndex){range,_ in
                let j=raw.distance(from:raw.startIndex,to:range.upperBound)
                if safe(j){candidates.append(j)}
                return j<=cap
            }
        }
        if let candidate=candidates.filter({units[$0]<=wanted}).max(){return candidate}
        if let candidate=candidates.filter({units[$0]<=wanted+8}).min(){return candidate}
        // No legal lexical boundary: preserve the atomic token instead of
        // inventing a split through English, a number, or a protected span.
        // API reply length is independently bounded.
        return nil
    }

    /// Normalization is speech-only. Preserve numerical values, abbreviations,
    /// English words and trailing punctuation. Raw response remains untouched.
    static func spokenText(_ raw:String)->String{
        let chars=Array(raw)
        var out="",cursor=0
        for span in spans(chars,final:true){
            out += String(chars[cursor..<span.range.lowerBound])
            out += span.kind == .url ? "链接":"（代码略）"
            cursor=span.range.upperBound
        }
        out += String(chars[cursor...])
        // Strip paired formatting markers, rather than removing meaningful
        // symbols such as C#, 3*4, or a negative sign.
        for pattern in ["\\*\\*([^*]+)\\*\\*","__([^_]+)__","~~([^~]+)~~","(?<![\\w*])\\*([^*]+)\\*(?![\\w*])","(?<![\\w_])_([^_]+)_(?![\\w_])","`([^`]+)`"]{
            out=out.replacingOccurrences(of:pattern,with:"$1",options:.regularExpression)
        }
        out=out.replacingOccurrences(of:"(?m)^\\s*(?:#{1,6}\\s+|[-*•]\\s+)",with:"",options:.regularExpression)
        // Emoji remain in the displayed full reply and raw segments; do not
        // create a standalone model utterance for unpronounceable emoji.
        out=String(out.filter{!emoji($0)})
        out=out.trimmingCharacters(in:.whitespacesAndNewlines)
        guard out.unicodeScalars.contains(where:{CharacterSet.alphanumerics.contains($0)}) else{return ""}
        return out
    }
}

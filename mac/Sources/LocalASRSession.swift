import Foundation
import Darwin


/// Conservative inverse text normalization, shared by all local speech inputs.
/// The model already emitting ASCII digits is left untouched. Numeric-looking
/// substrings embedded in ordinary words/idioms are not blindly replaced;
/// ambiguity (e.g. "一百二" or "one of") is kept as spoken.
enum ASRNumberFormatter {
    private static let zhDigits:[Character:Int] = ["零":0,"〇":0,"一":1,"二":2,"两":2,"三":3,"四":4,"五":5,"六":6,"七":7,"八":8,"九":9,"幺":1]
    private static let zhSmall:[Character:Int] = ["十":10,"百":100,"千":1000]
    private static let zhLarge:[Character:Int] = ["万":10000,"亿":100000000]
    private static let zhDigitPattern = "[零〇一二两三四五六七八九幺0-9]"
    private static let zhIntegerPattern = "[零〇一二两三四五六七八九十百千万亿0-9]+"
    private static let enSmall:[String:Int] = ["zero":0,"oh":0,"one":1,"two":2,"three":3,"four":4,"five":5,"six":6,"seven":7,"eight":8,"nine":9,"ten":10,"eleven":11,"twelve":12,"thirteen":13,"fourteen":14,"fifteen":15,"sixteen":16,"seventeen":17,"eighteen":18,"nineteen":19,"twenty":20,"thirty":30,"forty":40,"fifty":50,"sixty":60,"seventy":70,"eighty":80,"ninety":90]
    private static let enDigits = "(?:zero|oh|one|two|three|four|five|six|seven|eight|nine|[0-9])"
    private static let enAtoms = "(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|million|billion)"
    private static func re(_ pattern:String,english:Bool=false)->NSRegularExpression{
        // The patterns are internal constants, not arbitrary model strings.
        try! NSRegularExpression(pattern:pattern,options:english ? [.caseInsensitive] : [])
    }
    private static let zhID = re("((?:手机(?:号码)?|电话号码|电话|验证码|密码|编号|账号|帐号|工单(?:号)?|订单(?:号)?|身份证(?:号)?|邮编|序列号|车牌号|学号|房间号)(?:是|为|等于)?[：:\\s]*)("+zhDigitPattern+"(?:[ \\t]*"+zhDigitPattern+"){1,31})(?![零〇一二两三四五六七八九幺0-9十百千万亿])")
    private static let zhVersion = re("((?:版本(?:号|號)?|version|v)[：:\\s]*)("+zhDigitPattern+"{1,8}(?:[点點.]"+zhDigitPattern+"{1,8}){2,7})",english:true)
    private static let zhDecimal = re("(?<![零〇一二两三四五六七八九十百千万亿0-9])([负負-]?)("+zhIntegerPattern+")[点點]("+zhDigitPattern+"{1,16})(?![零〇一二两三四五六七八九0-9十百千万亿分秒钟鐘])")
    private static let zhUnit = re("(?<![零〇一二两三四五六七八九十百千万亿0-9])([负負-]?)("+zhIntegerPattern+")(?=(?:年|月|日|号|號|点半|点钟|點半|點鐘|分(?:钟|鐘)?|秒|毫秒|小时|小時|天|岁|歲|公里|千米|厘米|毫米|米|千克|公斤|克|毫克|毫升|升|度|元|块钱|塊錢|美元|欧元|歐元|次|个|個|件|张|張|份|本|杯|斤|台|辆|輛|层|層|楼|樓|页|頁|周|週|倍|百分|%)(?!之一))")
    private static let zhClock = re("(?<![零〇一二两三四五六七八九十百千万亿0-9])("+zhIntegerPattern+")(?=[点點](?:"+zhIntegerPattern+"[分秒]|[钟鐘半]|$))")
    private static let zhPercent = re("百分之([负負-]?)([0-9]+(?:\\.[0-9]+)?|"+zhIntegerPattern+")(?![.点點零〇一二两三四五六七八九十百千万亿0-9])")
    private static let zhContext = re("((?:总共|總共|一共|合计|合計|等于|等於|数量(?:为|為|是)?|年龄(?:是|为|為)?|今年|超过|超過|大约|大約)[：:\\s]*)([负負-]?)("+zhIntegerPattern+")(?=$|[，。！？；,!?;\\s])")
    // A four-or-more literal digit run containing a spoken zero or yao
    // normally identifies a code, even if the recognizer misheard its label.
    // Do not reinterpret quantities, decimal/version fragments, or mixed
    // magnitude expressions as identifiers.
    private static let zhLooseDigits = re("(?<![零〇幺一二两三四五六七八九十百千万亿0-9.点點])([零〇幺一二三四五六七八九]{4,32})(?![零〇幺一二两三四五六七八九十百千万亿0-9.点點]|年|月|日|分|秒|个|個|件|米|克|升|度|岁|歲|元|次|倍)")
    private static let zhWhole = re("^([负負-]?)("+zhIntegerPattern+"|[零〇一二三四五六七八九幺]{2,32})([。！？!?,，.；;]*)$")
    private static let enID = re("(?<![A-Za-z0-9_])((?:(?:phone|mobile|telephone|account|order|serial|room|ticket|verification|pass|pin|zip|postal)[ -]?(?:number|code)?|password|pin)(?:\\s+(?:is|equals))?[ :]+)("+enDigits+"(?:[ -]+"+enDigits+"){1,31})(?![A-Za-z0-9_])",english:true)
    private static let enDecimal = re("(?<![A-Za-z0-9_])((?:minus|negative)\\s+)?("+enAtoms+"(?:[- ]+(?:and[- ]+)?"+enAtoms+"){0,12}|[0-9]+)\\s+point\\s+("+enDigits+"(?:[ -]+"+enDigits+"){0,15})(?![A-Za-z0-9_])",english:true)
    private static let enCompound = re("(?<![A-Za-z0-9_])("+enAtoms+"(?:[- ]+(?:and[- ]+)?"+enAtoms+"){0,15})(?![A-Za-z0-9_])",english:true)
    private static let enDate = re("(?<![A-Za-z])((?:january|february|march|april|may|june|july|august|september|october|november|december)[ ]+)((?:twenty|thirty)[ -]+(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth)|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth|twentieth|thirtieth)(?![A-Za-z0-9])",english:true)
    private static let ordinals:[String:Int]=["first":1,"second":2,"third":3,"fourth":4,"fifth":5,"sixth":6,"seventh":7,"eighth":8,"ninth":9,"tenth":10,"eleventh":11,"twelfth":12,"thirteenth":13,"fourteenth":14,"fifteenth":15,"sixteenth":16,"seventeenth":17,"eighteenth":18,"nineteenth":19,"twentieth":20,"thirtieth":30]
    private static let enWholeDigits = re("^("+enDigits+"(?:[ -]+"+enDigits+"){1,31})([.!?,;]*)$",english:true)
    private static func replace(_ source:String,_ regex:NSRegularExpression,_ convert:([String],String,String)->String?)->String{
        var value=source
        let ns=source as NSString
        let matches=regex.matches(in:source,range:NSRange(location:0,length:ns.length))
        for m in matches.reversed(){
            guard let range=Range(m.range,in:value) else{continue}
            let captures=(0..<m.numberOfRanges).map{m.range(at:$0).location==NSNotFound ? "" : ns.substring(with:m.range(at:$0))}
            let prefix=ns.substring(to:m.range.location)
            let suffix=ns.substring(from:NSMaxRange(m.range))
            if let text=convert(captures,prefix,suffix){value.replaceSubrange(range,with:text)}
        }
        return value
    }
    private static func digits(_ text:String)->String?{
        var result=""
        for c in text where c != " " && c != "\t"{
            if let digit=zhDigits[c]{result+=String(digit)}
            else if c.isASCII,c.isNumber{result.append(c)}
            else{return nil}
        }
        return result.isEmpty ? nil:result
    }
    private static func zhInteger(_ text:String,allowSingle:Bool=false)->String?{
        guard !text.isEmpty,text.count<=32 else{return nil}
        if let literal=digits(text){return literal.count>=2 || allowSingle ? literal:nil}
        // Chinese positional numerals. A missing zero and trailing bare
        // digit after hundreds/thousands ("一百二") is intentionally ambiguous.
        var total=0,section=0,pending:Int?,lastSmall=10000,lastLarge=Int.max
        var sawZero=false,zeroBeforePending=false
        for c in text{
            if let n=zhDigits[c],c != "幺"{
                if n==0{guard pending==nil else{return nil};sawZero=true;continue}
                guard pending==nil else{return nil}
                pending=n;zeroBeforePending=sawZero;sawZero=false
            }else if let unit=zhSmall[c]{
                guard unit<lastSmall,!sawZero else{return nil}
                guard let n=pending ?? (unit==10 && section==0 ? 1:nil) else{return nil}
                section+=n*unit;pending=nil;lastSmall=unit;zeroBeforePending=false
            }else if let scale=zhLarge[c]{
                guard scale<lastLarge,!sawZero else{return nil}
                if let p=pending{
                    guard lastSmall<=10 || lastSmall==10000 || zeroBeforePending else{return nil}
                    section+=p
                }
                guard section>0 else{return nil}
                total+=section*scale;section=0;pending=nil;lastSmall=10000;lastLarge=scale;zeroBeforePending=false
            }else{return nil}
        }
        guard !sawZero else{return nil}
        if let p=pending{
            guard lastSmall<=10 || zeroBeforePending || (lastSmall==10000 && lastLarge==Int.max) else{return nil}
            section+=p
        }
        guard total+section>0 else{return nil}
        return String(total+section)
    }
    private static func enWords(_ text:String)->[String]{
        text.lowercased().split(whereSeparator:{$0==" " || $0=="-" || $0=="\t"}).map(String.init)
    }
    private static func enDigitSequence(_ text:String)->String?{
        var result=""
        for word in enWords(text){
            if let digit=enSmall[word],digit<10{result+=String(digit)}
            else if word.count==1,let digit=Int(word){result+=String(digit)}
            else{return nil}
        }
        return result.isEmpty ? nil:result
    }
    private static func enInteger(_ text:String,allowSingle:Bool=false)->String?{
        if let n=Int(text),n>=0{return String(n)}
        let words=enWords(text);guard !words.isEmpty,words.count<=16 else{return nil}
        var total=0,current=0,lastScale=Int.max,lastKind=0
        var seen=false,afterAnd=false
        for w in words{
            if w=="and"{
                guard seen,!afterAnd,(lastKind==3 || lastKind==4) else{return nil}
                afterAnd=true;continue
            }
            if let n=enSmall[w],w != "oh"{
                if lastKind==1 || (lastKind==2 && (n==0 || n>=10)){return nil}
                current+=n;lastKind=n>=20 ? 2:1;seen=true;afterAnd=false
            }else if w=="hundred"{
                guard lastKind==1,(1...9).contains(current),!afterAnd else{return nil}
                current*=100;lastKind=3
            }else if let scale=["thousand":1000,"million":1000000,"billion":1000000000][w]{
                guard current>0,scale<lastScale,!afterAnd else{return nil}
                total+=current*scale;current=0;lastScale=scale;lastKind=4
            }else{return nil}
        }
        guard seen,!afterAnd,allowSingle || words.count>1 else{return nil}
        return String(total+current)
    }
    static func normalize(_ text:String)->String{
        // Worker caps each event at 64KiB. Skip unreasonable long mixed
        // transcripts rather than spend unbounded processing on one callback.
        guard !text.isEmpty,text.utf16.count<=8192 else{return text}
        // The transducer emits a leading space before English. Normalize
        // the actual utterance but retain surrounding whitespace so callers
        // can decide their own display/transcript trimming.
        if let first=text.firstIndex(where:{!$0.isWhitespace}),let last=text.lastIndex(where:{!$0.isWhitespace}){
            let end=text.index(after:last)
            if first != text.startIndex || end != text.endIndex{return String(text[..<first])+normalize(String(text[first..<end]))+String(text[end...])}
        }
        var result=replace(text,zhID){a,_,_ in digits(a[2]).map{a[1]+$0}}
        result=replace(result,zhVersion){a,_,_ in
            let parts=a[2].split(whereSeparator:{$0=="点" || $0=="點" || $0=="."})
            let converted=parts.compactMap{digits(String($0))}
            return converted.count==parts.count ? a[1]+converted.joined(separator:"."):nil
        }
        result=replace(result,zhDecimal){a,prefix,suffix in
            if suffix.hasPrefix("点") || suffix.hasPrefix("點") || prefix.hasSuffix("点") || prefix.hasSuffix("點") || (a[2]=="一" && a[3]=="一" && suffix.hasPrefix("滴")){return nil}
            // Time-of-day phrases are not decimals.
            let preceding=prefix.trimmingCharacters(in:.whitespacesAndNewlines)
            if preceding.hasSuffix("上午") || preceding.hasSuffix("下午") || preceding.hasSuffix("晚上") || preceding.hasSuffix("凌晨"){return nil}
            guard let whole=zhInteger(a[2],allowSingle:true),let fraction=digits(a[3]) else{return nil}
            return (a[1].isEmpty ? "":"-")+whole+"."+fraction
        }
        result=replace(result,zhPercent){a,_,_ in
            let sign=a[1].isEmpty ? "":"-"
            if a[2].contains("."),Double(a[2]) != nil{return sign+a[2]+"%"}
            return zhInteger(a[2],allowSingle:true).map{sign+$0+"%"}
        }
        result=replace(result,zhUnit){a,prefix,suffix in
            // Common fixed phrases where a numeral is part of a word, not
            // a count. Keep the spoken expression instead of rewriting it.
            let joined=String(prefix.suffix(6))+a[1]+a[2]+String(suffix.prefix(8))
            let idioms=["一年一度","一日千里","一分为二","一分為二","一气呵成","一點都不","一点都不","一元复始","一元復始","三分之一","四分五裂","五分之一","七上八下","千篇一律","千方百计","一度以为","一度以為","万分感谢","萬分感謝"]
            if idioms.contains(where:{joined.contains($0)}){return nil}
            guard let value=zhInteger(a[2],allowSingle:true) else{return nil}
            return (a[1].isEmpty ? "":"-")+value
        }
        result=replace(result,zhClock){a,_,_ in zhInteger(a[1],allowSingle:true)}
        result=replace(result,zhContext){a,_,_ in
            guard let value=zhInteger(a[3],allowSingle:true) else{return nil}
            return a[1]+(a[2].isEmpty ? "":"-")+value
        }
        result=replace(result,zhLooseDigits){a,_,_ in
            guard a[1].contains("零") || a[1].contains("〇") || a[1].contains("幺") else{return nil}
            return digits(a[1])
        }
        result=replace(result,zhWhole){a,_,_ in
            if ["三三两两","七七八八","一一","两两"].contains(a[2]){return nil}
            return zhInteger(a[2],allowSingle:true).map{(a[1].isEmpty ? "":"-")+$0+a[3]}
        }
        result=replace(result,enDate){a,prefix,suffix in
            // "you may first check" is a modal verb, not a calendar date.
            if a[1].trimmingCharacters(in:.whitespaces).lowercased()=="may"{
                let previous=prefix.lowercased().split(whereSeparator:{$0.isWhitespace || $0.isPunctuation}).last.map(String.init)
                if let previous,["i","you","we","they","he","she","it","users","people"].contains(previous){return nil}
            }
            let words=enWords(a[2]);guard let last=words.last,let ordinal=ordinals[last] else{return nil}
            let tens=words.count==2 ? (enSmall[words[0]] ?? 0):0
            let date=tens+ordinal
            return (1...31).contains(date) ? a[1]+String(date):nil
        }
        result=replace(result,enID){a,_,suffix in
            let next=suffix.lowercased().split(whereSeparator:{$0.isWhitespace || $0.isPunctuation}).first.map(String.init) ?? ""
            guard !(enSmall[next].map{$0>=10} ?? false),!["hundred","thousand","million","billion"].contains(next) else{return nil}
            return enDigitSequence(a[2]).map{a[1]+$0}
        }
        result=replace(result,enDecimal){a,_,_ in
            guard let whole=enInteger(a[2],allowSingle:true),let fraction=enDigitSequence(a[3]) else{return nil}
            return (a[1].isEmpty ? "":"-")+whole+"."+fraction
        }
        result=replace(result,enWholeDigits){a,_,_ in
            guard enWords(a[1]).contains(where:{Int($0)==nil}),let digits=enDigitSequence(a[1]) else{return nil}
            return digits+a[2]
        }
        result=replace(result,enCompound){a,prefix,suffix in
            let words=enWords(a[1])
            let whole=prefix.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && suffix.trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty
            let lead=prefix.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
            let tail=suffix.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
            let unitWords=["years","year","months","month","days","day","hours","hour","minutes","minute","seconds","second","milliseconds","meters","meter","kilometers","miles","grams","kilograms","liters","degrees","dollars","yuan","percent","times","items","files","pages","people","points","mb","gb","hz","khz","kg","cm","mm","km"]
            let unit=unitWords.contains{tail==$0 || tail.hasPrefix($0+" ") || tail.hasPrefix($0+".") || tail.hasPrefix($0+",")}
            let cue=["number","version","model","chapter","page","at","about","exactly","equals","have","has","count","total"].contains{lead==$0 || lead.hasSuffix(" "+$0)}
            // Preserve ambiguous uses of "one" and idiomatic single terms.
            let next=tail.split(whereSeparator:{$0.isWhitespace || $0.isPunctuation}).first.map(String.init) ?? ""
            let ambiguous=tail=="of" || tail.hasPrefix("of ") || tail.hasPrefix("another") || tail.hasPrefix("day ") || ordinals[next] != nil
            guard !ambiguous,whole || unit || cue || words.count>1 else{return nil}
            return enInteger(a[1],allowSingle:whole || unit || cue)
        }
        return result
    }
}


/// Text from front/full decoders is never concatenated blindly. A complete
/// full re-recognition wins (including its number formatting). A front
/// partial is an interruption cue only and cannot become an API input.
/// An explicitly finalized additional utterance may be joined after a
/// verified overlap, and a truncated recording can recover its prefix from
/// a separately finalized front transcript with a unique alignment.
enum DuplexASRTextMerge {
    private struct Unit {
        let value:String
        let start:String.Index
        let end:String.Index
        let han:Bool
    }
    private static func isHan(_ c:Character)->Bool{
        c.unicodeScalars.contains{(0x3400...0x9FFF).contains($0.value) || (0x20000...0x3134F).contains($0.value)}
    }
    private static func units(_ source:String)->[Unit]{
        var out=[Unit](),i=source.startIndex
        while i<source.endIndex{
            let c=source[i]
            let next=source.index(after:i)
            if isHan(c){
                out.append(.init(value:String(c),start:i,end:next,han:true));i=next
            }else if c.isLetter || c.isNumber{
                var end=next
                while end<source.endIndex{
                    let following=source[end]
                    if isHan(following) || !(following.isLetter || following.isNumber){break}
                    end=source.index(after:end)
                }
                out.append(.init(value:String(source[i..<end]).lowercased(),start:i,end:end,han:false));i=end
            }else{i=next}
        }
        return out
    }
    private static func trim(_ s:String)->String{s.trimmingCharacters(in:.whitespacesAndNewlines)}
    private static func join(_ a:String,_ b:String)->String{
        let x=trim(a),y=trim(b)
        guard let last=x.last,let first=y.first else{return x+y}
        let asciiWord=first.isASCII && (first.isLetter || first.isNumber)
        let needsSpace=asciiWord && last.isASCII && (last.isLetter || last.isNumber || ".!?;:,".contains(last))
        return x+(needsSpace ? " ":"")+y
    }
    static func merge(stableProbePrefix:String="",fullText:String,continuationText:String?=nil)->String{
        // stableProbePrefix is intentionally advisory. Its finality/coverage
        // is not known. A failed full decoder must not submit that partial.
        _=stableProbePrefix
        let complete=trim(fullText)
        guard !complete.isEmpty else{return ""}
        guard let continuationText else{return complete}
        let continuation=trim(continuationText)
        guard !continuation.isEmpty else{return complete}
        let a=units(complete),b=units(continuation)
        if a.isEmpty || b.isEmpty{return join(complete,continuation)}
        let limit=min(a.count,b.count,128)
        var overlap=0
        for n in stride(from:limit,through:1,by:-1){
            let suffix=a.suffix(n).map{$0.value},prefix=b.prefix(n).map{$0.value}
            guard suffix==prefix else{continue}
            // A one-character match is ambiguous; 2 CJK chars or two words
            // are required, except exact whole repeated final.
            if n>=2 || (n==a.count && n==b.count){overlap=n;break}
        }
        if overlap==b.count{return complete}
        guard overlap>0 else{return join(complete,continuation)}
        let start=b[overlap-1].end
        return join(complete,String(continuation[start...]))
    }
    static func mergeTruncated(fullProbeText:String,fullTail:String)->String?{
        let probe=trim(fullProbeText),tail=trim(fullTail)
        guard !probe.isEmpty else{return nil}
        if tail.isEmpty{return probe}
        let a=units(probe),b=units(tail)
        guard !a.isEmpty,!b.isEmpty else{return probe}
        let minAnchor=3
        let maxAnchor=min(20,a.count,b.count)
        guard maxAnchor>=minAnchor else{return probe}
        // Prefer an exact, unique multi-token opening anchor. Restrict its
        // match to a plausible suffix length; repeated phrases or unmatched
        // audio never cause a duplicate or an invented prefix.
        for n in stride(from:maxAnchor,through:minAnchor,by:-1){
            let portion=b.prefix(n)
            guard portion.filter({$0.han}).count>=6 || portion.filter({!$0.han}).count>=3 else{continue}
            let key=portion.map{$0.value}
            var candidates=[Int]()
            for idx in 0...(a.count-n) where a[idx..<idx+n].map({$0.value})==key{
                let remainder=a.count-idx
                let tolerance=max(6,b.count/3)
                if abs(remainder-b.count)<=tolerance{candidates.append(idx)}
            }
            guard candidates.count==1,let start=candidates.first else{continue}
            let head=String(probe[..<a[start].start])
            // If no prefix is missing, the full decoder already covers
            // everything. Otherwise append the authoritative aligned tail.
            return join(head,tail)
        }
        return probe
    }
}

/// Only ASR route settings, never audio or conversation contents. Settings
/// sends one revision notification so an explicit switch is not hidden by a
/// fallback cooldown even if the engine is switched away and back.
@MainActor enum LocalASRPreferenceChange {
    struct Snapshot:Equatable {
        let engine:String
        let language:String
        let appleLocale:String
        let duplex:Bool
        let revision:UInt64
    }
    static let notification=Notification.Name("studio.asr.route.preference.changed")
    private static var revision:UInt64=0
    static func snapshot()->Snapshot{
        let d=UserDefaults.standard
        return Snapshot(engine:d.string(forKey:"studio.asr.engine.v1") ?? "local",
                        language:d.string(forKey:"studio.asr.language.v1") ?? "zh",
                        appleLocale:d.string(forKey:"studio.asr.appleLocale.v1") ?? "zh-CN",
                        duplex:d.object(forKey:"studio.call.duplexBarge.v1") as? Bool != false,
                        revision:revision)
    }
    static func signal(){
        revision &+= 1
        NotificationCenter.default.post(name:notification,object:nil)
    }
}

/// No audio is persisted or sent off-machine. The recognizer process owns
/// only inference state. Microphone lifecycle and local VAD are caller-owned.
private struct ASRPacket:Sendable {
    let op:UInt32
    let id:UInt32
    let samples:[Float]
    private enum WriteFailure:Error{case pipe,invalidHeader}
    /// Single vectored blocking write to the owned pipe. The serial writer
    /// already owns this immutable PCM array, so avoid duplicating the whole
    /// audio block into a newly allocated Data on every hardware callback.
    /// Partial writes and EINTR are handled without crossing a packet boundary.
    func write(to fd:Int32)throws{
        var header=(op.littleEndian,id.littleEndian,UInt32(samples.count).littleEndian)
        try withUnsafeBytes(of:&header){head in
            guard head.count==12 else{throw WriteFailure.invalidHeader}
            try samples.withUnsafeBytes{body in
                try withUnsafeTemporaryAllocation(of:iovec.self,capacity:2){vectors in
                    vectors[0]=iovec(iov_base:UnsafeMutableRawPointer(mutating:head.baseAddress),iov_len:head.count)
                    vectors[1]=iovec(iov_base:UnsafeMutableRawPointer(mutating:body.baseAddress),iov_len:body.count)
                    let count=body.isEmpty ? 1:2
                    var pos=0
                    while pos<count{
                        let n=Darwin.writev(fd,vectors.baseAddress!.advanced(by:pos),Int32(count-pos))
                        if n<0 && errno==EINTR{continue}
                        guard n>0 else{throw WriteFailure.pipe}
                        var left=n
                        while pos<count && left>=vectors[pos].iov_len{
                            left-=vectors[pos].iov_len;pos+=1
                        }
                        if left>0 && pos<count{
                            vectors[pos].iov_base=vectors[pos].iov_base.advanced(by:left)
                            vectors[pos].iov_len-=left
                        }
                    }
                }
            }
        }
    }
}
private final class ASRWriter:@unchecked Sendable{
    let pipe:FileHandle
    private let queue=DispatchQueue(label:"local.virtualchat.asr-write",qos:.userInitiated)
    private let lock=NSLock()
    private var owner:UInt32=0
    private var refineCapture:ASRRefinementCapture?
    private var pending:Int=0
    private var closed=false
    private var submitted:UInt64=0
    private var lastFeed:ContinuousClock.Instant?
    private var packetStarted:ContinuousClock.Instant?
    private let failure:@Sendable(UInt32)->Void
    init(_ pipe:FileHandle,failure:@escaping @Sendable(UInt32)->Void){
        self.pipe=pipe;self.failure=failure
        _=fcntl(pipe.fileDescriptor,F_SETNOSIGPIPE,1)
    }
    func activate(_ id:UInt32,refineCapture:ASRRefinementCapture?=nil){lock.lock();owner=id;self.refineCapture=refineCapture;submitted=0;lastFeed=nil;lock.unlock()}
    func send(_ packet:ASRPacket,terminal:Bool=false){
        let cost=12+packet.samples.count*4
        lock.lock()
        guard !closed,owner==packet.id else{lock.unlock();return}
        guard pending+cost <= 512*1024 else{owner=0;lock.unlock();failure(packet.id);return}
        pending+=cost
        if packet.op==2 || packet.op==6{submitted+=UInt64(packet.samples.count);lastFeed=ContinuousClock.now}
        if packet.op==2{refineCapture?.record(packet.samples)}
        lock.unlock()
        queue.async{[self] in
            lock.lock();let valid = !closed && (owner==packet.id || terminal);lock.unlock()
            defer{lock.lock();pending-=cost;lock.unlock()}
            guard valid else{return}
            lock.lock();packetStarted=ContinuousClock.now;lock.unlock()
            defer{lock.lock();packetStarted=nil;lock.unlock()}
            do{try packet.write(to:pipe.fileDescriptor)}
            catch{failure(packet.id)}
        }
    }
    func cancelDecoder(_ id:UInt32)->Bool{
        lock.lock()
        guard !closed,owner==id else{lock.unlock();return false}
        // The serial writer drops queued stale PCM. A packet already writing
        // may complete, but its cancel packet follows it on the same pipe.
        // Reserve terminal space even if the normal audio queue is full.
        owner=0;pending+=12;lock.unlock()
        queue.async{[self] in
            lock.lock();let valid = !closed;lock.unlock()
            defer{lock.lock();pending-=12;lock.unlock()}
            guard valid else{return}
            lock.lock();packetStarted=ContinuousClock.now;lock.unlock()
            defer{lock.lock();packetStarted=nil;lock.unlock()}
            do{try ASRPacket(op:8,id:id,samples:[]).write(to:pipe.fileDescriptor)}
            catch{failure(id)}
        }
        return true
    }
    func status()->(submitted:UInt64,lastFeed:ContinuousClock.Instant?,packetStarted:ContinuousClock.Instant?){
        lock.lock();defer{lock.unlock()};return(submitted,lastFeed,packetStarted)
    }
    // Called only after terminating the owned process. Close on the writer's
    // queue to avoid FileHandle's internal lock blocking the main actor.
    func shutdown(){lock.lock();closed=true;owner=0;lock.unlock();queue.async{[self] in try? pipe.close()}}
}
private final class ASRAudioFeed:@unchecked Sendable {
    private let lock=NSLock()
    private var writer:ASRWriter?
    private var id:UInt32=0
    private var op:UInt32=2
    func bind(_ writer:ASRWriter?,_ id:UInt32,vad:Bool=false){lock.lock();self.writer=writer;self.id=id;op=vad ? 6:2;lock.unlock()}
    func feed(_ samples:[Float]){
        // No unbounded work is queued from the real-time tap.
        guard !samples.isEmpty,samples.count<=8192 else{return}
        lock.lock();let w=writer,id=id,op=op;lock.unlock();w?.send(.init(op:op,id:id,samples:samples))
    }
}
private struct ASRWorkerEvent:Sendable {
    let event:String,id:UInt32,text:String
    init?(_ data:Data){
        guard let payload=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let event=payload["event"] as? String,let id=payload["id"] as? UInt32,let text=payload["text"] as? String else{return nil}
        self.event=event;self.id=id;self.text=text
    }
}
// Reader-thread only acoustic timing, measured in actual decoded PCM (16 kHz).
// Never use a stale/queued frame or the UI clock as evidence of silence.
final class ASRClassifiedTail:@unchecked Sendable{
    private let lock=NSLock()
    private var epoch:UInt32=0
    private var last:UInt64=0,voiced:UInt64=0
    private var updated:ContinuousClock.Instant?
    func reset(_ epoch:UInt32=0){lock.lock();self.epoch=epoch;last=0;voiced=0;updated=nil;lock.unlock()}
    func observe(_ speech:Bool,_ position:UInt64,epoch:UInt32){
        lock.lock();defer{lock.unlock()}
        guard epoch != 0,self.epoch==epoch,position>last else{return}
        if position != last+512{voiced=0}
        last=position;updated = .now
        if speech{voiced=position}
    }
    var quiet:Duration?{lock.lock();defer{lock.unlock()}
        guard voiced>0,last>=voiced,let updated,updated.duration(to:.now) < .milliseconds(180) else{return nil}
        return .microseconds(Int64(last-voiced)*1_000_000/16000)
    }
}
private final class ASRVADDispatch:@unchecked Sendable{
    typealias Handler=@Sendable(Bool,UInt64)->Void
    private let lock=NSLock()
    private var owner:UInt32=0
    private var handler:Handler?
    func bind(_ id:UInt32,_ handler:Handler?){lock.lock();owner=id;self.handler=handler;lock.unlock()}
    func receive(_ event:ASRWorkerEvent){
        let parts=event.text.split(separator:":",omittingEmptySubsequences:false)
        guard parts.count==2,(parts[0]=="0" || parts[0]=="1"),let sample=UInt64(parts[1]),sample>0 else{return}
        lock.lock();let callback=owner==event.id ? handler:nil;lock.unlock()
        callback?(parts[0]=="1",sample)
    }
}
private final class ASRLineReader:@unchecked Sendable{
    private let lock=NSLock();private var data=Data()
    let deliver:@Sendable(ASRWorkerEvent)->Void
    init(deliver:@escaping @Sendable(ASRWorkerEvent)->Void){self.deliver=deliver}
    func read(_ chunk:Data){
        lock.lock();defer{lock.unlock()}
        if data.count+chunk.count>512*1024{data.removeAll();return}
        data.append(chunk)
        while let idx=data.firstIndex(of:10){
            let line=data.prefix(upTo:idx);data.removeSubrange(...idx)
            if line.count<=65536,let message=ASRWorkerEvent(Data(line)){deliver(message)}
        }
    }
}
@MainActor private final class LocalASRHub{
    static let shared=LocalASRHub(role:.full)
    static let probe=LocalASRHub(role:.probe)
    private let role:LocalASRSession.Role
    init(role:LocalASRSession.Role){self.role=role}
    private var handoffCompletion:((Bool)->Void)?
    private var handoffPending=false
    private var replayInProgress=false
    private var awaitingDecoderDemotion=false
    private var decoding:Bool{owner != nil && (!vadMode || handoffPending || awaitingDecoderDemotion)}
    private var otherHub:LocalASRHub{role == .full ? Self.probe:Self.shared}
    private var canDecode:Bool{!otherHub.decoding && otherHub.retiringProcess?.isRunning != true}
    // A retiring model is a bounded wait, not a permanent lease conflict.
    // An actual live decoder remains strictly exclusive.
    private var waitingForRetirement:Bool{
        (process==nil && retiringProcess?.isRunning==true) ||
        (!vadMode && otherHub.retiringProcess?.isRunning==true)
    }
    private var retiringProcess:Process?
    private var deferredLaunch:Task<Void,Never>?

    private var process:Process?
    private var launchedLanguage:LocalASRSession.Language?
    private var writer:ASRWriter?
    private var out:FileHandle?
    private weak var owner:LocalASRSession?
    private var generation:UInt32=0
    private var processToken=UUID()
    private var idle:Task<Void,Never>?
    private var timeout:Task<Void,Never>?
    private var booted=false
    private var callActive=false
    private var vadMode=false
    private let vadDispatch=ASRVADDispatch()
    private var watchdog:Task<Void,Never>?
    private var reconnect:Task<Void,Never>?
    private var reconnectAttempts=0
    private var launchedAt:ContinuousClock.Instant?
    private var bootedAt:ContinuousClock.Instant?
    private var readyAt:ContinuousClock.Instant?
    private var outstandingSince:ContinuousClock.Instant?
    private var acknowledged:UInt64=0
    private var finalizing=false
    // Bundle only; resources are shipped signed with the app, no external runtime code is loaded.
    static var root:URL? {
        let resource=Bundle.main.resourceURL?.appendingPathComponent("local-asr/runtime",isDirectory:true)
        guard let resource else{return nil}
        let files=["virtualchat-asr","model.int8.onnx","tokens.txt","silero_vad.int8.onnx","libsherpa-onnx-c-api.dylib","libonnxruntime.dylib"]
        let fm=FileManager.default
        return files.allSatisfy{fm.isReadableFile(atPath:resource.appendingPathComponent($0).path)} && fm.isExecutableFile(atPath:resource.appendingPathComponent("virtualchat-asr").path) ? resource:nil
    }
    static var bilingualAvailable:Bool{
        guard let root else{return false}
        let folder=root.appendingPathComponent("bilingual",isDirectory:true)
        let paths=["encoder.int8.onnx","decoder.onnx","joiner.int8.onnx","tokens.txt","LICENSE.txt","manifest.json"]
        return paths.allSatisfy{FileManager.default.isReadableFile(atPath:folder.appendingPathComponent($0).path)}
    }
    private func refreshIdleModel(){
        // Preference changes take effect on the next turn, never intercepting
        // an owner or restarting the microphone mid-utterance.
        guard owner==nil,process != nil,launchedLanguage != LocalASRSession.workerLanguage else{return}
        destroy()
    }
    func setCallActive(_ active:Bool){
        callActive=active
        if active{
            idle?.cancel();idle=nil
            refreshIdleModel()
            if process==nil{prewarm()}
        }else{
            reconnect?.cancel();reconnect=nil;reconnectAttempts=0
            if owner==nil{armIdle()}
        }
    }
    func prewarm(){
        guard owner==nil else{return}
        refreshIdleModel()
        if process==nil,retiringProcess?.isRunning==true{
            // Wait for owned old model to exit instead of either allowing a
            // third transient worker or applying a gratuitous 250ms retry.
            if deferredLaunch==nil{
                deferredLaunch=Task{[weak self] in
                    guard let self else{return}
                    let deadline=ContinuousClock.now.advanced(by:.milliseconds(1200))
                    while self.retiringProcess?.isRunning==true{
                        if ContinuousClock.now>=deadline{
                            self.deferredLaunch=nil;self.scheduleReconnect();return
                        }
                        do{try await Task.sleep(for:.milliseconds(10))}catch{return}
                        guard self.owner==nil else{return}
                    }
                    guard self.owner==nil,!Task.isCancelled else{return}
                    self.deferredLaunch=nil;self.prewarm()
                }
            }
            return
        }
        if process==nil && !launch(){scheduleReconnect();return}
        armIdle()
    }
    func trimIdleResources(){
        // A connected call, current owner, or active prewarm must retain its
        // recognizer. Only a completed, unused idle initialization is reaped.
        guard !callActive,owner==nil,booted,process != nil else{return}
        destroy()
    }
    private func armIdle(){
        idle?.cancel();idle=nil
        guard !callActive else{return}
        if role == .probe{if owner==nil{destroy()};return}
        idle=Task{[weak self] in
            do{try await Task.sleep(for:.seconds(90))}catch{return}
            guard let self,self.owner==nil,!self.callActive else{return};self.destroy()
        }
    }
    func open(_ owner:LocalASRSession,vad:Bool=false)->Bool{
        guard self.owner==nil,vad || !otherHub.decoding else{return false}
        deferredLaunch?.cancel();deferredLaunch=nil
        idle?.cancel();idle=nil
        reconnect?.cancel();reconnect=nil
        if let process,!process.isRunning{destroy()}
        refreshIdleModel()
        resetTurn()
        generation &+= 1;if generation==0{generation=1}
        self.owner=owner;owner.generation=generation;vadMode=vad
        if !attachOrWait(owner){self.owner=nil;scheduleReconnect();return false}
        return true
    }
    private func attachOrWait(_ session:LocalASRSession)->Bool{
        guard owner===session else{return false}
        if waitingForRetirement{
            // Reserve this generation so no other decoder can begin during
            // the short wait. No stale PCM is bound until the new stream is
            // ready. A live competing owner was rejected before reservation.
            let id=generation
            armTimeout(for:id,seconds:12)
            deferredLaunch=Task{[weak self,weak session] in
                guard let self,let session else{return}
                let deadline=ContinuousClock.now.advanced(by:.milliseconds(1200))
                while self.waitingForRetirement{
                    if ContinuousClock.now>=deadline{
                        self.deferredLaunch=nil;self.fail(session,"旧语音模型退出超时，未启动重复模型。");return
                    }
                    do{try await Task.sleep(for:.milliseconds(10))}catch{return}
                    guard self.owner===session,self.generation==id else{return}
                }
                guard self.owner===session,self.generation==id else{return}
                self.deferredLaunch=nil
                if !self.attachTurn(session){self.fail(session,"本地语音识别模型未能重启。")}
            }
            return true
        }
        return attachTurn(session)
    }
    private func attachTurn(_ session:LocalASRSession)->Bool{
        guard owner===session,vadMode || canDecode else{return false}
        if process==nil && !launch(){return false}
        guard let writer else{return false}
        writer.activate(generation,refineCapture:vadMode ? nil:session.refineCapture);session.input.bind(writer,generation,vad:vadMode)
        let acoustic=session.acousticTail,epoch=generation
        acoustic.reset(epoch)
        let handler:ASRVADDispatch.Handler? = vadMode ? session.vadAction : (session.trackAcoustics ? { @Sendable flag,end in acoustic.observe(flag,end,epoch:epoch) } : nil)
        vadDispatch.bind(generation,handler)
        if booted{writer.send(.init(op:vadMode ? 5:(session.trackAcoustics ? 9:1),id:generation,samples:[]))}
        armTimeout(for:generation,seconds:12)
        return true
    }
    func switchMode(_ session:LocalASRSession,vad:Bool)->Bool{
        guard owner===session,!handoffPending,booted,let writer,process?.isRunning==true,vad || !otherHub.decoding else{return false}
        timeout?.cancel();timeout=nil
        session.input.bind(nil,0)
        vadDispatch.bind(0,nil)
        if vadMode{writer.send(.init(op:7,id:generation,samples:[]),terminal:true)}
        let demoting=vad && !vadMode
        generation &+= 1;if generation==0{generation=1}
        resetTurn();vadMode=vad;awaitingDecoderDemotion=demoting;session.generation=generation
        writer.activate(0) // abandon queued PCM from the previous generation
        return attachOrWait(session)
    }
    private func launch()->Bool {
        guard let root=Self.root,retiringProcess?.isRunning != true else{return false}
        retiringProcess=nil
        let language=LocalASRSession.workerLanguage
        guard language != .bilingual || Self.bilingualAvailable else{return false}
        let p=Process(),stdin=Pipe(),stdout=Pipe(),token=UUID()
        p.executableURL=root.appendingPathComponent("virtualchat-asr")
        p.arguments=[root.appendingPathComponent("model.int8.onnx").path,root.appendingPathComponent("tokens.txt").path]
        if language == .bilingual{p.arguments?.append("bilingual")}
        if role == .probe{p.arguments?.append("front")}
        p.currentDirectoryURL=root
        p.environment=["LANG":"en_US.UTF-8","PATH":"/usr/bin:/bin","OMP_NUM_THREADS":"2"]
        p.standardInput=stdin;p.standardOutput=stdout;p.standardError=FileHandle.nullDevice
        let vadDispatch=self.vadDispatch
        let role=self.role
        let reader=ASRLineReader{message in
            // VAD emits around 31 small events/s. Sample gating and pre-roll
            // occur on the reader thread; only state changes reach the UI.
            if message.event=="vad" || message.event=="activity"{vadDispatch.receive(message);return}
            DispatchQueue.main.async{(role == .full ? LocalASRHub.shared:LocalASRHub.probe).line(message,token:token)}
        }
        stdout.fileHandleForReading.readabilityHandler={handle in
            let bytes=handle.availableData
            if bytes.isEmpty{handle.readabilityHandler=nil;Task{@MainActor in (role == .full ? LocalASRHub.shared:LocalASRHub.probe).exited(token)};return}
            reader.read(bytes)
        }
        p.terminationHandler={_ in Task{@MainActor in (role == .full ? LocalASRHub.shared:LocalASRHub.probe).exited(token)}}
        do{try p.run()}catch{stdout.fileHandleForReading.readabilityHandler=nil;return false}
        try? stdin.fileHandleForReading.close();try? stdout.fileHandleForWriting.close()
        self.process=p;self.launchedLanguage=language;self.out=stdout.fileHandleForReading;self.processToken=token;self.booted=false
        self.writer=ASRWriter(stdin.fileHandleForWriting){id in Task{@MainActor in (role == .full ? LocalASRHub.shared:LocalASRHub.probe).pipeFailed(id,token:token)}}
        launchedAt=ContinuousClock.now;bootedAt=nil
        startWatchdog(token)
        return true
    }
    private func line(_ message:ASRWorkerEvent,token:UUID){
        guard token==processToken else{return}
        let event=message.event,id=message.id,text=message.text
        if event=="boot" {
            // Legacy Mandarin helpers emit empty boot text; bilingual mode
            // must positively identify itself before any PCM can be accepted.
            let expected = role == .probe ? (launchedLanguage == .bilingual ? "front-bilingual":"front-zh") : (launchedLanguage == .bilingual ? "bilingual":"")
            if text != expected {
                if let owner{fail(owner,"双语语音识别模型不匹配。")}else{destroy();scheduleReconnect()}
                return
            }
            booted=true;bootedAt=ContinuousClock.now
            if let owner{writer?.send(.init(op:vadMode ? 5:(owner.trackAcoustics ? 9:1),id:generation,samples:[]))}
            return
        }
        guard id==generation,let owner else{return}
        if handoffPending {
            switch event{
            case "cancelled":
                let done=handoffCompletion;handoffCompletion=nil;handoffPending=false
                close(owner,fence:true);owner.didCancelHandoff();done?(true)
            case "error": fail(owner,text)
            default:break // no late partial, ACK, or final can escape cancellation.
            }
            return
        }
        switch event {
        case "ready":
            timeout?.cancel();timeout=nil;readyAt=ContinuousClock.now;awaitingDecoderDemotion=false;owner.didReady()
        case "ack":
            if let count=UInt64(text),count>acknowledged,count<=(writer?.status().submitted ?? 0){
                acknowledged=count;outstandingSince=nil
            }
        case "partial":owner.didPartial(text)
        case "final":
            timeout?.cancel();timeout=nil
            close(owner,fence:true)
            owner.didFinal(text)
        case "error":fail(owner,text)
        default:break
        }
    }
    func cancelForHandoff(_ session:LocalASRSession,completion:@escaping(Bool)->Void){
        guard role == .probe,owner===session,!handoffPending,!vadMode,!finalizing,booted,let writer else{completion(false);return}
        session.input.bind(nil,0);vadDispatch.bind(0,nil)
        timeout?.cancel();timeout=nil;handoffPending=true;finalizing=true
        handoffCompletion=completion
        guard writer.cancelDecoder(generation) else{fail(session,"前级语音识别取消失败。");return}
        armTimeout(for:generation,seconds:3)
    }
    func replay(_ session:LocalASRSession,chunks:[[Float]])async->Bool{
        guard owner===session,booted,!vadMode,!finalizing,!replayInProgress,
              let writer,canDecode else{return false}
        var count=0
        for chunk in chunks{
            guard chunk.count<=1_440_000,count<=1_440_000-chunk.count else{return false}
            count+=chunk.count
        }
        guard count>0 else{return false}
        let id=generation;replayInProgress=true
        // Full owns frozen PCM only; it must not accept a concurrent live tap.
        // Probe's router buffers during promotion then resumes live input.
        if role == .full{session.input.bind(nil,0)}
        defer{if generation==id{replayInProgress=false}}
        // The decoder owns frozen replay PCM, not concurrent live tap. Bound
        // submitted-but-unacknowledged samples to 2 seconds, with at most one
        // 4096-sample packet allocated on the main actor per iteration.
        // Backpressure yields; no bulk unbounded pipe/dispatch allocation.
        for chunk in chunks{
            for i in stride(from:0,to:chunk.count,by:4096){
                while (writer.status().submitted > acknowledged + 32000){
                    guard owner===session,generation==id,!Task.isCancelled,!finalizing else{return false}
                    do{try await Task.sleep(for:.milliseconds(2))}catch{return false}
                }
                guard owner===session,generation==id,!Task.isCancelled,!finalizing else{return false}
                writer.send(.init(op:2,id:id,samples:Array(chunk[i..<min(i+4096,chunk.count)])))
            }
        }
        // The native helper acknowledges every 4096 cumulative samples.
        // At most its final sub-4096 tail may remain. The subsequent op3
        // is serialized after that exact PCM, so native final drains it.
        // Waiting for an ACK on a shorter tail would deadlock.
        let finalCount=writer.status().submitted
        while finalCount>acknowledged+4095{
            guard owner===session,generation==id,!Task.isCancelled,!finalizing else{return false}
            do{try await Task.sleep(for:.milliseconds(2))}catch{return false}
        }
        return owner===session && generation==id && !Task.isCancelled
    }
    func finish(_ session:LocalASRSession){
        guard owner===session,!vadMode,!handoffPending,!replayInProgress else{return}
        session.input.bind(nil,0);finalizing=true
        writer?.send(.init(op:3,id:generation,samples:[]))
        armTimeout(for:generation,seconds:5)
    }
    func close(_ session:LocalASRSession,fence:Bool=false){
        guard owner===session else{return}
        let retireUnfenced = !fence && (!vadMode || awaitingDecoderDemotion) && (role == .probe || Self.probe.callActive || Self.probe.owner != nil)
        deferredLaunch?.cancel();deferredLaunch=nil
        timeout?.cancel();timeout=nil;session.input.bind(nil,0);owner=nil;vadDispatch.bind(0,nil)
        if vadMode{writer?.send(.init(op:7,id:generation,samples:[]),terminal:true)}
        let pending=handoffCompletion;handoffCompletion=nil;handoffPending=false
        writer?.activate(0);vadMode=false;resetTurn()
        pending?(false)
        // A cancelled probe without native acknowledgement must terminate
        // before the full decoder can start; no orphan compute may continue.
        if retireUnfenced{destroy();scheduleReconnect();return}
        // Resident between dictation and call turns, never keeps the microphone active.
        armIdle()
    }
    private func armTimeout(for id:UInt32,seconds:Int){
        timeout?.cancel();timeout=Task{[weak self] in
            do{try await Task.sleep(for:.seconds(seconds))}catch{return}
            guard let self,self.generation==id,let owner=self.owner else{return}
            self.fail(owner,"本地语音识别超时。")
        }
    }
    private func pipeFailed(_ id:UInt32,token:UUID){guard token==processToken,id==generation,let owner else{return};fail(owner,"本地语音识别音频通道中断。")}
    private func exited(_ token:UUID){
        guard token==processToken else{return}
        if let owner{fail(owner,"本地语音模型进程退出。")}else{destroy();scheduleReconnect()}
    }
    private func fail(_ session:LocalASRSession,_ reason:String){
        close(session);destroy();scheduleReconnect();session.didFail(reason)
    }
    private func resetTurn(){
        readyAt=nil;outstandingSince=nil;acknowledged=0;finalizing=false;replayInProgress=false;awaitingDecoderDemotion=false
    }
    private func scheduleReconnect(){
        guard callActive,owner==nil,process==nil,reconnect==nil else{return}
        let delay=min(8000,250 * (1 << min(reconnectAttempts,5)))
        reconnectAttempts=min(reconnectAttempts+1,6)
        reconnect=Task{[weak self] in
            do{try await Task.sleep(for:.milliseconds(delay))}catch{return}
            guard let self else{return}
            self.reconnect=nil
            guard self.callActive,self.owner==nil,self.process==nil else{return}
            self.prewarm()
        }
    }
    private func startWatchdog(_ token:UUID){
        watchdog?.cancel()
        watchdog=Task{[weak self] in
            while !Task.isCancelled{
                do{try await Task.sleep(for:.milliseconds(250))}catch{return}
                guard let self,self.processToken==token else{return}
                self.checkLiveness(token)
            }
        }
    }
    private func checkLiveness(_ token:UUID){
        guard token==processToken,let process else{return}
        let now=ContinuousClock.now;if !process.isRunning{exited(token);return}
        if let bootedAt,bootedAt.duration(to:now) >= .seconds(10){reconnectAttempts=0}
        var reason:String?
        if !booted,let launchedAt,launchedAt.duration(to:now) >= .seconds(12){
            reason="本地语音模型预热超时。"
        }else if let status=writer?.status(),let owner{
            if let began=status.packetStarted,began.duration(to:now) >= .milliseconds(2500){
                reason="本地语音模型音频写入超时。"
            }else if let readyAt,!finalizing{
                // Acknowledgements carry decoded PCM count, including silence.
                // No dependency on partial text changing while a user is quiet.
                if status.submitted >= acknowledged+4096{
                    if outstandingSince==nil{outstandingSince=now}
                    if let since=outstandingSince,since.duration(to:now) >= .milliseconds(2500){reason="本地语音模型停止处理音频。"}
                }else{outstandingSince=nil}
                if (status.lastFeed ?? readyAt).duration(to:now) >= .milliseconds(3500){reason="麦克风音频流已中断。"}
            }
            if let reason{fail(owner,reason);return}
        }
        if let reason{
            if let owner{fail(owner,reason)}else{destroy();scheduleReconnect()}
        }
    }
    private func destroy(){
        let pending=handoffCompletion;handoffCompletion=nil;handoffPending=false;pending?(false)
        deferredLaunch?.cancel();deferredLaunch=nil
        timeout?.cancel();timeout=nil;idle?.cancel();idle=nil;watchdog?.cancel();watchdog=nil
        processToken=UUID();booted=false;launchedAt=nil;bootedAt=nil;vadDispatch.bind(0,nil);vadMode=false;resetTurn()
        // Stop child before either pipe is closed. A paused child can keep a
        // FileHandle write blocked until SIGKILL, so closure stays off the UI.
        let previous=process;process=nil;launchedLanguage=nil
        if let previous,previous.isRunning{
            retiringProcess=previous
            previous.terminate()
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+0.5){
                if previous.isRunning{Darwin.kill(previous.processIdentifier,SIGKILL)}
            }
        }
        let oldOut=out;out=nil
        DispatchQueue.global(qos:.utility).async{oldOut?.readabilityHandler=nil;try? oldOut?.close()}
        writer?.shutdown();writer=nil
    }
}
@MainActor final class LocalASRSession {
    enum Language:String{case zh,bilingual}
    enum Role:Sendable{case full,probe}
    let role:Role
    fileprivate let trackAcoustics:Bool
    let acousticTail=ASRClassifiedTail()
    private let callLatencyPriority:Bool
    private let refinementHint:String
    fileprivate var refineCapture:ASRRefinementCapture?
    private var refineEvidence=ASRRefinementEvidence()
    private var refineTask:Task<Void,Never>?
    private var refineToken=UUID()
    init(role:Role = .full,refinementHint:String="",trackAcoustics:Bool=false,callLatencyPriority:Bool=false){self.role=role;self.refinementHint=refinementHint;self.trackAcoustics=trackAcoustics;self.callLatencyPriority=callLatencyPriority}
    private func prepareRefinement(){
        refineEvidence=ASRRefinementEvidence()
        if role == .full,ASRRefinementPreference.enabled,ASRRefinementPreference.isAvailable {
            let capture=ASRRefinementCapture();capture.reset(enabled:true);refineCapture=capture
        }else{refineCapture=nil}
    }
    private var hub:LocalASRHub{role == .full ? .shared:.probe}
    static let languageKey="studio.asr.language.v1"
    static var preferredLanguage:Language{
        Language(rawValue:UserDefaults.standard.string(forKey:languageKey) ?? "") ?? .zh
    }
    // A call preserves one model pair for all turn boundaries. A setting
    // change affects the next call (single-mode continues to refresh per turn).
    private static var duplexLanguage:Language?
    fileprivate static var workerLanguage:Language{duplexLanguage ?? preferredLanguage}
    static var isBilingualAvailable:Bool{LocalASRHub.bilingualAvailable}
    static var isMandarinAvailable:Bool{LocalASRHub.root != nil}
    static var isAvailable:Bool{preferredLanguage == .bilingual ? isBilingualAvailable:isMandarinAvailable}
    static var isProbeAvailable:Bool{isAvailable}
    /// Called at every actual capture route boundary, not just call start.
    /// A call begun on Apple can therefore enable and retain both local
    /// workers later, and a language change selects the same new pair.
    static func configureCallRoute(local:Bool,duplex:Bool){
        let on=local && isAvailable && UserDefaults.standard.string(forKey:"studio.asr.engine.v1") != "apple"
        let pair=on && duplex
        duplexLanguage=pair ? preferredLanguage:nil
        LocalASRHub.shared.setCallActive(on)
        LocalASRHub.probe.setCallActive(pair)
    }
    static func setDuplexCallActive(_ active:Bool){
        let on=active && isAvailable && UserDefaults.standard.string(forKey:"studio.asr.engine.v1") != "apple"
        if on{if duplexLanguage==nil{duplexLanguage=preferredLanguage}}else{duplexLanguage=nil}
        LocalASRHub.shared.setCallActive(on)
        LocalASRHub.probe.setCallActive(on)
    }
    /// Prepare recognizer weights only; no mic access, no audio stream.
    static func prewarm(){
        guard isAvailable,UserDefaults.standard.string(forKey:"studio.asr.engine.v1") != "apple" else{return}
        LocalASRHub.shared.prewarm()
    }
    static func trimIdleResources(){LocalASRHub.shared.trimIdleResources();LocalASRHub.probe.trimIdleResources()}
    /// Keep weights resident through all active call phases, including TTS.
    static func setCallActive(_ active:Bool){
        LocalASRHub.shared.setCallActive(active && isAvailable && UserDefaults.standard.string(forKey:"studio.asr.engine.v1") != "apple")
        if !active{duplexLanguage=nil;LocalASRHub.probe.setCallActive(false)}
    }
    fileprivate var generation:UInt32=0
    fileprivate nonisolated let input=ASRAudioFeed()
    private var readyAction:(()->Void)?
    private var partialAction:((String)->Void)?
    fileprivate var vadAction:ASRVADDispatch.Handler?
    private var vadMode=false
    private var failedAction:((String)->Void)?
    private var finalAction:((String)->Void)?
    private var active=false
    private var ready=false
    private var finishing=false
    private var replaying=false
    func start(ready:@escaping()->Void,partial:@escaping(String)->Void,failed:@escaping(String)->Void){
        stop();prepareRefinement();readyAction=ready;partialAction=partial;failedAction=failed;active=true
        if !hub.open(self){didFail("本地语音模型未安装或正被其他语音功能使用。")}
    }
    func startVAD(ready:@escaping()->Void,vad:@escaping @Sendable(Bool,UInt64)->Void,failed:@escaping(String)->Void){
        stop();prepareRefinement();readyAction=ready;vadAction=vad;failedAction=failed;active=true;vadMode=true
        if !hub.open(self,vad:true){didFail("本地语音活动检测未安装或正被其他语音功能使用。")}
    }
    /// Switch inference mode without restarting the native process. Caller
    /// buffers PCM until the new ready callback; no microphone re-open.
    func promoteToASR(ready:@escaping()->Void,partial:@escaping(String)->Void){
        guard active,self.ready,vadMode,!finishing else{return}
        acousticTail.reset();refineCapture?.markSpeech();self.ready=false;vadMode=false;readyAction=ready;partialAction=partial;vadAction=nil
        if !hub.switchMode(self,vad:false){didFail("本地语音模型切换失败。")}
    }
    func rearmVAD(ready:@escaping()->Void,vad:@escaping @Sendable(Bool,UInt64)->Void){
        guard active,self.ready,!vadMode,!finishing else{return}
        refineCapture?.reset(enabled:true);refineEvidence=ASRRefinementEvidence();self.ready=false;vadMode=true;readyAction=ready;partialAction=nil;vadAction=vad
        if !hub.switchMode(self,vad:true){didFail("本地语音活动检测恢复失败。")}
    }
    nonisolated func feed(_ samples:[Float]){input.feed(samples)}
    /// Cancel the probe stream and wait until the native decoder has stopped.
    /// Only then may a full decoder acquire the frozen utterance.
    func cancelDecoderForHandoff()async->Bool{
        guard role == .probe,active,ready,!vadMode,!finishing else{return false}
        let id=generation
        finishing=true
        let success=await withTaskCancellationHandler(operation:{
            if Task.isCancelled{if self.generation==id{self.stop()};return false}
            return await withCheckedContinuation{(c:CheckedContinuation<Bool,Never>) in hub.cancelForHandoff(self){c.resume(returning:$0)}}
        },onCancel:{Task{@MainActor [weak self] in
            guard let self,self.generation==id else{return};self.stop()
        }})
        if !success,generation==id,active{stop()}
        return success && !Task.isCancelled
    }
    /// Replay already recorded bounded PCM locally, without opening any mic.
    /// No more than 90 seconds per utterance; COW chunk storage is reused.
    func replayPCM(_ samples:[Float])async->Bool{await replayPCMChunks([samples])}
    func replayPCMChunks(_ chunks:[[Float]])async->Bool{
        guard active,ready,!vadMode,!finishing,!replaying else{return false}
        let id=generation;replaying=true
        if role == .full && !refinementHint.isEmpty{refineCapture?.markSpeech()}
        let success=await hub.replay(self,chunks:chunks)
        if generation==id{replaying=false;if !success,active{stop()}}
        return success
    }
    func finish(_ result:@escaping(String)->Void){
        guard active,ready,!finishing,!vadMode,!replaying else{return}
        finishing=true;finalAction=result;hub.finish(self)
    }
    func stop(){
        acousticTail.reset();refineToken=UUID();refineTask?.cancel();refineTask=nil
        if active{hub.close(self)};input.bind(nil,0)
        refineCapture?.reset(enabled:false);refineCapture=nil;refineEvidence=ASRRefinementEvidence()
        active=false;ready=false;finishing=false;replaying=false;vadMode=false;readyAction=nil;partialAction=nil;vadAction=nil;failedAction=nil;finalAction=nil
    }
    fileprivate func didCancelHandoff(){stop()}
    fileprivate func didReady(){guard active,!ready else{return};ready=true;readyAction?()}
    fileprivate func didPartial(_ value:String){guard active,ready,!finishing,!vadMode else{return};if refineCapture != nil{refineEvidence.observe(value)};partialAction?(value)}
    fileprivate func didFinal(_ value:String){
        guard active,finishing else{return}
        let done=finalAction,first=ASRNumberFormatter.normalize(value),hint=refinementHint
        let snapshot=refineCapture?.take(),evidence=refineEvidence
        let lang=Self.workerLanguage == .bilingual ? "auto":"zh"
        stop()
        guard let done,let snapshot,ASRRefinementPreference.enabled,let reason=ASRRefinementPolicy.reason(first:first,hint:hint,evidence:evidence,pcmCount:snapshot.count,quality:snapshot.quality) else{done?(first);return}
        // A weak waveform alone is not a disagreement. Two matching finalized
        // passes should not wait for a cold ~1 GiB third model in a phone call.
        if callLatencyPriority,reason == .weakOrNoisy,!first.isEmpty,
           ASRRefinementPolicy.lexical(first)==ASRRefinementPolicy.lexical(hint){done(first);return}
        let ticket=UUID();refineToken=ticket
        refineTask=Task{[weak self] in
            let verified=await ASRRefinementService.shared.recognize(snapshot,language:lang)
            guard let self,self.refineToken==ticket,!Task.isCancelled else{return}
            self.refineTask=nil
            let chosen=verified.map{ASRRefinementPolicy.select(first:first,second:ASRNumberFormatter.normalize($0.text),hint:hint,voiceDetected:$0.voiceDetected,reason:reason)} ?? first
            done(chosen)
        }
    }
    fileprivate func didFail(_ reason:String){guard active else{return};let failed=failedAction;stop();failed?(reason)}
}

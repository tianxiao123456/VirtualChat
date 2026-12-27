import Foundation

@main struct Runner{
    static func join(_ fragments:[String],settle:Bool=false)->[String]{
        var s=CallSpeechSegmenter(),all=[String](),input=""
        for part in fragments{
            input+=part;all+=s.consume(part)
            if settle{all+=s.consume("",settled:true)}
            precondition(all.joined()+s.tail==input,"raw text omitted/duplicated midstream")
        }
        all+=s.consume("",final:true)
        precondition(all.joined()==input && s.tail.isEmpty,"raw text omitted/duplicated at final")
        return all
    }
    static func verifyUnbroken(_ pieces:[String],literal:String){
        precondition(pieces.contains(where:{$0.contains(literal)}),"split protected token: "+literal+" segments "+pieces.joined(separator:"|"))
    }
    static func main(){
        let chinese=join(["今天的天气很好，","我们一起去散步吧","！","？","”","然后去吃点东西。"])
        precondition(chinese[0].trimmingCharacters(in:.whitespacesAndNewlines)=="今天的天气很好，")
        verifyUnbroken(chinese,literal:"！？ ”".replacingOccurrences(of:" ",with:""))
        let number=join(["预算是 3.","14 元，第一项为 1,","234 元。","另外是 2.","5 %。"])
        for token in ["3.14","1,234","2.5"]{verifyUnbroken(number,literal:token)}
        let english=join(["Dr."," Li met Mr."," Smith. The U.","S. team will arrive at 9 a.","m."," tomorrow. This is confirmed."])
        for token in ["Dr. Li","Mr. Smith","U.S. team","a.m. tomorrow"]{verifyUnbroken(english,literal:token)}
        let url=join(["请打开 https:","//example.","com/path?x=1.","2&v=3","。然后查看 www.","example.com/a.","b","。再告诉我结果。"])
        for token in ["https://example.com/path?x=1.2&v=3","www.example.com/a.b"]{verifyUnbroken(url,literal:token)}
        let spoken=url.map(CallSpeechSegmenter.spokenText).joined()
        precondition(!spoken.contains("example.com") && spoken.contains("链接。然后查看") && spoken.contains("链接。再告诉我结果"),spoken)
        let list=join(["1."," 先把任务说明读完。\n","2."," 再检查数字。\n","• ","注意安全和停顿。"])
        verifyUnbroken(list,literal:"1. 先");verifyUnbroken(list,literal:"2. 再");verifyUnbroken(list,literal:"• 注意")
        let emoji=join(["今天一切都很顺利。","👩","\u{200D}","💻","”","我们继续下一个问题。"])
        verifyUnbroken(emoji,literal:"。👩‍💻”")
        let code=join(["这段内容请参考 ","`","`","`swift\nlet n = 3.","14\n","``","`。下一段继续。"])
        verifyUnbroken(code,literal:"```swift\nlet n = 3.14\n```")
        let spokenCode=code.map(CallSpeechSegmenter.spokenText).joined()
        precondition(spokenCode.contains("代码略") && !spokenCode.contains("let n"),spokenCode)
        let short=join(["好。","对。","那我们先把第一个问题解决掉。"])
        precondition(short.count==1,String(describing:short))
        // Settling is only needed for a clear terminal punctuation group; do
        // not prematurely split numeric or abbreviated ASCII token edges.
        var settling=CallSpeechSegmenter()
        precondition(settling.consume("第一句。").isEmpty && settling.hasSettlingBoundary)
        precondition(settling.consume("",settled:true)==["第一句。"])
        precondition(settling.consume("金额是 3.").isEmpty)
        precondition(settling.consume("",settled:true).isEmpty)
        precondition(settling.consume("14 元。",final:true)==["金额是 3.14 元。"])
        // Reproduce the real e4 benchmark's short-lead + long clause.
        // The edge full-width stop should settle rather than create the old
        // tiny leftover WAV at an arbitrary lexical split point.
        var opening=CallSpeechSegmenter()
        precondition(opening.consume("好呀。").isEmpty)
        precondition(opening.hasSettlingBoundary && opening.settlingDelayMilliseconds==160)
        let longClause="我们先把目前需要注意的所有事项都完整地给你说明清楚。"
        precondition(opening.consume(longClause).isEmpty)
        precondition(opening.hasSettlingBoundary && opening.settlingDelayMilliseconds==65)
        let merged=opening.consume("",settled:true)
        precondition(merged==["好呀。"+longClause] && opening.tail.isEmpty)
        var solo=CallSpeechSegmenter()
        precondition(solo.consume("好呀。").isEmpty && solo.consume("",settled:true)==["好呀。"])
        var englishLead=CallSpeechSegmenter()
        precondition(englishLead.consume("Okay.").isEmpty && englishLead.hasSettlingBoundary && englishLead.settlingDelayMilliseconds==160)
        precondition(englishLead.consume("",settled:true)==["Okay."])
        var later=CallSpeechSegmenter(first:false)
        let next="接下来我们先说明这些重要事项，另外还有几个安排需要说清楚。"
        let split=later.consume(next,naturalBudget:12)
        precondition(split.first=="接下来我们先说明这些重要事项，")
        let rest=later.consume("",final:true)
        precondition((split+rest).joined()==next)
        var atomic=CallSpeechSegmenter()
        let token=String(repeating:"a",count:220)
        precondition(atomic.consume(token).isEmpty && atomic.consume("",final:true)==[token])
        print("PASS short-lead bounded settle, no dangling lexical tail at real benchmark edge, low-runway natural comma, no word break")
        let settlingURL=join(["请打开 https://example.","com。然后继续。"],settle:true)
        verifyUnbroken(settlingURL,literal:"https://example.com")
        let source=String(repeating:"这个自然语言模型需要持续输出文字并保持完整句子语义",count:20)
        var long=CallSpeechSegmenter(),outputs=[String](),preFinal=0
        let characters=Array(source)
        for i in stride(from:0,to:characters.count,by:6){
            outputs+=long.consume(String(characters[i..<min(characters.count,i+6)]));preFinal=outputs.count
        }
        precondition(preFinal>4,"long CJK stream stalled")
        outputs+=long.consume("",final:true)
        precondition(outputs.joined()==source && source.count>360 && outputs.allSatisfy{$0.count<110})
        let words=Array(repeating:"natural words should stay together without breaking the individual words",count:8).joined(separator:" ")
        let western=join(Array(words).map(String.init))
        precondition(western.count>2 && western.joined()==words)
        for segment in western.dropLast(){precondition(segment.last?.isWhitespace==true,"split English word: "+segment)}
        // Fragmentation sweep; raw and protected tokens survive all chunk widths
        // even when punctuation, UTF-8 graphemes and lexical boundaries differ.
        let mixed="你好呀！今天花费 3.1415 元， Dr. Li 访问 https://example.com?q=1.2。👩‍💻 然后继续。"
        let a=Array(mixed)
        for width in 1...12{
            let pieces=join(stride(from:0,to:a.count,by:width).map{String(a[$0..<min(a.count,$0+width)])})
            for token in ["3.1415","Dr. Li","https://example.com?q=1.2"]{verifyUnbroken(pieces,literal:token)}
        }
        let punctuation=CallSpeechSegmenter.spokenText("**数值 3.14** 和 C#、2*3；请访问 https://example.com。然后继续🙂")
        precondition(punctuation.contains("3.14") && punctuation.contains("C#") && punctuation.contains("2*3") && punctuation.contains("链接。然后继续"),punctuation)
        print("PASS exact concatenation, split decimal/thousands, abbreviations, URLs, repeated punctuation/quotes, emoji and lists, fenced text, short-fragment coalescing, bounded Chinese/English long stream, >360 characters, 12 fragmentation widths")
        print("SEGMENTS_EXAMPLES",chinese,number,english,url)
    }
}

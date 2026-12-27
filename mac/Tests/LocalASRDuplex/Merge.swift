import Foundation
@main struct MergeSmoke{
    static func main(){
        let tests:[(String,String,String?,String)]=[
            ("我想","我想打开语音通话",nil,"我想打开语音通话"),
            ("随便错字","正确的完整内容",nil,"正确的完整内容"),
            ("部分识别","",nil,""),
            ("","你好世界","你好世界","你好世界"),
            ("","这是测试语音","测试语音，下一句","这是测试语音，下一句"),
            ("","hello please open the voice call","the voice call, now","hello please open the voice call, now"),
            ("","HELLO PLEASE","hello please next","HELLO PLEASE next"),
            ("","房间号0123","房间号0123，然后打开","房间号0123，然后打开"),
            ("","Hello","world","Hello world"),
            ("","前一段","后一段","前一段后一段"),
        ]
        var failures=0
        for (probe,full,continuation,expected) in tests{
            let got=DuplexASRTextMerge.merge(stableProbePrefix:probe,fullText:full,continuationText:continuation)
            if got != expected{print("FAIL",got,expected);failures+=1}
        }
        let truncated:[(String,String,String?)]=[
            ("前面的话都留下。接下来我们要打开语音通话并试一试","接下来我们要打开语音通话并试一下","前面的话都留下。接下来我们要打开语音通话并试一下"),
            ("I said earlier. Now please open the voice call for me","now please open the voice call for me","I said earlier. now please open the voice call for me"),
            ("前面完整文本","不匹配的尾巴","前面完整文本"),
            ("","尾巴不完整",nil),
            ("完整probe","", "完整probe"),
            ("开始甲乙丙丁戊己结束。甲乙丙丁戊己结束","甲乙丙丁戊己结束","开始甲乙丙丁戊己结束。甲乙丙丁戊己结束"),
            ("之前说过三千毫秒，然后结束","毫秒然后结束","之前说过三千毫秒然后结束"),
            ("之前说过三千毫秒，然后结束","然后结束","之前说过三千毫秒，然后结束")
        ]
        for (probe,tail,expected) in truncated{
            let got=DuplexASRTextMerge.mergeTruncated(fullProbeText:probe,fullTail:tail)
            if got != expected{print("FAIL",got ?? "nil",expected ?? "nil");failures+=1}
        }
        print("Duplex merge cases",tests.count+truncated.count,"failures",failures)
        exit(failures == 0 ? 0:1)
    }
}

import Foundation
import Speech
import AVFoundation
import CoreMedia

/// No microphone, API, or user audio: an OS-generated Chinese speech fixture
/// traverses the same PCM conversion and SpeechAnalyzer graph as a real call.
@main struct ModernSpeechFixture {
    static func main() async throws {
        guard #available(macOS 26.0,*) else{print("SKIP modern recognizer requires macOS 26");return}
        try await run()
        // A second analyzer in the same process catches stale session ownership
        // or model resources left in use by a completed first utterance.
        try await run()
        print("PASS two sequential device-side transcription sessions")
    }
    @available(macOS 26.0,*)
    static func run() async throws {
        var accumulator=CallTranscriptAccumulator()
        accumulator.receive(text:"你",start:0,end:0.3,final:false)
        accumulator.receive(text:"你好",start:0,end:0.5,final:false)
        accumulator.receive(text:"你好",start:0,end:0.5,final:true)
        accumulator.receive(text:"天气",start:0.6,end:1.0,final:false)
        accumulator.receive(text:"天气很好",start:0.6,end:1.5,final:true)
        precondition(accumulator.finalText=="你好天气很好")
        print("PASS provisional replacement and final segment merge")
        guard let locale=await DictationTranscriber.supportedLocale(equivalentTo:Locale(identifier:"zh-CN")) else{throw CallError("中文识别语言不支持")}
        let module=DictationTranscriber(locale:locale,preset:.progressiveLongDictation)
        let initial=await AssetInventory.status(forModules:[module])
        print("ASSET_STATUS",String(describing:initial))
        if initial != .installed {
            if let installer=try await AssetInventory.assetInstallationRequest(supporting:[module]){
                print("Preparing official Apple on-device Chinese assets (no audio sent)")
                try await installer.downloadAndInstall()
            }
        }
        let status=await AssetInventory.status(forModules:[module])
        guard status == .installed else{throw CallError("中文识别资源未完成安装")}
        let file=try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]))
        guard let target=await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module],considering:file.processingFormat) else{throw CallError("无兼容音频格式")}
        let stream=AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy:.bufferingOldest(256))
        guard let pipe=CallAnalyzerAudioPipe(from:file.processingFormat,to:target,continuation:stream.continuation) else{throw CallError("音频转换初始化失败")}
        let analyzer=SpeechAnalyzer(modules:[module])
        try await analyzer.prepareToAnalyze(in:target)
        let collect=Task { () throws -> String in
            var state=CallTranscriptAccumulator()
            for try await item in module.results {
                state.receive(text:String(item.text.characters),start:item.range.start.seconds,end:item.range.end.seconds,final:item.isFinal)
            }
            return state.finalText
        }
        let analyze=Task {
            if let last=try await analyzer.analyzeSequence(stream.stream){
                try await analyzer.finalizeAndFinish(through:last)
            }else{try await analyzer.finalizeAndFinishThroughEndOfInput()}
        }
        while file.framePosition<file.length {
            guard let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1024) else{throw CallError("音频缓冲初始化失败")}
            try file.read(into:buffer);if buffer.frameLength==0{break}
            pipe.feed(buffer)
        }
        pipe.close()
        try await analyze.value
        let text=try await collect.value
        guard !pipe.failed,pipe.hasSpeech,!text.isEmpty, (text.contains("你好") || text.contains("天气")) else{throw CallError("设备端中文识别未匹配虚构测试短句")}
        print("PASS actual offline DictationTranscriber, PCM stream, finalized text:",text)
        await analyzer.cancelAndFinishNow()
    }
}

import Foundation
import AVFoundation
import Speech

/// Feed a synthetic Mandarin utterance at real-time microphone cadence, then
/// quiet PCM. The automatic turn policy must close exactly one turn without a
/// manual stop or clipping the spoken fixture.
@main struct AutomaticTurnFixture {
    @available(macOS 26.0,*)
    @MainActor final class State {
        var accumulator=CallTranscriptAccumulator()
        var lastChange:ContinuousClock.Instant?
        func accept(_ text:String,start:Double,end:Double,final:Bool){
            let previous=accumulator.currentText
            accumulator.receive(text:text,start:start,end:end,final:final)
            if previous != accumulator.currentText{lastChange=ContinuousClock.now}
        }
        func shouldFinish(_ pipe:CallAnalyzerAudioPipe)->Bool {
            CallTurnEndpoint.shouldFinish(text:accumulator.currentText,quiet:pipe.quietFor,
                stable:lastChange.map{$0.duration(to:ContinuousClock.now)},finalized:accumulator.isComplete,
                speechElapsed:pipe.speechDuration)
        }
    }
    @MainActor static func main() async throws{
        guard #available(macOS 26.0,*) else{return}
        guard let locale=await DictationTranscriber.supportedLocale(equivalentTo:Locale(identifier:"zh-CN")) else{throw CallError("No Mandarin module")}
        let module=DictationTranscriber(locale:locale,preset:.progressiveLongDictation)
        if await AssetInventory.status(forModules:[module]) != .installed,
            let request=try await AssetInventory.assetInstallationRequest(supporting:[module]){
            try await request.downloadAndInstall()
        }
        guard await AssetInventory.status(forModules:[module]) == .installed else{throw CallError("Mandarin asset missing")}
        let file=try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]))
        guard let target=await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module],considering:file.processingFormat) else{throw CallError("Audio format unavailable")}
        let stream=AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy:.bufferingOldest(256))
        guard let pipe=CallAnalyzerAudioPipe(from:file.processingFormat,to:target,continuation:stream.continuation) else{throw CallError("Pipe failed")}
        let analyzer=SpeechAnalyzer(modules:[module]),state=State()
        try await analyzer.prepareToAnalyze(in:target)
        let collect=Task{@MainActor in
            for try await item in module.results {
                state.accept(String(item.text.characters),start:item.range.start.seconds,end:item.range.end.seconds,final:item.isFinal)
            }
        }
        let analyze=Task{
            if let last=try await analyzer.analyzeSequence(stream.stream){
                try await analyzer.finalizeAndFinish(through:last)
            }else{try await analyzer.finalizeAndFinishThroughEndOfInput()}
        }
        var early=false
        while file.framePosition<file.length{
            let block=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1024)!
            try file.read(into:block)
            if block.frameLength==0{break}
            pipe.feed(block)
            try await Task.sleep(for:.seconds(Double(block.frameLength)/file.processingFormat.sampleRate))
            if state.shouldFinish(pipe) {early=true;break}
        }
        guard !early,file.framePosition==file.length else{pipe.close();await analyzer.cancelAndFinishNow();throw CallError("The auto endpoint clipped the utterance")}
        let quietStarted=ContinuousClock.now
        var ended=false
        let silence=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1024)!
        silence.frameLength=1024
        for buffer in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
            if let p=buffer.mData{memset(p,0,Int(buffer.mDataByteSize))}
        }
        for _ in 0..<180 {
            pipe.feed(silence)
            try await Task.sleep(for:.seconds(1024/file.processingFormat.sampleRate))
            if state.shouldFinish(pipe){ended=true;break}
        }
        let elapsed=quietStarted.duration(to:ContinuousClock.now)
        pipe.close()
        guard ended else{await analyzer.cancelAndFinishNow();throw CallError("Turn did not auto-close")}
        try await analyze.value;try await collect.value
        guard !pipe.failed,state.accumulator.finalText.contains("你好"),state.accumulator.finalText.contains("天气") else{throw CallError("The sentence wasn't fully transcribed")}
        print("PASS natural end from real-time speech+quiet PCM; silence-to-end:",elapsed,"; final:",state.accumulator.finalText)
    }
}

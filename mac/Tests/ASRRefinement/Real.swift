import Foundation
import AVFoundation
@main struct Real {
    static func main()async throws{
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        let audio=try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[2]),commonFormat:.pcmFormatFloat32,interleaved:false)
        precondition(audio.processingFormat.sampleRate==16000 && audio.processingFormat.channelCount==1 && audio.length<160000)
        let cap=ASRRefinementCapture();cap.reset(enabled:true)
        let b=AVAudioPCMBuffer(pcmFormat:audio.processingFormat,frameCapacity:512)!
        while audio.framePosition<audio.length{try audio.read(into:b,frameCount:512);guard b.frameLength>0,let data=b.floatChannelData?[0] else{break};cap.record(Array(UnsafeBufferPointer(start:data,count:Int(b.frameLength))).map{$0*0.15})}
        guard let snap=cap.take() else{fatalError("fixture capture")}
        precondition(ASRRefinementPolicy.reason(first:"",hint:"",evidence:.init(),pcmCount:snap.count,quality:snap.quality) == .empty)
        let begin=ContinuousClock.now
        let r=await ASRRefinementService.shared.recognize(snap,language:"zh",root:root,timeout:2.5)
        precondition(r?.voiceDetected==true && ASRRefinementPolicy.lexical(r?.text ?? "")=="\u{4f60}\u{597d}\u{8bf7}\u{5e2e}\u{6211}\u{6253}\u{5f00}\u{8bed}\u{97f3}\u{901a}\u{8bdd}")
        // Empty source and no speech must never accept a hallucination.
        try await Task.sleep(for:.milliseconds(120))
        cap.reset(enabled:true);cap.record([Float](repeating:0,count:32000));let quiet=cap.take()!
        let silence=await ASRRefinementService.shared.recognize(quiet,language:"zh",root:root,timeout:2.5)
        precondition(silence?.vadAvailable==true && silence?.voiceDetected==false)
        precondition(ASRRefinementPolicy.select(first:"",second:silence?.text ?? "",hint:"",voiceDetected:silence?.voiceDetected ?? false,reason:.empty).isEmpty)
        print("PASS actual native second-pass weak speech and silent VAD rejection",r?.text ?? "",begin.duration(to:.now))
    }
}

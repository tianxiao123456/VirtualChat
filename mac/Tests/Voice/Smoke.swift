import Foundation
import AVFoundation
@main struct Smoke {
    static func main() async throws {
        let t = Date()
        let result = try await VoiceEngine.synthesize(text: "窗台上的小苗，今天又长高了一点。", version: "e4")
        let wav = try AVAudioFile(forReading: result)
        guard let buf = AVAudioPCMBuffer(pcmFormat: wav.processingFormat, frameCapacity: AVAudioFrameCount(wav.length)) else { fatalError("empty") }
        try wav.read(into: buf)
        let samples = UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength))
        precondition(samples.allSatisfy(\.isFinite))
        let peak = samples.map { abs($0) }.max()!
        precondition(peak > 0.005)
        print("OK actual e4:", result.path, "frames:", wav.length, "Hz:", wav.processingFormat.sampleRate, "peak:", peak, "elapsed:", Date().timeIntervalSince(t))
    }
}

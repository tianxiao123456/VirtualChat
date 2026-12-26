import Foundation
import AVFoundation
@main struct Test {
    static func main() async throws {
        for version in ["e4","e6"] {
            let start=Date()
            let url=try await VoiceEngine.synthesize(text:"你好，语音通话测试正常。",version:version,timeout:90)
            defer{try? FileManager.default.removeItem(at:url)}
            let file=try AVAudioFile(forReading:url)
            let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))!
            try file.read(into:buffer)
            let values=UnsafeBufferPointer(start:buffer.floatChannelData![0],count:Int(buffer.frameLength))
            precondition(values.count>3200 && values.allSatisfy(\.isFinite) && values.map{abs($0)}.max()!>0.005)
            let player=try AVAudioPlayer(contentsOf:url)
            precondition(player.prepareToPlay() && player.duration>0.1)
            print("PASS actual built-in \(version) WAV, \(player.duration)s, render \(Date().timeIntervalSince(start))s, AVAudioPlayer opens without playing")
        }
    }
}

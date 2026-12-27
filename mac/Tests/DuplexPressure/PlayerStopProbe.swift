import Foundation
import AVFoundation
@main struct PlayerStopProbe {
    @MainActor static func main() async throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("vc-stop-probe-"+UUID().uuidString+".wav")
        defer { try? FileManager.default.removeItem(at:url) }
        let format=AVAudioFormat(standardFormatWithSampleRate:32000, channels:1)!
        let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:128000)!
        buffer.frameLength=128000
        if let p=buffer.floatChannelData?[0] {
            for i in 0..<128000 {p[i]=Float(0.1*sin(2*Double.pi*220*Double(i)/32000))}
        }
        do {let f=try AVAudioFile(forWriting:url,settings:format.settings);try f.write(from:buffer)}
        let delays=[50,150,250,500,50,150,250,500,150,250]
        var results=[Double]()
        for (i,delay) in delays.enumerated() {
            let player=try AVAudioPlayer(contentsOf:url)
            player.volume=0
            precondition(player.prepareToPlay() && player.play())
            try await Task.sleep(for:.milliseconds(delay))
            let oldTime=player.currentTime
            let start=ProcessInfo.processInfo.systemUptime
            player.stop()
            let ms=(ProcessInfo.processInfo.systemUptime-start)*1000
            results.append(ms)
            print("round \(i+1) actualPlayed=\(String(format:"%.3f",oldTime))s stop=\(String(format:"%.3f",ms))ms")
            try await Task.sleep(for:.milliseconds(40))
        }
        print("stop max \(results.max()!)ms")
    }
}

import Foundation
import AVFoundation
@main struct Probe {
    @MainActor static func main() async throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("vc-silent-probe-"+UUID().uuidString+".wav")
        defer { try? FileManager.default.removeItem(at:url) }
        let format=AVAudioFormat(standardFormatWithSampleRate:32000, channels:1)!
        let buffer=AVAudioPCMBuffer(pcmFormat:format, frameCapacity:6400)!
        buffer.frameLength=6400
        if let p=buffer.floatChannelData?[0] {
            for i in 0..<6400 {p[i]=0}
        }
        do {let f=try AVAudioFile(forWriting:url,settings:format.settings);try f.write(from:buffer)}
        func ms(_ t:Double)->Double{(ProcessInfo.processInfo.systemUptime-t)*1000}
        for i in 1...5 {
            var t=ProcessInfo.processInfo.systemUptime
            let a=try AVAudioPlayer(contentsOf:url)
            let initialize=ms(t)
            a.volume=0
            t=ProcessInfo.processInfo.systemUptime;precondition(a.prepareToPlay());let prepare=ms(t)
            t=ProcessInfo.processInfo.systemUptime;precondition(a.play());let play=ms(t)
            print("round \(i) init=\(String(format:"%.2f",initialize))ms prepare=\(String(format:"%.2f",prepare))ms play=\(String(format:"%.2f",play))ms")
            while a.isPlaying {try await Task.sleep(for:.milliseconds(10))}
            a.stop()
            try await Task.sleep(for:.milliseconds(40))
        }
        print("PASS silent local playback; measurements are AVAudioPlayer startup only")
    }
}

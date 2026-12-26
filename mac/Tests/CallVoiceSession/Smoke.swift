import Foundation
import AVFoundation

@main struct CallVoiceSessionSmoke {
    static func main() async throws {
        let helper=URL(fileURLWithPath:CommandLine.arguments[1])
        let s=CallVoiceSession(version:"e4",helper:helper)
        defer{s.close()}
        s.prewarm()
        for n in 1...2{
            let wav=try await s.synthesize(text:"合成测试\(n)",timeout:10)
            defer{try? FileManager.default.removeItem(at:wav)}
            let audio=try AVAudioPlayer(contentsOf:wav)
            precondition(abs(audio.duration-0.15)<0.01)
            print("PASS synthesis \(n) playable")
        }
        let interrupted=Task{try await s.synthesize(text:"等待测试",timeout:30)}
        try await Task.sleep(for:.milliseconds(200))
        interrupted.cancel()
        do{_ = try await interrupted.value;fatalError("cancel unexpectedly rendered")}
        catch is CancellationError{print("PASS cancellation")}
        let restarted=try await s.synthesize(text:"恢复测试",timeout:10)
        try FileManager.default.removeItem(at:restarted)
        print("PASS restart after cancellation")
        let start=ProcessInfo.processInfo.systemUptime
        do{_ = try await s.synthesize(text:"等待测试",timeout:5);fatalError("timeout unexpectedly rendered")}
        catch{
            precondition(ProcessInfo.processInfo.systemUptime-start<9)
            print("PASS bounded timeout: \(error.localizedDescription)")
        }
        s.close()
        do{_ = try await s.synthesize(text:"关闭测试",timeout:10);fatalError("closed worker unexpectedly rendered")}
        catch is CancellationError{print("PASS close blocks future rendering")}
        let h=CallVoiceSession(version:"e4",helper:helper)
        h.prewarm()
        let queued=Task{try await h.synthesize(text:"等待测试",timeout:20)}
        try await Task.sleep(for:.milliseconds(200))
        h.close()
        do{_ = try await queued.value;fatalError("hangup unexpectedly rendered")}
        catch is CancellationError{print("PASS hangup terminates pending synthesis")}
    }
}

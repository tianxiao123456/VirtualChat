import Foundation
import AVFoundation
@main struct PlaybackFixture {
    @MainActor static func main() async throws {
        let url=URL(fileURLWithPath:CommandLine.arguments[1]);let player=CallAudioPlayer()
        let started=ContinuousClock.now
        try await player.play(url,volume:0)
        precondition(started.duration(to:.now) >= .milliseconds(100))
        let a=Task{@MainActor in try await player.play(url,volume:0)}
        try await Task.sleep(for:.milliseconds(30));a.cancel()
        do{try await a.value;fatalError("cancel succeeded as playback")}catch is CancellationError{}
        let b=Task{@MainActor in try await player.play(url,volume:0)}
        try await Task.sleep(for:.milliseconds(30));player.stop()
        do{try await b.value;fatalError("stop succeeded as playback")}catch is CancellationError{}
        try await player.play(url,volume:0)
        print("PASS silent actual playback completion, cancel, stop and reuse")
    }
}

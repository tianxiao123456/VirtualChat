import Foundation
import AVFoundation

@main struct Smoke {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let files: [(String, ClosedRange<Double>)] = [
            ("dial", 0.50...0.56), ("ringback", 3.70...3.75),
            ("connected", 0.25...0.29), ("hangup", 0.43...0.45)
        ]
        for (name, expected) in files {
            let file = fixture.appendingPathComponent(name + ".wav")
            let p = try AVAudioPlayer(contentsOf: file)
            precondition(expected.contains(p.duration) && p.numberOfChannels == 1)
            if name == "hangup" {
                let audio = try AVAudioFile(forReading: file)
                precondition(audio.processingFormat.sampleRate == 24000)
                let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))!
                try audio.read(into: buffer)
                let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
                let peak = samples.map { abs($0) }.max() ?? 0
                precondition(peak > 0.04 && peak < 0.5)
                precondition(samples.suffix(240).allSatisfy { abs($0) < 0.001 })
            }
            print("PASS call cue", name, p.duration)
        }
        let scratch = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("call-cue-tests-"+UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:scratch) }
        let suite = "virtualchat.call-cue-smoke-"+UUID().uuidString
        let defs = UserDefaults(suiteName:suite)!
        defer { defs.removePersistentDomain(forName:suite) }
        // Use only the isolated preference suite. Ring gain migrates once and
        // changing the call voice gain after migration must not change it.
        precondition(RingVolume.load(inheriting: 1.8, defaults: defs) == 1)
        precondition(RingVolume.load(inheriting: 0.3, defaults: defs) == 1)
        defs.set(0, forKey: RingVolume.key)
        precondition(RingVolume.load(inheriting: 1.8, defaults: defs) == 0)
        defs.set(0.37, forKey: RingVolume.key)
        precondition(abs(RingVolume.load(inheriting: 1.8, defaults: defs) - 0.37) < 0.001)
        defs.set(-1, forKey: RingVolume.key)
        precondition(RingVolume.load(inheriting: 0.7, defaults: defs) == 0)
        defs.set(2, forKey: RingVolume.key)
        precondition(RingVolume.load(inheriting: 0.7, defaults: defs) == 1)
        defs.removeObject(forKey: RingVolume.key)
        precondition(RingVolume.load(inheriting: .nan, defaults: defs) == 1)
        print("PASS seven independent ringtone preference checks")
        let store = CallRingtoneStore(directory:scratch.appendingPathComponent("ring",isDirectory:true),defaults:defs)
        precondition(store.choice == .preferred && store.record(.preferred) == nil)
        let source = fixture.appendingPathComponent("ringback.wav")
        let bytes = try Data(contentsOf:source)
        try store.importAudio(source,to:.preferred)
        precondition(store.choice == .preferred && store.record(.preferred)?.bytes == bytes)
        try store.importAudio(fixture.appendingPathComponent("dial.wav"),to:.custom)
        precondition(store.choice == .custom && store.record(.custom)?.title == "dial.wav")
        store.select(.standard)
        precondition(store.choice == .standard && store.record(.standard) == nil)
        let bad = scratch.appendingPathComponent("bad.wav")
        try Data("not audio".utf8).write(to:bad)
        do { try store.importAudio(bad,to:.custom);fatalError("corrupt WAV imported") } catch {}
        precondition(store.choice == .standard && store.record(.custom)?.title == "dial.wav")
        let alias = scratch.appendingPathComponent("alias.wav")
        try fm.createSymbolicLink(at:alias,withDestinationURL:source)
        do { try store.importAudio(alias,to:.preferred);fatalError("symlink imported") } catch {}
        let saved = store.directory.appendingPathComponent("preferred.plist")
        let attrs = try fm.attributesOfItem(atPath:saved.path)
        precondition((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        print("PASS authorized local file import, isolation, retained prior data, invalid/symlink rejection, private permissions")
        let cues = CallAudioCues(store:store,assetDirectory:fixture)
        cues.beginDialing(volume:0)
        cues.connected(volume:0)
        cues.hungUp(volume:0)
        cues.preview(volume:0)
        cues.stop()
        try await Task.sleep(for:.milliseconds(600))
        precondition(!cues.isPlaying)
        print("PASS app volume zero, cancellation and no delayed playback")
    }
}

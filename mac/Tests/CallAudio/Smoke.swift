import Foundation
import AVFoundation

@main struct Smoke {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let files: [(String, ClosedRange<Double>)] = [
            ("dial", 0.50...0.56), ("ringback", 3.70...3.75),
            ("connected", 0.25...0.29), ("hangup", 0.22...0.26)
        ]
        for (name, expected) in files {
            let file = fixture.appendingPathComponent(name + ".wav")
            let p = try AVAudioPlayer(contentsOf: file)
            precondition(expected.contains(p.duration) && p.numberOfChannels == 1)
            print("PASS CC0 cue", name, p.duration)
        }
        let scratch = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("call-cue-tests-"+UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:scratch) }
        let suite = "virtualchat.call-cue-smoke-"+UUID().uuidString
        let defs = UserDefaults(suiteName:suite)!
        defer { defs.removePersistentDomain(forName:suite) }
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

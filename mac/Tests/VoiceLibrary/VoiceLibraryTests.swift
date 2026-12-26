import Foundation
import AVFoundation

@main
struct VoiceLibraryTests {
    static func wav(_ url: URL, frames: AVAudioFrameCount) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 32000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        // A silent PCM fixture; no source audio or music.
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = 0 }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 32000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false
        ])
        try file.write(from: buffer)
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("virtualchat-voice-library-test-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let older = root.appendingPathComponent("VirtualChat 伙伴-e4-old.wav")
        let newer = root.appendingPathComponent("custom-voice-new.WAV")
        try wav(older, frames: 32000)
        let temporaryName = root.appendingPathComponent("sample.wav")
        try wav(temporaryName, frames: 64000)
        try fm.moveItem(at: temporaryName, to: newer)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: older.path)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2000)], ofItemAtPath: newer.path)
        try Data("fake wav not audio".utf8).write(to: root.appendingPathComponent("broken.wav"))
        try Data("metadata".utf8).write(to: root.appendingPathComponent("notes.txt"))
        try wav(root.appendingPathComponent(".hidden.wav"), frames: 1000)
        try fm.createSymbolicLink(at: root.appendingPathComponent("symlink.wav"), withDestinationURL: older)
        let nested = root.appendingPathComponent("folder.wav", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try wav(nested.appendingPathComponent("sub.wav"), frames: 1000)
        let rows = try VoiceLibraryIndex.scan(root)
        precondition(rows.count == 2)
        precondition(rows.map(\.filename) == [newer.lastPathComponent, older.lastPathComponent])
        precondition(abs(rows[0].duration - 2) < 0.01 && abs(rows[1].duration - 1) < 0.01)
        precondition(rows[0].size > rows[1].size && rows[0].kind == "自定义" && rows[1].kind == "e4")
        precondition(!VoiceLibraryIndex.allowedFile(root.appendingPathComponent("symlink.wav"), in: root))
        precondition(!VoiceLibraryIndex.allowedFile(nested.appendingPathComponent("sub.wav"), in: root))
        precondition(!VoiceLibraryIndex.allowedFile(root.appendingPathComponent("notes.txt"), in: root))
        let missing = try VoiceLibraryIndex.scan(root.appendingPathComponent("missing"))
        precondition(missing.isEmpty)
        print("PASS voice library: WAV header/duration/size, newest-first sort, hidden/non-WAV/symlink/nested exclusion, missing dir")
    }
}

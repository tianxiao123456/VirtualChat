import AVFoundation
import Foundation

private enum ProbeError: Error { case expected, assertion(String) }
private func expect(_ assertion: @autoclosure () -> Bool, _ description: String) throws {
    if !assertion() { throw ProbeError.assertion(description) }
}
private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [[Int]] = []
    func add(_ n: Int, _ total: Int) { lock.lock(); defer { lock.unlock() }; events.append([n,total]) }
    func value() -> [[Int]] { lock.lock(); defer { lock.unlock() }; return events }
}
private final class RenderProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var renderCount = 0
    private var submitted: [String] = []
    func next(_ text: String) -> Int {
        lock.lock(); defer { lock.unlock() }; renderCount += 1; submitted.append(text); return renderCount
    }
    func texts() -> [String] { lock.lock(); defer { lock.unlock() }; return submitted }
}
private func makePCM(in directory: URL, frames: AVAudioFrameCount = 4096, rate: Double = 32000, sample: Int16 = 900) throws -> URL {
    let url = directory.appendingPathComponent(UUID().uuidString + ".wav")
    // A short constant test signal has no melody and verifies the raw PCM joins and inserted gap.
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    buffer.int16ChannelData![0].update(repeating: sample, count: Int(frames))
    let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
    try file.write(from: buffer)
    return url
}
private func names(_ dir: URL) throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) }
private func readSamples(_ url: URL) throws -> [Int16] {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength)))
}
@main struct Smoke {
    static func main() async throws {
        let sample = String(repeating: "植物🌱e\u{0301}", count: 211) + "。\n" + String(repeating: "叶脉👨‍👩‍👧‍👦", count: 375) + "；" + String(repeating: "根", count: 1951)
        let chunks = try LongSpeech.chunks(for: sample)
        try expect(chunks.joined() == sample, "Unicode graphemes and punctuation preserved")
        try expect(chunks.allSatisfy { $0.count <= 1000 && !$0.isEmpty }, "all chunks limited")
        try expect(chunks.first?.last == "\n", "prefer a nearby sentence boundary")
        let tinyTail = String(repeating: "甲", count: 1000) + "。"
        let tailParts = try LongSpeech.chunks(for: tinyTail)
        try expect(tailParts.last?.count == 64 && tailParts.joined() == tinyTail, "avoid punctuation-only final segments")
        let hardSplit = String(repeating: "🌿", count: 6000)
        try expect(try! LongSpeech.chunks(for: hardSplit).map(\.count) == Array(repeating: 1000, count: 6), "hard cut at grapheme boundaries")
        for invalid in ["", "  \n ", "good\0bad", String(repeating: "a", count: 6001)] {
            do { _ = try LongSpeech.chunks(for: invalid); throw ProbeError.assertion("invalid passed") }
            catch ProbeError.assertion(let why) { throw ProbeError.assertion(why) }
            catch { }
        }
        print("PASS: long text validation, punctuation, emoji, combining marks, hard split, exact reassembly")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("virtualchat-long-speech-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let unrelated = root.appendingPathComponent("keep-me.txt")
        try "untouched".write(to: unrelated, atomically: true, encoding: .utf8)
        let baseline: Set<String> = ["keep-me.txt"]
        let two = String(repeating: "甲", count: 850) + "。" + String(repeating: "乙", count: 350) + "。"
        let expectedChunks = try LongSpeech.chunks(for: two)
        let probe = RenderProbe(), progress = ProgressLog()
        let output = try await LongSpeech.synthesize(text: two, outputDirectory: root,
            onProgress: { n,total in progress.add(n,total) }) { text in
                let i = probe.next(text)
                return try makePCM(in: root, sample: Int16(i * 900))
            }
        try expect(probe.texts() == expectedChunks, "sequential engine calls in text order")
        try expect(progress.value() == [[0,2],[1,2],[2,2]], "progress for two segments")
        try expect(try! names(root) == baseline.union([output.lastPathComponent]), "no temporary outputs remain")
        let audio = try AVAudioFile(forReading: output)
        try expect(audio.length == 8192 + 2560 && audio.fileFormat.sampleRate == 32000 && audio.fileFormat.channelCount == 1, "exact 80 ms gap, valid PCM format")
        let samples = try readSamples(output)
        try expect(samples[1000] == 900 && samples[4096-1] == 0, "first part original samples plus edge fade")
        try expect(samples[4096..<6656].allSatisfy { $0 == 0 }, "80 ms of zero samples")
        try expect(samples[6656] == 0 && samples[6656+1000] == 1800, "second part fade and unmodified core")
        try fm.removeItem(at: output)
        print("PASS: real AVAudioFile WAV merge, exact frame count, measured gap, smooth joins, progress, file cleanup")

        let singleProgress = ProgressLog()
        let short = try await LongSpeech.synthesize(text: "短文本", outputDirectory: root,
            onProgress: { n,total in singleProgress.add(n,total) }) { _ in try makePCM(in: root) }
        try expect(try! names(root) == baseline.union([short.lastPathComponent]), "single short render returned unchanged")
        try expect(singleProgress.value() == [[0,1],[1,1]], "single progress")
        try fm.removeItem(at: short)

        let failedProbe = RenderProbe()
        do {
            _ = try await LongSpeech.synthesize(text: two, outputDirectory: root, onProgress: { _,_ in }) { text in
                if failedProbe.next(text) == 2 { throw ProbeError.expected }
                return try makePCM(in: root)
            }
            throw ProbeError.assertion("failure ignored")
        } catch ProbeError.expected { }
        try expect(try! names(root) == baseline, "cleanup after second encoder failure")
        do {
            _ = try await LongSpeech.synthesize(text: two, outputDirectory: root, onProgress: { _,_ in }) { _ in try makePCM(in: root, rate: 24000) }
            throw ProbeError.assertion("wrong sample rate accepted")
        } catch ProbeError.assertion(let reason) { throw ProbeError.assertion(reason) } catch { }
        try expect(try! names(root) == baseline, "invalid WAV cleaned")
        print("PASS: short synthesis delegation, second-segment failure cleanup, invalid sample-rate rejection")

        let cancellationProbe = RenderProbe(), cancellationProgress = ProgressLog()
        let job = Task {
            try await LongSpeech.synthesize(text: two, outputDirectory: root,
                onProgress: { n,total in cancellationProgress.add(n,total) }) { text in
                    if cancellationProbe.next(text) == 2 { try await Task.sleep(for: .seconds(10)) }
                    return try makePCM(in: root)
                }
        }
        for _ in 0..<200 {
            if cancellationProgress.value().contains([1,2]) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try expect(cancellationProgress.value().contains([1,2]), "first render before cancellation")
        job.cancel()
        do { _ = try await job.value; throw ProbeError.assertion("cancel ignored") }
        catch is CancellationError { }
        try expect(try! names(root) == baseline, "all owned files cleaned after cancellation")
        try expect(try! String(contentsOf: unrelated, encoding: .utf8) == "untouched", "unrelated user file intact")
        print("PASS: cancellation propagates and removes only job-created artifacts")
    }
}

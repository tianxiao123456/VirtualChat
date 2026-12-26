import Foundation
import AVFoundation

/// Local, sequential long-form speech. Existing voice engines remain the only inference backends.
enum LongSpeech {
    static let maximumCharacters = 6000
    static let segmentCharacters = 1000
    /// Fixed gap between rendered segments: 80 ms at 32 kHz.
    static let gapFrames: AVAudioFrameCount = 2560
    private static let rampFrames: AVAudioFramePosition = 160 // 5 ms, avoids a hard edge at the joins.
    private struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }

    /// Splits at punctuation and paragraph boundaries when possible, falling back to grapheme-safe cuts.
    /// The joined result reproduces the original text aside from leading/trailing whitespace.
    static func chunks(for text: String) throws -> [String] {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !prompt.contains("\0") else {
            throw Failure("请输入要朗读的文字。")
        }
        guard prompt.count <= maximumCharacters else {
            throw Failure("单次长文朗读最多 6000 字，请分批生成。")
        }
        let characters = Array(prompt)
        guard characters.count > segmentCharacters else { return [prompt] }
        let sentenceEnds: Set<Character> = ["。", "！", "？", "!", "?", ".", "；", ";", "…"]
        let clauseEnds: Set<Character> = ["，", ",", "、", "：", ":"]
        let closing: Set<Character> = ["”", "’", "」", "』", "》", "〉", ")", "）", "]", "】", "〕", "}", "\""]
        var result = [String]()
        var start = 0
        while start < characters.count {
            let remaining = characters.count - start
            // Reserve a useful final phrase instead of forcing a one-character or punctuation-only tail.
            let reserveTail = remaining > segmentCharacters && remaining < segmentCharacters + 64
            let hardEnd = reserveTail ? characters.count - 64 : min(start + segmentCharacters, characters.count)
            var end = hardEnd
            if hardEnd < characters.count {
                // Search the latter half first to avoid dozens of unnecessarily short inference processes.
                let lower = start + segmentCharacters / 2
                if let boundary = (lower..<hardEnd).reversed().first(where: {
                    sentenceEnds.contains(characters[$0]) || characters[$0].isNewline
                }) ?? (lower..<hardEnd).reversed().first(where: {
                    clauseEnds.contains(characters[$0]) || characters[$0].isWhitespace
                }) {
                    end = boundary + 1
                    // Keep adjacent punctuation and closing quote/bracket with the preceding sentence.
                    while end < hardEnd && (closing.contains(characters[end]) || sentenceEnds.contains(characters[end]) || characters[end].isWhitespace) {
                        end += 1
                    }
                }
            }
            result.append(String(characters[start..<end]))
            start = end
        }
        return result
    }

    /// completed/total progress starts at (0,n); final (n,n) is emitted once the WAV is ready.
    /// With a short input, the original engine file is returned directly.
    static func synthesize(text: String, version: String, profile: CustomVoiceProfile?,
                           warmProducer:(@Sendable (String)async throws->URL)?=nil,
                           onProgress: @escaping @Sendable (Int, Int) -> Void) async throws -> URL {
        let outputDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("VirtualChatVoice/outputs", isDirectory: true)
        return try await synthesize(text: text, outputDirectory: outputDirectory, onProgress: onProgress) { text in
            if let warmProducer{return try await warmProducer(text)}
            if version == "custom" {
                guard let profile else { throw Failure("请先设置自定义声库。") }
                return try await CustomVoice.synthesize(text: text, profile: profile)
            }
            return try await VoiceEngine.synthesize(text: text, version: version)
        }
    }

    /// Injection point used by local regression tests. A producer must transfer ownership of a
    /// *newly created, uniquely named* render file to this job; never return a pre-existing asset.
    static func synthesize(text: String, outputDirectory: URL,
                           onProgress: @escaping @Sendable (Int, Int) -> Void,
                           producer: @escaping @Sendable (String) async throws -> URL) async throws -> URL {
        let segments = try chunks(for: text).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let total = segments.count
        guard total > 0 else { throw Failure("请输入要朗读的文字。") }
        try Task.checkCancellation()
        onProgress(0, total)
        try Task.checkCancellation()
        let fm = FileManager.default
        if total == 1 {
            let output = try await producer(segments[0])
            var keep = false
            defer { if !keep { try? fm.removeItem(at: output) } }
            try Task.checkCancellation()
            _ = try openPCM(output)
            try Task.checkCancellation()
            onProgress(1, 1)
            try Task.checkCancellation()
            keep = true
            return output
        }

        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        // A hidden, unique scratch directory beside the final file enables an atomic move and
        // keeps partial renders out of the visible audio library.
        let id = UUID().uuidString
        let scratch = outputDirectory.appendingPathComponent(".long-speech-" + id, isDirectory: true)
        let output = outputDirectory.appendingPathComponent("long-speech-" + id + ".wav")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var published = false
        var keep = false
        defer {
            try? fm.removeItem(at: scratch)
            if published && !keep { try? fm.removeItem(at: output) }
        }
        var rendered = [URL]()
        for (index, segment) in segments.enumerated() {
            try Task.checkCancellation()
            let fresh = try await producer(segment)
            var moved = false
            defer { if !moved { try? fm.removeItem(at: fresh) } }
            try Task.checkCancellation()
            // Validate early to avoid wasting more inference work on a malformed segment.
            _ = try openPCM(fresh)
            let part = scratch.appendingPathComponent(String(index) + ".wav")
            try fm.moveItem(at: fresh, to: part)
            moved = true
            rendered.append(part)
            if index + 1 < total {
                onProgress(index + 1, total)
            }
        }
        try Task.checkCancellation()
        let merged = scratch.appendingPathComponent("merged.wav")
        try concatenate(rendered, to: merged)
        try Task.checkCancellation()
        _ = try openPCM(merged)
        try fm.moveItem(at: merged, to: output) // no replacing pre-existing files
        published = true
        try Task.checkCancellation()
        onProgress(total, total)
        try Task.checkCancellation()
        keep = true
        return output
    }

    private static func openPCM(_ url: URL) throws -> AVAudioFile {
        guard url.pathExtension.lowercased() == "wav",
              let audio = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
              audio.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM,
              audio.fileFormat.channelCount == 1, audio.fileFormat.sampleRate == 32000,
              audio.length > 3200 else {
            throw Failure("声库未生成有效的 32 kHz 单声道 PCM WAV，请重新生成。")
        }
        return audio
    }

    private static func concatenate(_ parts: [URL], to target: URL) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 32000, channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192),
              let gap = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: gapFrames),
              let zero = gap.int16ChannelData?[0] else {
            throw Failure("无法创建长文 WAV 音频缓冲区。")
        }
        gap.frameLength = gapFrames
        zero.update(repeating: 0, count: Int(gapFrames))
        let writer = try AVAudioFile(forWriting: target, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            if index > 0 { try writer.write(from: gap) }
            let input = try openPCM(part)
            let length = input.length
            var offset: AVAudioFramePosition = 0
            while offset < length {
                try Task.checkCancellation()
                let count = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), length - offset))
                buffer.frameLength = 0
                try input.read(into: buffer, frameCount: count)
                guard buffer.frameLength > 0, let samples = buffer.int16ChannelData?[0] else {
                    throw Failure("无法读取长文的一段音频。")
                }
                // Only touch the 5 ms edge nearest a join. Preserve other samples exactly.
                for i in 0..<Int(buffer.frameLength) {
                    let frame = offset + AVAudioFramePosition(i)
                    var gain = 1.0
                    if index > 0 && frame < rampFrames {
                        gain = Double(frame) / Double(rampFrames)
                    }
                    if index < parts.count - 1 && length - 1 - frame < rampFrames {
                        gain = min(gain, Double(max(0, length - 1 - frame)) / Double(rampFrames))
                    }
                    if gain < 1 { samples[i] = Int16((Double(samples[i]) * gain).rounded()) }
                }
                try writer.write(from: buffer)
                offset += AVAudioFramePosition(buffer.frameLength)
            }
        }
    }
}

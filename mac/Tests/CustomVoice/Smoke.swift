import Foundation
import AVFoundation

@main struct Smoke {
    static func main() async throws {
        let fm = FileManager.default
        let base = fm.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice/GPT-SoVITS")
        let refs = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("references/references.json"))) as! [String: String]
        let profile = CustomVoiceProfile(
            name: "Local trusted alternate profile",
            gptPath: base.appendingPathComponent("GPT_weights_v2/virtualchat-e4.ckpt").path,
            sovitsPath: base.appendingPathComponent("SoVITS_weights_v2/virtualchat_e4_s688.pth").path,
            referencePath: base.appendingPathComponent("references/virtualchat_0012.wav").path,
            transcript: refs["virtualchat_0012.wav"]!,
            language: "zh")
        try CustomVoice.validate(profile)
        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(CustomVoiceProfile.self, from: data)
        precondition(decoded == profile)
        var variants: [CustomVoiceProfile] = []
        var bad = profile; bad.gptPath = "/tmp/not-present.ckpt"; variants.append(bad)
        bad = profile; bad.transcript = "   "; variants.append(bad)
        bad = profile; bad.language = "xx"; variants.append(bad)
        bad = profile; bad.referencePath = profile.gptPath; variants.append(bad)
        bad = profile; bad.name = ""; variants.append(bad)
        for bad in variants {
            do { try CustomVoice.validate(bad); fatalError("invalid profile passed") }
            catch { print("expected invalid profile rejected: \(error.localizedDescription)") }
        }
        let canceled = Task {
            return try await CustomVoice.synthesize(text: "Cancellation test only", profile: profile)
        }
        canceled.cancel()
        do { _ = try await canceled.value; fatalError("cancel ignored") }
        catch is CancellationError { print("pre-canceled request rejected") }
        if CommandLine.arguments.contains("--validate-only") { return }
        let wav = try await CustomVoice.synthesize(text: "自定义声库测试成功，今天也要好好照顾自己。", profile: profile)
        defer { try? fm.removeItem(at: wav) } // Only this test-generated WAV.
        let audio = try AVAudioFile(forReading: wav)
        precondition(audio.fileFormat.sampleRate == 32000 && audio.fileFormat.channelCount == 1 && audio.length > 3200)
        print("actual custom synthesis: \(wav.path), \(Double(audio.length)/32000) sec 32000 Hz mono")
    }
}

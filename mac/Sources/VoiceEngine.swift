import Foundation
import AVFoundation
import Darwin

/// A local-only adapter for the user's existing VirtualChatVoice GPT-SoVITS installation.
/// Runs one model process at a time. Input is never sent to any TTS service.
enum VoiceEngine {
    private static let lane = DispatchQueue(label: "local.virtualchat.voice-inference", qos: .userInitiated)
    /// Data paths belong to the bundled voice runtime and the owner's
    /// existing voice installation, never an API or system-wide dependency.
    static func nltkDataPath(root: URL) -> String {
        let local = root.appendingPathComponent("gpt-env/nltk_data").path
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("voice-setup/nltk_data").path
        return [bundled, Optional(local)].compactMap { $0 }.joined(separator: ":")
    }

    private struct VoiceError: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }
    /// Lock also closes the race between a task being cancelled and Process.run().
    private final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var timedOut = false
        private var child: Process?
        func cancel() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            if let child, child.isRunning { terminateOwned(child) }
        }
        private func terminateOwned(_ process:Process){
            process.terminate()
            // Only the exact inference subprocess owned by this job may be killed.
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+2){[weak self,weak process] in
                guard let self,let process else{return}
                self.lock.lock();defer{self.lock.unlock()}
                if self.child === process,process.isRunning{Darwin.kill(process.processIdentifier,SIGKILL)}
            }
        }
        func check() throws {
            lock.lock(); defer { lock.unlock() }
            if timedOut { throw VoiceError("本地声库合成超时，请重试较短的回复。") }
            if cancelled { throw CancellationError() }
        }
        func launch(_ p: Process,timeout:TimeInterval) throws {
            lock.lock(); defer { lock.unlock() }
            if cancelled { throw CancellationError() }
            try p.run(); child = p
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+timeout){[weak self,weak p] in
                guard let self,let p else{return}
                self.lock.lock();defer{self.lock.unlock()}
                guard self.child === p,p.isRunning,!self.cancelled else{return}
                self.timedOut=true;self.terminateOwned(p)
            }
        }
        func clear() {
            lock.lock(); defer { lock.unlock() }
            child = nil
        }
    }
    static func synthesize(text: String, version: String = "e4",timeout:TimeInterval=180) async throws -> URL {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !prompt.contains("\0") else { throw VoiceError("请输入要朗读的文字。") }
        guard prompt.count <= 1200 else { throw VoiceError("单次最多朗读 1200 字，请分段生成。") }
        guard version == "e4" || version == "e6" else { throw VoiceError("请选择 e4 或 e6 声库版本。") }
        let job = Job()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lane.async {
                    do { continuation.resume(returning: try render(prompt, version, job,timeout:timeout)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { job.cancel() }
    }
    private static func render(_ text: String, _ version: String, _ job: Job,timeout:TimeInterval) throws -> URL {
        try job.check()
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice", isDirectory: true)
        func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }
        let python = path("gpt-env/bin/python"), script = path("voice_tts.py")
        let gpt = path("GPT-SoVITS")
        guard fm.isExecutableFile(atPath: python), fm.isReadableFile(atPath: script),
              fm.isReadableFile(atPath: path("GPT-SoVITS/GPT_weights_v2/virtualchat-" + version + ".ckpt")) else {
            throw VoiceError("没找到本机VirtualChat 伙伴声库。请确认 ~/VirtualChatVoice 内有 GPT-SoVITS、gpt-env 和 voice_tts.py。")
        }
        let outdir = root.appendingPathComponent("outputs", isDirectory: true)
        try fm.createDirectory(at: outdir, withIntermediateDirectories: true)
        let out = outdir.appendingPathComponent("VirtualChat 伙伴-" + version + "-" + UUID().uuidString + ".wav")
        var keep = false
        defer { job.clear(); if !keep { try? fm.removeItem(at: out) } }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        // "--text=..." allows even a leading hyphen without argparse treating text as an option.
        process.arguments = [script, "--epoch", String(version.dropFirst()), "--text=" + text, "--output", out.path]
        process.currentDirectoryURL = URL(fileURLWithPath: gpt, isDirectory: true)
        process.environment = [
            "HOME": fm.homeDirectoryForCurrentUser.path,
            "PATH": fm.homeDirectoryForCurrentUser.path + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8", "PYTHONUTF8": "1", "PYTHONIOENCODING": "utf-8",
            "PYTHONPATH": gpt + "/GPT_SoVITS:" + gpt, "version": "v2",
            "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "HF_DATASETS_OFFLINE":"1",
            "NLTK_DATA": nltkDataPath(root: root),
            "HF_HOME": path("cache/huggingface"), "TORCH_HOME": path("cache/torch"),
            "NUMBA_CACHE_DIR": path("cache/numba"), "MPLCONFIGDIR": path("cache/matplotlib"),
            "TMPDIR": path("temp"), "OMP_NUM_THREADS": "4", "MKL_NUM_THREADS": "4", "OPENBLAS_NUM_THREADS": "4"
        ]
        // The upstream CLI prints the prompt; avoid privacy-sensitive persistent logs or pipe deadlocks.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try job.launch(process,timeout:timeout.isFinite ? min(300,max(5,timeout)):180)
        process.waitUntilExit()
        try job.check()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw VoiceError("本地合成未完成（退出码 \(process.terminationStatus)）。请缩短文本再试；也可用声库原启动菜单检查模型。")
        }
        guard let audio = try? AVAudioFile(forReading: out), audio.length > 3200,
              audio.fileFormat.channelCount == 1, audio.fileFormat.sampleRate == 32000 else {
            throw VoiceError("声库未生成有效的 32 kHz 单声道 WAV，请重新生成。")
        }
        try job.check()
        keep = true
        return out
    }
}

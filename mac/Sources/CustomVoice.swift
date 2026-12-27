import Foundation
import AVFoundation
import Darwin

/// Paths are references to explicitly selected, locally stored, trusted model files.
struct CustomVoiceProfile: Codable, Equatable {
    var name: String = ""
    var gptPath: String = ""
    var sovitsPath: String = ""
    var referencePath: String = ""
    var transcript: String = ""
    var language: String = "zh"
    var engine:String? = nil
    var rvcPath:String? = nil
    var sourceURL:String? = nil
    var isRVC:Bool{engine=="rvc"}
}

enum CustomVoice {
    private static var localRoot:URL{FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice",isDirectory:true)}
    static let languages = ["zh", "en", "ja", "ko", "yue"]
    private static let lane = DispatchQueue(label: "local.virtualchat.custom-voice", qos: .userInitiated)
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }
    private struct Request: Encodable {
        let text: String
        let profile: CustomVoiceProfile
    }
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
            if timedOut { throw Failure("本地声库合成超时，请重试较短的回复。") }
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
    private static func trim(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func file(_ raw: String, ext: String, label: String) throws -> URL {
        let fm = FileManager.default
        guard !raw.contains("\0"), raw.hasPrefix("/") else {
            throw Failure("请选择有效的\(label)文件。")
        }
        let url = URL(fileURLWithPath: raw).resolvingSymlinksInPath().standardizedFileURL
        guard url.pathExtension.lowercased() == ext,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) > 0,
              fm.isReadableFile(atPath: url.path) else {
            throw Failure("\(label)未找到或格式不正确（需要 .\(ext) 文件）。")
        }
        return url
    }
    static func validate(_ profile: CustomVoiceProfile) throws {
        guard !trim(profile.name).isEmpty, profile.name.count <= 100, !profile.name.contains("\0") else {
            throw Failure("请输入不超过100字的声库名称。")
        }
        if profile.isRVC {
            _=try file(profile.rvcPath ?? "",ext:"pth",label:"RVC 权重")
            guard languages.contains(profile.language),FileManager.default.isExecutableFile(atPath:localRoot.appendingPathComponent("rvc-env/bin/python").path),
                  FileManager.default.isReadableFile(atPath:localRoot.appendingPathComponent("RVC/infer/cli.py").path) else{throw Failure("RVC 本机推理环境尚未安装。")}
            return
        }
        guard profile.engine==nil || profile.engine=="gpt" else{throw Failure("不支持该声库格式。")}
        _ = try file(profile.gptPath, ext: "ckpt", label: "GPT 权重")
        _ = try file(profile.sovitsPath, ext: "pth", label: "SoVITS 权重")
        let wav = try file(profile.referencePath, ext: "wav", label: "参考音频")
        guard let audio = try? AVAudioFile(forReading: wav),
              audio.fileFormat.sampleRate > 0,
              (3.0...10.0).contains(Double(audio.length) / audio.fileFormat.sampleRate) else {
            throw Failure("参考音频需要是可读的 3–10 秒 WAV 语音。")
        }
        guard !trim(profile.transcript).isEmpty, !profile.transcript.contains("\0"), profile.transcript.count <= 1200 else {
            throw Failure("请输入与参考音频完全对应的台词（最多1200字）。")
        }
        guard languages.contains(profile.language) else {
            throw Failure("请选择中文、英语、日语、韩语或粤语。")
        }
    }
    static func synthesize(text: String, profile: CustomVoiceProfile,timeout:TimeInterval=180) async throws -> URL {
        let prompt = trim(text)
        guard !prompt.isEmpty, !prompt.contains("\0") else { throw Failure("请输入要朗读的文字。") }
        guard prompt.count <= 1200 else { throw Failure("单次最多朗读1200字，请分段生成。") }
        try validate(profile)
        let job = Job()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lane.async {
                    do { continuation.resume(returning: try (profile.isRVC ? renderRVC(prompt,profile,job,timeout:timeout):render(prompt, profile, job,timeout:timeout))) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { job.cancel() }
    }
    private static func render(_ text: String, _ initialProfile: CustomVoiceProfile, _ job: Job,timeout:TimeInterval) throws -> URL {
        try job.check()
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice", isDirectory: true)
        func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }
        let python = path("gpt-env/bin/python"), gpt = path("GPT-SoVITS")
        guard fm.isExecutableFile(atPath: python),
              fm.isReadableFile(atPath: path("GPT-SoVITS/GPT_SoVITS/TTS_infer_pack/TTS.py")),
              fm.isReadableFile(atPath: path("GPT-SoVITS/GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large/pytorch_model.bin")),
              fm.isReadableFile(atPath: path("GPT-SoVITS/GPT_SoVITS/pretrained_models/chinese-hubert-base/pytorch_model.bin")) else {
            throw Failure("自定义声库需要已安装本地 GPT-SoVITS v2 运行环境；请先执行离线声库安装。")
        }
        // The bridge is bundled by the app; user-supplied scripts are never executed.
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("custom-voice/synthesize.py"),
              fm.isReadableFile(atPath: script.path) else {
            throw Failure("缺少自定义声库组件，请使用完整应用安装包。")
        }
        var profile = initialProfile
        profile.gptPath = try file(profile.gptPath, ext: "ckpt", label: "GPT 权重").path
        profile.sovitsPath = try file(profile.sovitsPath, ext: "pth", label: "SoVITS 权重").path
        profile.referencePath = try file(profile.referencePath, ext: "wav", label: "参考音频").path
        let outdir = root.appendingPathComponent("outputs", isDirectory: true)
        try fm.createDirectory(at: outdir, withIntermediateDirectories: true)
        let out = outdir.appendingPathComponent("custom-voice-" + UUID().uuidString + ".wav")
        let scratch = root.appendingPathComponent("temp/custom-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var keep = false
        defer {
            job.clear()
            try? fm.removeItem(at: scratch)
            if !keep { try? fm.removeItem(at: out) }
        }
        let request = scratch.appendingPathComponent("request.json")
        let payload = try JSONEncoder().encode(Request(text: text, profile: profile))
        guard fm.createFile(atPath: request.path, contents: payload, attributes: [.posixPermissions: 0o600]) else {
            throw Failure("无法创建本地临时语音请求。")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = [script.path, "--root", root.path, "--request", request.path, "--output", out.path]
        process.currentDirectoryURL = URL(fileURLWithPath: gpt, isDirectory: true)
        process.environment = [
            "HOME": fm.homeDirectoryForCurrentUser.path,
            "PATH": path("bin") + ":" + fm.homeDirectoryForCurrentUser.path + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8", "PYTHONUTF8": "1", "PYTHONIOENCODING": "utf-8",
            "PYTHONPATH": gpt + "/GPT_SoVITS:" + gpt, "version": "v2",
            "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "HF_DATASETS_OFFLINE": "1",
            "NLTK_DATA": VoiceEngine.nltkDataPath(root:root),
            "TORCH_FORCE_WEIGHTS_ONLY_LOAD": "1",
            "HF_HOME": path("cache/huggingface"), "TORCH_HOME": path("cache/torch"),
            "NUMBA_CACHE_DIR": path("cache/numba"), "MPLCONFIGDIR": path("cache/matplotlib"),
            "TMPDIR": scratch.path, "OMP_NUM_THREADS": "4", "MKL_NUM_THREADS": "4", "OPENBLAS_NUM_THREADS": "4"
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        // The bridge writes a short allowlisted error code, never the arbitrary traceback or input text.
        process.standardError = FileHandle.nullDevice
        try job.launch(process,timeout:timeout.isFinite ? min(300,max(5,timeout)):180)
        process.waitUntilExit()
        try job.check()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let code = (try? String(contentsOf: scratch.appendingPathComponent("error-code"), encoding: .utf8)) ?? ""
            switch code {
            case "unsupported_version": throw Failure("当前只支持 GPT-SoVITS v2 的完整权重（不支持其他版本或 LoRA）。")
            case "unsafe_weights": throw Failure("权重无法通过本地安全加载。请选择受信任的标准 v2 推理权重；不要使用训练检查点或任意 pickle 文件。")
            case "reference": throw Failure("参考音频或对应台词无效，请使用清晰的 3–10 秒 WAV，并填写准确台词。")
            case "output": throw Failure("自定义声库未生成有效音频；请检查权重配对和参考语音。")
            default: throw Failure("自定义语音生成失败。请确认 GPT / SoVITS 为配套 v2 权重、语言与参考音频相符，且运行环境完整。")
            }
        }
        guard let audio = try? AVAudioFile(forReading: out), audio.length > 3200,
              audio.fileFormat.channelCount == 1, audio.fileFormat.sampleRate == 32000 else {
            throw Failure("自定义声库未生成有效的 32 kHz 单声道 WAV。")
        }
        try job.check()
        keep = true
        return out
    }
    private static func renderRVC(_ text:String,_ profile:CustomVoiceProfile,_ job:Job,timeout:TimeInterval)throws->URL{
        try job.check()
        let fm=FileManager.default,root=localRoot
        let weight=try file(profile.rvcPath ?? "",ext:"pth",label:"RVC 权重")
        guard let bridge=Bundle.main.resourceURL?.appendingPathComponent("voice-discovery/rvc.py") else{throw Failure("缺少 RVC 转换组件。")}
        let scratch=root.appendingPathComponent("temp/rvc-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:scratch,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let outdir=root.appendingPathComponent("outputs",isDirectory:true);try fm.createDirectory(at:outdir,withIntermediateDirectories:true)
        let out=outdir.appendingPathComponent("rvc-custom-"+UUID().uuidString+".wav")
        var keep=false
        defer{job.clear();try? fm.removeItem(at:scratch);if !keep{try? fm.removeItem(at:out)}}
        let input=scratch.appendingPathComponent("text.txt"),aiff=scratch.appendingPathComponent("base.aiff"),wav=scratch.appendingPathComponent("base.wav")
        try Data(text.utf8).write(to:input,options:.withoutOverwriting)
        let limit=timeout.isFinite ? min(300,max(5,timeout)):180
        func run(_ exe:String,_ args:[String],_ duration:Double,environment:[String:String]?=nil)throws{
            let p=Process();p.executableURL=URL(fileURLWithPath:exe);p.arguments=args;p.currentDirectoryURL=scratch
            if let environment{p.environment=environment}
            p.standardInput=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
            try job.launch(p,timeout:duration);p.waitUntilExit();try job.check();job.clear()
            guard p.terminationStatus==0 else{throw Failure("RVC 推理失败，请确认声库格式和本机推理环境。")}
        }
        try run("/usr/bin/say",["-f",input.path,"-o",aiff.path],min(45,limit))
        try run("/usr/bin/afconvert",[aiff.path,wav.path,"-f","WAVE","-d","LEI16@32000"],min(20,limit))
        try run(root.appendingPathComponent("rvc-env/bin/python").path,[bridge.path,root.path,weight.path,wav.path,out.path],limit,environment:[
            "PATH":fm.homeDirectoryForCurrentUser.path+"/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin","HOME":fm.homeDirectoryForCurrentUser.path,"TMPDIR":scratch.path,
            "OMP_NUM_THREADS":"1","MKL_NUM_THREADS":"1","OPENBLAS_NUM_THREADS":"1","NUMBA_CACHE_DIR":root.appendingPathComponent("cache/numba-rvc").path,
            "PYTHONDONTWRITEBYTECODE":"1","HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1"
        ])
        guard let audio=try? AVAudioFile(forReading:out),audio.length>3200,audio.fileFormat.sampleRate==32000,audio.fileFormat.channelCount==1 else{throw Failure("RVC 未生成有效的 32 kHz 单声道音频。")}
        keep=true;return out
    }

}

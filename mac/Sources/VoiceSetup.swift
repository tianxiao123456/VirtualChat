import Foundation

/// Optional, local-only installation. The chat UI never depends on this.
enum VoiceSetup {
    private static let fm = FileManager.default
    private static let lane = DispatchQueue(label: "local.virtualchat.voice-setup")
    static var root: URL { fm.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice", isDirectory: true) }
    static var isInstalled: Bool {
        let files = [
            "voice_tts.py",
            "GPT-SoVITS/GPT_weights_v2/virtualchat-e4.ckpt",
            "GPT-SoVITS/GPT_weights_v2/virtualchat-e6.ckpt",
            "GPT-SoVITS/SoVITS_weights_v2/virtualchat_e4_s688.pth",
            "GPT-SoVITS/SoVITS_weights_v2/virtualchat_e6_s1032.pth",
            "GPT-SoVITS/references/references.json",
            "GPT-SoVITS/references/virtualchat_0012.wav",
            "GPT-SoVITS/GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large/pytorch_model.bin",
            "GPT-SoVITS/GPT_SoVITS/pretrained_models/chinese-hubert-base/pytorch_model.bin",
            "GPT-SoVITS/GPT_SoVITS/text/G2PWModel/g2pW.onnx"
        ]
        return fm.isExecutableFile(atPath: root.appendingPathComponent("gpt-env/bin/python").path)
            && files.allSatisfy { fm.isReadableFile(atPath: root.appendingPathComponent($0).path) }
    }
    static func isReadyForVoice(_ voice:String,profile:CustomVoiceProfile?)->Bool{
        if voice=="custom",let profile,profile.isRVC{return (try? CustomVoice.validate(profile)) != nil}
        let common=["GPT-SoVITS/GPT_SoVITS/TTS_infer_pack/TTS.py",
            "GPT-SoVITS/GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large/pytorch_model.bin",
            "GPT-SoVITS/GPT_SoVITS/pretrained_models/chinese-hubert-base/pytorch_model.bin",
            "GPT-SoVITS/GPT_SoVITS/text/G2PWModel/g2pW.onnx"]
        guard fm.isExecutableFile(atPath:root.appendingPathComponent("gpt-env/bin/python").path),
              common.allSatisfy({fm.isReadableFile(atPath:root.appendingPathComponent($0).path)}) else{return false}
        if voice=="custom"{
            guard let profile else{return false}
            return (try? CustomVoice.validate(profile)) != nil
        }
        guard ["e4","e6"].contains(voice) else{return false}
        let weights=root.appendingPathComponent("GPT-SoVITS/SoVITS_weights_v2")
        let matches=(try? fm.contentsOfDirectory(atPath:weights.path))?.filter{$0.hasPrefix("virtualchat_"+voice+"_s") && $0.hasSuffix(".pth")} ?? []
        return matches.count==1 && fm.isReadableFile(atPath:weights.appendingPathComponent(matches[0]).path) &&
            ["voice_tts.py","GPT-SoVITS/GPT_weights_v2/virtualchat-"+voice+".ckpt",
             "GPT-SoVITS/references/references.json","GPT-SoVITS/references/virtualchat_0012.wav"].allSatisfy{fm.isReadableFile(atPath:root.appendingPathComponent($0).path)}
    }
    static let packageFiles = [
        "VirtualChat_Pinned_Source.zip", "VirtualChat_GPT_BaseAssets.zip",
        "VirtualChat_GPT_SoVITS_v2_e4_e6.zip", "VirtualChat_Mac_ARM64_Runtime.zip"
    ]
    static let baseParts = (1...4).map { String(format: "VirtualChat_GPT_BaseAssets.zip.part%02d", $0) }
    static func isPackageFolder(_ folder: URL) -> Bool {
        func has(_ file: String) -> Bool { fm.isReadableFile(atPath: folder.appendingPathComponent(file).path) }
        let other = packageFiles.filter { $0 != "VirtualChat_GPT_BaseAssets.zip" }
        return other.allSatisfy(has) && (has("VirtualChat_GPT_BaseAssets.zip") || baseParts.allSatisfy(has))
    }
    /// Never searches or reads arbitrary files; only the four known filenames in conventional locations.
    static var suggestedFolder: URL? {
        let candidates = [
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("VoiceInstallKit"),
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("VoiceInstallKitPortable"),
            root.appendingPathComponent("companion-app/build/VoiceInstallKit"),
            root.appendingPathComponent("companion-app/build/VoiceInstallKitPortable"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/VoiceInstallKit"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/VoiceInstallKitPortable"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        ]
        return candidates.first(where: isPackageFolder)
    }
    private struct Failure: LocalizedError {
        var reason: String
        var errorDescription: String? { reason }
    }
    /// Installs atomically into a new private user directory. Existing installs are never overwritten.
    /// Offline: no network service, account or administrator privileges needed.
    static func install(from folder: URL) async throws {
        if isInstalled { return }
        guard isPackageFolder(folder) else {
            throw Failure(reason: "文件夹缺少完整离线安装包。请选择完整 VoiceInstallKit 或 VoiceInstallKitPortable 文件夹。")
        }
        guard let resource = Bundle.main.resourceURL?.appendingPathComponent("voice-setup/install.sh"),
              fm.isReadableFile(atPath: resource.path) else {
            throw Failure(reason: "安装器文件缺失，请使用完整的应用安装包。")
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lane.async {
                do {
                    // The second concurrent caller might find the first already finished.
                    if isInstalled { continuation.resume(); return }
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
                    p.arguments = [resource.path, folder.path, root.path]
                    let pipe = Pipe()
                    p.standardOutput = pipe
                    p.standardError = pipe
                    p.standardInput = FileHandle.nullDevice
                    try p.run()
                    // Drain before waiting, including verification/synthesis progress; prevent pipe deadlock.
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    guard p.terminationStatus == 0, isInstalled else {
                        let detail = String(data: data, encoding: .utf8)?
                            .split(whereSeparator: \.isNewline).suffix(5).joined(separator: "\n") ?? ""
                        throw Failure(reason: "声库安装未完成。原有文件未被覆盖。\n" + detail)
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

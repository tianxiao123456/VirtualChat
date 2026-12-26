import Foundation
import Darwin
enum VoiceModelImport {
    static func inspect(file:URL,folder:URL,name:String) async throws -> CustomVoiceProfile {
        let root=VoiceSetup.root
        let options=["gpt-env/bin/python","rvc-env/bin/python"].map{root.appendingPathComponent($0)}
        guard let python=options.first(where:{FileManager.default.isExecutableFile(atPath:$0.path)}),
              let script=Bundle.main.resourceURL?.appendingPathComponent("voice-discovery/import.py") else{throw VoiceDiscoveryError.message("本机推理环境尚未安装。")}
        let proc=Process()
        proc.executableURL=python;proc.arguments=[script.path,file.path,folder.path,root.path]
        proc.currentDirectoryURL=folder
        proc.environment=["PATH":"/usr/bin:/bin","HOME":FileManager.default.homeDirectoryForCurrentUser.path,"TMPDIR":folder.path,"OMP_NUM_THREADS":"1","MKL_NUM_THREADS":"1","OPENBLAS_NUM_THREADS":"1","PYTHONDONTWRITEBYTECODE":"1","TORCH_FORCE_WEIGHTS_ONLY_LOAD":"1"]
        proc.standardInput=FileHandle.nullDevice;proc.standardOutput=FileHandle.nullDevice;proc.standardError=FileHandle.nullDevice
        try proc.run()
        defer{if proc.isRunning{proc.terminate();if proc.isRunning{kill(proc.processIdentifier,SIGKILL)}};proc.waitUntilExit()}
        let limit=ContinuousClock.now.advanced(by:.seconds(120))
        while proc.isRunning{try Task.checkCancellation();guard ContinuousClock.now<limit else{throw VoiceDiscoveryError.message("声库校验超时")};try await Task.sleep(for:.milliseconds(100))}
        guard proc.terminationStatus==0 else{throw VoiceDiscoveryError.message("模型格式不兼容、文件缺失或未通过安全加载。GPT-SoVITS v2 包需配套权重、WAV 和 voice.json。")}
        let data=try Data(contentsOf:folder.appendingPathComponent("validated.json"));guard data.count<16000,
              var object=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw VoiceDiscoveryError.message("校验结果无效")}
        object["name"]=String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(60))
        let profile=try JSONDecoder().decode(CustomVoiceProfile.self,from:JSONSerialization.data(withJSONObject:object))
        try CustomVoice.validate(profile);return profile
    }
}

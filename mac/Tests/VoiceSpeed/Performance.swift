import Foundation
import AVFoundation
@main struct Speed {
 @MainActor static func main() async throws{
    let src=URL(fileURLWithPath:CommandLine.arguments[1]),root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice")
    let fast=CommandLine.arguments[2]=="fast"
    let mode=CommandLine.arguments[3]
    var profile:CustomVoiceProfile?
    if mode=="rvc" {
        profile=CustomVoiceProfile(name:"RVC fixture",language:"zh",engine:"rvc",rvcPath:root.appendingPathComponent("RVC/assets/weights/virtualchat_e5_s1555.pth").path)
    }else if mode=="custom" {
        let ref=root.appendingPathComponent("GPT-SoVITS/references/virtualchat_0012.wav")
        let metadata=try JSONDecoder().decode([String:String].self,from:Data(contentsOf:ref.deletingLastPathComponent().appendingPathComponent("references.json")))
        profile=CustomVoiceProfile(name:"GPT fixture",gptPath:root.appendingPathComponent("GPT-SoVITS/GPT_weights_v2/virtualchat-e4.ckpt").path,sovitsPath:root.appendingPathComponent("GPT-SoVITS/SoVITS_weights_v2/virtualchat_e4_s688.pth").path,referencePath:ref.path,transcript:metadata["virtualchat_0012.wav"]!,language:"zh",engine:"gpt")
    }
    let session=CallVoiceSession(version:profile==nil ? "e4":"custom",helper:src,profile:profile,fast:fast)
    session.prewarm();defer{session.close()}
    for (index,text) in ["你好。","我在呢。","今天过得怎么样？","当然可以，我马上帮你看看。","嗯嗯，我知道啦。"].enumerated(){
        let start=ProcessInfo.processInfo.systemUptime
        let url=try await session.synthesize(text:text,timeout:60)
        let elapsed=ProcessInfo.processInfo.systemUptime-start
        let file=try AVAudioFile(forReading:url)
        precondition(file.length>3200 && file.fileFormat.sampleRate==32000 && file.fileFormat.channelCount==1)
        try FileManager.default.removeItem(at:url)
        print(index==0 ? "cold+warm" : "warm","chars",text.count,"seconds",String(format:"%.3f",elapsed))
    }
 }
}

import Foundation
@main struct Smoke {
    @MainActor static func main() throws {
        let root=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let audio=root.appendingPathComponent("audio")
        try FileManager.default.createDirectory(at:audio,withIntermediateDirectories:true)
        let bytes=Data([82,73,70,70,0,0,0,0,87,65,86,69,0]) // RIFF/WAVE fixture header, not actual playback
        let a=audio.appendingPathComponent("first.wav"),b=audio.appendingPathComponent("second.wav")
        try bytes.write(to:a);try bytes.write(to:b)
        let date=Date(timeIntervalSince1970:1000)
        let text="这是一条长度超过十个字的消息。下一句"
        let first=try VoiceFileNaming.publish(a,voice:"测试声库",text:text,at:date,directory:audio)
        let second=try VoiceFileNaming.publish(b,voice:"测试声库",text:text,at:date,directory:audio)
        precondition(first != second && FileManager.default.fileExists(atPath:first.path) && FileManager.default.fileExists(atPath:second.path))
        precondition(VoiceFileNaming.summary(text).count<=10 && first.lastPathComponent.hasPrefix("测试声库-"+String(text.prefix(10))+"-") )
        precondition(VoiceFileNaming.summary("api key=fixture-secret")=="私密内容")
        precondition(VoiceFileNaming.clean("../a/b:c",max:10,fallback:"空")=="abc")
        let files=root.appendingPathComponent("files.json"),rates=root.appendingPathComponent("rates.json")
        let id1=UUID(),id2=UUID()
        do {
            let idx=MessageAudioIndex(directory:audio,files:try LocalDraftCache(mode:"audio",storeURL:files),rates:try LocalDraftCache(mode:"rates",storeURL:rates))
            idx.remember(first,for:id1);idx.remember(second,for:id2);idx.setRate(1.5,for:id1);idx.setRate(2,for:id2)
            precondition(idx.file(for:id1)==first && idx.file(for:id2)==second && idx.rate(for:id1,fallback:1)==1.5 && idx.rate(for:id2,fallback:1)==2)
        }
        let loaded=MessageAudioIndex(directory:audio,files:try LocalDraftCache(mode:"audio",storeURL:files),rates:try LocalDraftCache(mode:"rates",storeURL:rates))
        precondition(loaded.file(for:id1)==first && loaded.rate(for:id2,fallback:1)==2)
        loaded.setRate(9,for:id1);precondition(loaded.rate(for:id1,fallback:1)==1.5)
        loaded.forget(id1);precondition(loaded.file(for:id1)==nil && FileManager.default.fileExists(atPath:first.path) && loaded.file(for:id2)==second)
        print("PASS per-message audio association, independent rates, restart, removal leaves WAV untouched, filename summary, no overwrite")
    }
}

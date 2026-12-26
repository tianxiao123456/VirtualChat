import Foundation

/// Persistent local association keyed by exact visible message UUID, never by
/// most-recent playback. Only validated basenames inside the audio library are stored.
final class MessageAudioIndex {
    static let rates:[Float]=[0.75,1,1.25,1.5,2]
    private let directory:URL
    private let files:LocalDraftCache?
    private let rates:LocalDraftCache?
    private var memory:[UUID:String]=[:]
    private var memoryRates:[UUID:Float]=[:]
    init(directory:URL=VoiceLibraryIndex.root,files:LocalDraftCache?=try? LocalDraftCache(mode:"chat-audio"),rates:LocalDraftCache?=try? LocalDraftCache(mode:"chat-audio-rate")) {
        self.directory=directory;self.files=files;self.rates=rates
    }
    func remember(_ file:URL,for id:UUID){
        guard VoiceLibraryIndex.allowedFile(file,in:directory) else{return}
        let name=file.lastPathComponent;memory[id]=name;try? files?.set(name,for:id)
    }
    func file(for id:UUID)->URL? {
        guard let name=memory[id] ?? files?.text(for:id),!name.isEmpty,!name.hasPrefix("."),!name.contains("/"),!name.contains("\\"),!name.contains("\0") else{return nil}
        let file=directory.appendingPathComponent(name)
        return VoiceLibraryIndex.allowedFile(file,in:directory) ? file:nil
    }
    func rate(for id:UUID,fallback:Float)->Float {
        let stored=memoryRates[id] ?? rates?.text(for:id).flatMap(Float.init)
        return stored.flatMap{Self.rates.contains($0) ? $0:nil} ?? fallback
    }
    func setRate(_ value:Float,for id:UUID){
        guard Self.rates.contains(value) else{return}
        memoryRates[id]=value;try? rates?.set(String(value),for:id)
    }
    func forget(_ id:UUID){memory[id]=nil;memoryRates[id]=nil;try? files?.remove(id);try? rates?.remove(id)}
}

/// Human-readable naming for newly retained app audio only. Never scans or
/// renames old files; never overwrites a collision; no model request is needed.
enum VoiceFileNaming {
    static func clean(_ raw:String,max:Int,fallback:String)->String {
        let lower=raw.lowercased()
        if ["password","api key","apikey","bearer ","access token","密码","密钥","验证码","私钥"].contains(where:{lower.contains($0)}) {return "私密内容"}
        let bad=CharacterSet.controlCharacters.union(CharacterSet(charactersIn:"/\\:*?\"<>|.-_#`[]{}"))
        let filtered=raw.unicodeScalars.filter{!bad.contains($0)}
        let value=String(String.UnicodeScalarView(filtered)).split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
        let cleaned=String(value.prefix(max)).trimmingCharacters(in:.whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback:cleaned
    }
    static func summary(_ text:String)->String {
        let text=text.trimmingCharacters(in:.whitespacesAndNewlines)
        let first=text.split(whereSeparator:{"。！？!?\n".contains($0)}).first.map(String.init) ?? text
        return clean(first,max:10,fallback:"语音回复")
    }
    static func stem(voice:String,text:String,at date:Date)->String {
        let df=DateFormatter();df.locale=Locale(identifier:"en_US_POSIX");df.calendar=Calendar(identifier:.gregorian);df.timeZone = .current;df.dateFormat="yyyyMMdd-HHmmssSSS"
        return clean(voice,max:24,fallback:"声库")+"-"+summary(text)+"-"+df.string(from:date)
    }
    static func publish(_ source:URL,voice:String,text:String,at date:Date=Date(),directory:URL=VoiceLibraryIndex.root)throws->URL {
        guard VoiceLibraryIndex.allowedFile(source,in:directory) else{throw CocoaError(.fileReadInvalidFileName)}
        let base=stem(voice:voice,text:text,at:date)
        for n in 0..<1000 {
            let dest=directory.appendingPathComponent(base+(n==0 ? "":"-"+String(n+1))+".wav")
            if source.standardizedFileURL==dest.standardizedFileURL{return source}
            if FileManager.default.fileExists(atPath:dest.path){continue}
            do {try FileManager.default.moveItem(at:source,to:dest);return dest}
            catch {if FileManager.default.fileExists(atPath:dest.path) && FileManager.default.fileExists(atPath:source.path){continue};throw error}
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

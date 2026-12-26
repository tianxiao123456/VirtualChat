import Foundation
@main struct Smoke {
    @MainActor static func main() async throws {
        let base=CommandLine.arguments[1]
        let original=ChatMessage(role:"assistant",content:"fixture original reply",attachments:[])
        let quote=ChatReplyReference.make(original)!
        let turn=ChatMessage(role:"user",content:"fixture follow-up",replyTo:quote)
        precondition(quote.targetID==original.id && turn.requestText.contains("fixture original reply") && turn.requestText.hasSuffix("fixture follow-up"))
        let encoded=try JSONEncoder().encode(turn),decoded=try JSONDecoder().decode(ChatMessage.self,from:encoded)
        precondition(decoded==turn)
        let old=Data("{\"id\":\"\(UUID())\",\"role\":\"user\",\"content\":\"old archive\"}".utf8)
        let oldDecoded=try JSONDecoder().decode(ChatMessage.self,from:old);precondition(oldDecoded.replyTo==nil)
        let long=ChatReplyReference.make(ChatMessage(role:"assistant",content:String(repeating:"中",count:4000)))!
        precondition(long.valid && long.truncated && long.excerpt.utf8.count<=8000)
        precondition(ChatReplyReference.make(ChatMessage(role:"system",content:"hidden"))==nil)
        let measured=ContextPreviewSnapshot.make(messages:[turn]);precondition(measured.total==ContextTextMeasure(turn.requestText))
        print("PASS quote payload, backward-compatible archive, bounded reference and context count")
        var acceptedAt:Date?;let start=Date()
        let result=try await ChatAPI.reply(settings:.init(baseURL:base+"/success",model:"fixture"),apiKey:"",messages:[turn],persona:"fixture",onAccepted:{acceptedAt=Date()})
        precondition(result=="fixture response" && acceptedAt != nil && Date().timeIntervalSince(acceptedAt!)>0.2 && Date().timeIntervalSince(start)>0.5)
        print("receipt-to-completion seconds",Date().timeIntervalSince(acceptedAt!))
        print("PASS accepted HTTP response before delayed reply body")
        acceptedAt=nil
        do {_=try await ChatAPI.reply(settings:.init(baseURL:base+"/fail",model:"fixture"),apiKey:"",messages:[turn],persona:"fixture",onAccepted:{acceptedAt=Date()});fatalError("401 accepted")}
        catch {precondition(acceptedAt==nil)}
        do {_=try await ChatAPI.reply(settings:.init(baseURL:base+"/redirect",model:"fixture"),apiKey:"",messages:[turn],persona:"fixture",onAccepted:{acceptedAt=Date()});fatalError("redirect accepted")}
        catch {precondition(acceptedAt==nil)}
        print("PASS auth failure and redirect never mark read")
    }
}

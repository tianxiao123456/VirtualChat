import Foundation
@main struct Smoke {
    static func main() throws {
        let transcript=PublicSessionTranscript([.init(role:"system",content:"HIDDEN"),.init(role:"user",content:"你好",attachments:[.init(displayName:"/SECRET/a.txt",kind:.text,mimeType:"text/plain",text:"PRIVATE",imageData:nil)]),.init(role:"tool",content:"INTERNAL"),.init(role:"assistant",content:"收到")],title:"测试")
        precondition(transcript.characterCount==4 && transcript.messages.count==2 && transcript.latestReply=="收到")
        for md in [true,false] { let s=String(decoding:try transcript.encoded(markdown:md),as:UTF8.self); precondition(s.contains("a.txt") && !["HIDDEN","SECRET","PRIVATE","INTERNAL"].contains(where:s.contains)) }
        let source=[ChatMessage(role:"system",content:"hidden"),.init(role:"assistant",content:"旧回复"),.init(role:"user",content:"你好👩🏽‍💻"),.init(role:"assistant",content:"  "),.init(role:"tool",content:"hidden")]
        let projected=PublicSessionTranscript(source,title:"test"), summary=PublicSessionTranscript.summary(source)
        precondition(summary.messageCount==projected.messages.count && summary.characterCount==projected.characterCount && summary.latestReply==projected.latestReply)
        precondition(SessionTemplates.items(.work).count==6 && SessionTemplates.items(.chat).count==3)
        print("PASS: transcript projection, metadata, Unicode counts, copy target, 9 templates")
    }
}

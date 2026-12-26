import Foundation
struct ChatAttachment { let displayName:String; let text:String }
struct ChatMessage { let role:String; let content:String; var attachments:[ChatAttachment]=[] }
@main struct Smoke {
    static func main() throws {
        let transcript=PublicSessionTranscript([.init(role:"system",content:"HIDDEN"),.init(role:"user",content:"你好",attachments:[.init(displayName:"/SECRET/a.txt",text:"PRIVATE")]),.init(role:"tool",content:"INTERNAL"),.init(role:"assistant",content:"收到")],title:"测试")
        precondition(transcript.characterCount==4 && transcript.messages.count==2 && transcript.latestReply=="收到")
        for md in [true,false] { let s=String(decoding:try transcript.encoded(markdown:md),as:UTF8.self); precondition(s.contains("a.txt") && !["HIDDEN","SECRET","PRIVATE","INTERNAL"].contains(where:s.contains)) }
        precondition(SessionTemplates.items(.work).count==6 && SessionTemplates.items(.chat).count==3)
        print("PASS: transcript projection, metadata, Unicode counts, copy target, 9 templates")
    }
}

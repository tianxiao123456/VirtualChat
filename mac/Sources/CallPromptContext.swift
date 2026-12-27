import Foundation

/// Short calls retain all original history. For unusually long older assistant
/// turns, compress the outgoing prefix only, never the local conversation;
/// preserve all user words and recent messages exactly. No extra API requests.
enum CallPromptContext{
    static func forRequest(_ history:[ChatMessage])->[ChatMessage]{
        let total=history.reduce(0){$0+$1.content.count}
        guard history.count>10,total>3600 else{return history}
        let recentStart=history.count-10
        return history.enumerated().map{index,message in
            guard index<recentStart,message.role=="assistant",message.content.count>180 else{return message}
            let text=message.content
            let first=String(text.prefix(110)),last=String(text.suffix(60))
            return ChatMessage(role:"assistant",content:first+"…（较早回复节选）…"+last)
        }
    }
}

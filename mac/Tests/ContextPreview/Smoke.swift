import Foundation

@main struct ContextPreviewSmoke {
    static func main(){
        func expect(_ title:String,_ condition:Bool){
            precondition(condition,title);print("PASS "+title)
        }
        expect("empty ring",ContextRingScale.fraction(tokens:0,reference:32_768)==0)
        expect("half ring",ContextRingScale.fraction(tokens:16_384,reference:32_768)==0.5)
        expect("full ring clamps",ContextRingScale.fraction(tokens:100_000,reference:32_768)==1)
        expect("negative token count clamps",ContextRingScale.fraction(tokens:-1,reference:32_768)==0)
        expect("invalid scale uses safe default",ContextRingScale.normalized(0)==32_768 && ContextRingScale.fraction(tokens:16_384,reference:0)==0.5)
        let english=ContextTextMeasure("12345678")
        expect("eight ASCII characters and bytes, estimated two tokens",english.characters==8 && english.utf8Bytes==8 && english.estimatedTokens==2)
        let chinese=ContextTextMeasure("你好世界")
        expect("Chinese graphemes differ from UTF-8 bytes",chinese.characters==4 && chinese.utf8Bytes==12 && chinese.estimatedTokens==4)
        let japanese=ContextTextMeasure("こんにちは")
        expect("Japanese grapheme and UTF-8 accounting",japanese.characters==5 && japanese.utf8Bytes==15 && japanese.estimatedTokens==5)
        let emoji=ContextTextMeasure("👨‍👩‍👧‍👦")
        expect("combined grapheme and UTF-8 counted separately",emoji.characters==1 && emoji.utf8Bytes>20 && emoji.estimatedTokens>1)
        let empty=ContextTextMeasure("")
        expect("empty text is zero",empty == .zero && empty.estimatedTokens==0)
        let attachment=ChatAttachment(displayName:"secret-filename.txt",kind:.text,mimeType:"text/plain",text:"private-attachment-value")
        let image=ChatAttachment(displayName:"secret-image.jpg",kind:.image,mimeType:"image/jpeg",imageData:Data([0xff,0xd8,0xff,0x11]))
        let visible=ChatMessage(role:"user",content:"fake-key-sk-private-test",attachments:[attachment,image])
        let assistant=ChatMessage(role:"assistant",content:"visible-result")
        let tool=ChatMessage(role:"user",content:"secret-tool-context-12345")
        let ignored=ChatMessage(role:"system",content:"ignored-hidden-system")
        let blank=ChatMessage(role:"user",content:"   ")
        let prompt=ContextTextMeasure("private-work-persona")
        let memory=ContextTextMeasure("private-conversation-memory")
        let longMemory=ContextTextMeasure("private-long-memory")
        let snapshot=ContextPreviewSnapshot.make(messages:[ignored,blank,visible,assistant,tool],
            visibleIDs:Set([visible.id,assistant.id]),applicationPrompt:prompt,conversationMemory:memory,longTermMemory:longMemory)
        expect("eligible message filter and visible IDs",snapshot.visibleMessageCount==2 && snapshot.toolMessageCount==1)
        expect("dialogue counts match raw text only",snapshot.dialogue==ContextTextMeasure(visible.content)+ContextTextMeasure(assistant.content))
        expect("tool traffic counted, not exposed",snapshot.tools==ContextTextMeasure(tool.content) && snapshot.visibleRows.count==2)
        expect("text attachment and image bytes separated",snapshot.attachmentText==ContextTextMeasure(attachment.text!) && snapshot.imageBytes==4 && snapshot.attachmentCount==2 && snapshot.imageCount==1)
        expect("memory and prompt measures included exactly once",snapshot.total==snapshot.dialogue+snapshot.tools+snapshot.attachmentText+prompt+memory+longMemory)
        let dump=String(reflecting:snapshot)
        expect("no hidden or visible raw text, keys, attachment content or names retained",[
            visible.content,assistant.content,tool.content,attachment.displayName,attachment.text!,image.displayName,ignored.content,
            "private-work-persona","private-conversation-memory","private-long-memory"
        ].allSatisfy{!dump.contains($0)})
        let many=(0..<151).map{_ in ChatMessage(role:"user",content:"abc")}
        let bounded=ContextPreviewSnapshot.make(messages:many)
        expect("preview rows truncated without changing totals",bounded.visibleMessageCount==151 && bounded.visibleRows.count==100 && bounded.omittedRows==51 && bounded.total.characters==453 && bounded.visibleRows.first?.id==many[51].id)
        expect("unknown application prompt is not assumed zero availability",bounded.applicationPrompt==nil)
        let onlyAttach=ChatMessage(role:"user",content:"",attachments:[attachment])
        let onlyAttachmentSnapshot=ContextPreviewSnapshot.make(messages:[onlyAttach])
        expect("attachment-only turn still counted",onlyAttachmentSnapshot.visibleMessageCount==1 && onlyAttachmentSnapshot.dialogue == .zero)
    }
}

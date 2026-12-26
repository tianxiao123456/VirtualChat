import Foundation
@main struct Smoke{
static func main(){
let a=VoiceSearchLink(title:"author RVC",url:"https://huggingface.co/author/voice/resolve/main/voice.pth")
let b=VoiceSearchLink(title:"author page",url:"https://github.com/author/voice")
let c=VoiceSearchLink(title:"package",url:"https://github.com/author/voice/releases/download/v1/package.zip")
let bad=VoiceSearchLink(title:"invalid",url:"https://127.0.0.1/model.pth")
precondition(VoiceDiscoveryRules.direct(a) && VoiceDiscoveryRules.direct(c) && !VoiceDiscoveryRules.direct(b) && !VoiceDiscoveryRules.direct(bad))
precondition(VoiceDiscoveryRules.publicURL("https://example.org/page?access_token=do-not-send")==nil)
precondition(VoiceDiscoveryRules.publicURL("https://user:password@example.com/file")==nil)
precondition(VoiceDiscoveryRules.publicURL("file:///tmp/voice.pth")==nil)
precondition(VoiceDiscoveryRules.unique([a,b,a,bad])==[a,b])
precondition(VoiceDiscoveryRules.ranked("{\"ids\":[1,0,0,999,-1]}",items:[a,b,c])==[b,a])
precondition(VoiceDiscoveryRules.ranked("{\"url\":\"https://invented.invalid\"}",items:[a,b,c]).isEmpty)
let query=VoiceDiscoveryRules.browserURL("VirtualChat 伙伴")!.absoluteString
precondition(query.contains("GPT-SoVITS") && query.contains("RVC"))
let source=VoiceSearchLink(title:"fixture RVC",url:"https://huggingface.co/author/voice")
let sha=String(repeating:"a",count:40)
precondition(VoiceHubDiscovery.directLink(source:source,metadata:["sha":sha,"siblings":[["rfilename":"model.pth"]]])?.url=="https://huggingface.co/author/voice/resolve/"+sha+"/model.pth")
precondition(VoiceHubDiscovery.directLink(source:source,metadata:["sha":sha,"gated":"manual","siblings":[["rfilename":"model.pth"]]])==nil)
precondition(VoiceHubDiscovery.directLink(source:source,metadata:["sha":sha,"siblings":[["rfilename":"../escape.pth"]]])==nil)
precondition(VoiceHubDiscovery.modelLinks([["id":"fixture/RVC"],["id":"fixture/rvc-gated","gated":"auto"],["id":"fixture/not-model"]]).count==1)
print("PASS: verified Hub commit URLs and gated sources")
print("PASS: real candidate IDs only; duplicate removal; public HTTPS; direct host checks; voice-search query")
}
}

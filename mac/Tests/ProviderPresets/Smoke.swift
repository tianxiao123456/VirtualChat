import Foundation
@main struct Smoke{
    static func main()throws{
        let presets=APIProviderPreset.choices
        precondition(Set(presets.map(\.id)).count==presets.count)
        for p in presets {
            let endpoint=try ChatAPI.endpoint(p.baseURL)
            let catalog=try APIExtras.modelsEndpoint(p.baseURL)
            precondition(endpoint.host==catalog.host && catalog.path.hasSuffix("/models"))
            precondition(p.documentation.scheme=="https")
        }
        let required:[String:String]=[
            "zai":"https://api.z.ai/api/paas/v4/chat/completions",
            "anthropic":"https://api.anthropic.com/v1/messages",
            "anthropic-compatible":"https://api.anthropic.com/v1/chat/completions",
            "qwen-cn":"https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
            "minimax":"https://api.minimax.io/v1/chat/completions",
            "tencent-cn":"https://tokenhub.tencentmaas.com/v1/chat/completions",
            "google":"https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"]
        for (id,path) in required{
            let p=presets.first{$0.id==id}!
            let actual=try ChatAPI.endpoint(p.baseURL).absoluteString
            precondition(actual==path)
        }
        let native=try ChatAPI.endpoint("https://api.anthropic.com/v1/")
        precondition(ChatAPI.isNativeAnthropic(native))
        precondition(try! APIExtras.modelsEndpoint("https://api.anthropic.com/v1").absoluteString=="https://api.anthropic.com/v1/models")
        let fake=try ChatAPI.endpoint("https://api.anthropic.com.example.org/v1")
        precondition(!ChatAPI.isNativeAnthropic(fake) && fake.path=="/v1/chat/completions")
        precondition(APIExtras.credentialDestinationChanged(from:"https://api.anthropic.com/v1",to:"https://api.anthropic.com/v1/chat/completions"))
        let history:[[String:Any]]=[
            ["role":"system","content":"模拟人设"],
            ["role":"system","content":"用户允许的虚构记忆"],
            ["role":"assistant","content":"先前回复"],
            ["role":"user","content":[["type":"text","text":"看图"],["type":"image_url","image_url":["url":"data:image/jpeg;base64,/9j/"]]]]
        ]
        let body=try ChatAPI.anthropicBody(model:"claude-test",history:history,reasoningEffort:"low")
        precondition(body["system"] as? String=="模拟人设\n\n用户允许的虚构记忆")
        precondition(body["max_tokens"] as? Int==4096 && body["stream"] as? Bool==false)
        precondition((body["output_config"] as? [String:String])?["effort"]=="low")
        let messages=body["messages"] as! [[String:Any]]
        precondition(messages.count==2 && messages[0]["role"] as? String=="assistant")
        let parts=messages[1]["content"] as! [[String:Any]]
        let source=parts[1]["source"] as! [String:String]
        precondition(parts[1]["type"] as? String=="image" && source["media_type"]=="image/jpeg" && source["data"]=="/9j/")
        let raw=try JSONSerialization.data(withJSONObject:["content":[["type":"thinking","thinking":"不公开的合成测试段"],["type":"text","text":"测试回复"]]])
        let text=try ChatAPI.anthropicText(raw)
        precondition(text=="测试回复")
        print("PASS: \(presets.count) distinct verified presets, exact six-provider routing, Claude native/compat separation, native system/attachment/effort conversion, text-only parsing")
    }
}

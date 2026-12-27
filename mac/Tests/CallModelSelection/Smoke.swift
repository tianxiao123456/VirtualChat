import Foundation
@main struct Smoke {
    static func main() throws {
        var total=0
        func check(_ name:String,_ passed:Bool){precondition(passed,name);total+=1;print("PASS",name)}
        let z="https://open.bigmodel.cn/api/paas/v4",g="https://generativelanguage.googleapis.com/v1beta/openai"
        let models=["glm-5.3","glm-5.3-flash","glm-4.7-flash","fake-flash-image","glm-5.3-flash","  new-model  "]
        let data=try JSONEncoder().encode(CallModelPolicy.Catalog(base:z,models:models))
        let actual=CallModelPolicy.Catalog.read(data,base:z)
        check("valid catalog deduplicated",actual.count==5 && actual.contains("new-model"))
        check("endpoint isolation",CallModelPolicy.Catalog.read(data,base:g).isEmpty)
        check("prefer detected normal Flash",CallModelPolicy.automatic(current:"glm-5.3",models:actual)=="glm-5.3-flash")
        check("retain existing listed text Flash",CallModelPolicy.automatic(current:"glm-4.7-flash",models:actual)=="glm-4.7-flash")
        check("never invent Flash",CallModelPolicy.automatic(current:"qwen-plus",models:["fake-flash-tts","fake-flash-image","fake-flash-asr"])=="qwen-plus")
        check("preview is last choice, not permanently excluded",CallModelPolicy.automatic(current:"gemini-pro",models:["gemini-pro","gemini-3-flash-preview"])=="gemini-3-flash-preview")
        check("stable preferred over preview",CallModelPolicy.automatic(current:"gemini-pro",models:["gemini-3-flash-preview","gemini-2.5-flash"])=="gemini-2.5-flash")
        check("eligible detected FlashX; legal variant excluded",CallModelPolicy.automatic(current:"glm-5.3",models:["glm-5.3-flashx-legal","glm-5.3-flashx"])=="glm-5.3-flashx")
        check("do not silently upgrade current detected regular Flash to FlashX",CallModelPolicy.automatic(current:"glm-5.3-flash",models:["glm-5.3-flashx","glm-5.3-flash"])=="glm-5.3-flash")
        check("strip control characters",!CallModelPolicy.clean(["bad\u{0}model"]).contains("bad\u{0}model"))
        let scope=CallModelPolicy.scope(z,account:"profile:alpha"),scope2=CallModelPolicy.scope(z,account:"profile:beta")
        let pin1=CallModelPolicy.Pin.updated(Data(),scope:scope,model:"manual-1")!
        let pin2=CallModelPolicy.Pin.updated(pin1,scope:scope2,model:"manual-2")!
        check("manual user choice persists",CallModelPolicy.Pin.read(pin2,scope:scope)=="manual-1")
        check("no cross-account selection",CallModelPolicy.Pin.read(pin1,scope:scope2)==nil)
        let clear=CallModelPolicy.Pin.updated(pin2,scope:scope2,model:nil)!
        check("restore auto does not clear other accounts",CallModelPolicy.Pin.read(clear,scope:scope2)==nil && CallModelPolicy.Pin.read(clear,scope:scope)=="manual-1")
        check("reject invalid pin/endpoint",CallModelPolicy.Pin.updated(clear,scope:"",model:"x")==nil && CallModelPolicy.Pin.updated(clear,scope:scope,model:"x\u{0}")==nil)
        let pending=CallModelPolicy.Choice(route:"current",scope:scope,model:"user-chosen",effective:"user-chosen",provider:"Test")
        check("pending choice/cancel do not commit",CallModelPolicy.Pin.read(clear,scope:scope)=="manual-1")
        check("cannot confirm while active",pending.confirmed(pins:clear,active:true,liveScope:scope,liveAuto:"glm")==nil)
        check("cannot confirm after destination changes",pending.confirmed(pins:clear,active:false,liveScope:scope2,liveAuto:"glm")==nil)
        let accepted=pending.confirmed(pins:clear,active:false,liveScope:scope,liveAuto:"glm")!
        check("confirmed manual choice takes effect",CallModelPolicy.Pin.read(accepted,scope:scope)=="user-chosen")
        let restore=CallModelPolicy.Choice(route:"current",scope:scope,model:nil,effective:"glm-fast",provider:"Test")
        check("stale automatic selection cannot commit",restore.confirmed(pins:accepted,active:false,liveScope:scope,liveAuto:"changed")==nil)
        let restored=restore.confirmed(pins:accepted,active:false,liveScope:scope,liveAuto:"glm-fast")!
        check("confirmed automatic selection clears this pin",CallModelPolicy.Pin.read(restored,scope:scope)==nil)
        let zu=try ChatAPI.endpoint(z),gu=try ChatAPI.endpoint(g)
        func opt(_ u:URL,_ m:String)->[String:Any]?{CallStreamingAPI.flashOptions(url:u,model:m)}
        check("GLM 5.3 lowest effort",opt(zu,"glm-5.3-flash")?["reasoning_effort"] as? String=="low")
        check("GLM 4.7 disables thinking",(opt(zu,"glm-4.7-flash")?["thinking"] as? [String:String])?["type"]=="disabled")
        check("Gemini 2.5 disables thinking",opt(gu,"gemini-2.5-flash")?["reasoning_effort"] as? String=="none")
        check("Gemini 3 minimal",opt(gu,"gemini-3-flash-preview")?["reasoning_effort"] as? String=="minimal")
        check("unknown host has no auto options",opt(URL(string:"https://example.invalid/v1")!,"glm-5.3-flash")==nil)
        check("unknown official model no auto options",opt(zu,"unrecognized-flash")==nil)
        // Exercise the real request-body builder for both automatic and manual
        // paths. View wiring assertions in run.py verify when low vs nil is chosen.
        let unknown=URL(string:"https://example.invalid/v1")!
        check("wire: unknown automatic has no reasoning/thinking fields",CallStreamingAPI.reasoningOptions(url:unknown,model:"any-flash",effort:nil).isEmpty)
        check("wire: explicit low remains supported on custom provider",CallStreamingAPI.reasoningOptions(url:unknown,model:"any-flash",effort:"low")["reasoning_effort"] as? String=="low")
        check("wire: official GLM 5.3 auto -> lowest, not disabled",CallStreamingAPI.reasoningOptions(url:zu,model:"glm-5.3-flash",effort:"low")["reasoning_effort"] as? String=="low")
        let four=CallStreamingAPI.reasoningOptions(url:zu,model:"glm-4.7-flash",effort:"low")
        check("wire: GLM 4.7 disabled without conflicting reasoning_effort",four["reasoning_effort"]==nil && (four["thinking"] as? [String:String])?["type"]=="disabled")
        check("wire: model names cannot spoof trusted endpoint",CallStreamingAPI.flashOptions(url:URL(string:"https://open.bigmodel.cn.example.invalid/api")!,model:"glm-5.3-flash")==nil)
        print("PASS \(total) offline checks")
    }
}

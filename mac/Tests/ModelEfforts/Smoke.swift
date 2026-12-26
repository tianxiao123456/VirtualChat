import Foundation

@main struct EffortSmoke {
    @MainActor static func main() throws {
        let suite="virtualchat.model-effort-test."+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        defer{defaults.removePersistentDomain(forName:suite)}
        func expect(_ title:String,_ condition:Bool){precondition(condition,title);print("PASS "+title)}
        func reject(_ title:String,_ f:()throws->Void){do{try f();preconditionFailure(title)}catch{print("PASS "+title)}}
        let a="https://example.com/one/v1",b="https://example.com/two/v1",model="m1",m2="m2"
        expect("unseen default model has no saved value",DefaultModelEfforts.effort(baseURL:a,model:model,defaults:defaults)==nil)
        expect("save independent default model 1",DefaultModelEfforts.save("high",baseURL:a,model:model,defaults:defaults))
        expect("save independent default model 2",DefaultModelEfforts.save("low",baseURL:a,model:m2,defaults:defaults))
        expect("save separate endpoint",DefaultModelEfforts.save("medium",baseURL:b,model:model,defaults:defaults))
        expect("defaults isolate by exact canonical endpoint and model",
            DefaultModelEfforts.effort(baseURL:a+"/chat/completions",model:model,defaults:defaults)=="high" &&
            DefaultModelEfforts.effort(baseURL:a,model:m2,defaults:defaults)=="low" &&
            DefaultModelEfforts.effort(baseURL:b,model:model,defaults:defaults)=="medium")
        expect("auto is explicit persisted preference",DefaultModelEfforts.save("auto",baseURL:a,model:m2,defaults:defaults) &&
            DefaultModelEfforts.effort(baseURL:a,model:m2,defaults:defaults)=="auto")
        expect("invalid effort and URL rejected",!DefaultModelEfforts.save("invalid",baseURL:a,model:model,defaults:defaults) &&
            !DefaultModelEfforts.save("high",baseURL:"https://user:password@example.com",model:model,defaults:defaults))
        var reads=0,writes=0
        let secrets=ProfileSecrets(read:{_ in reads+=1;return "synthetic"},write:{_,_ in writes+=1},remove:{_ in})
        let store=SavedAPIProfiles(defaults:defaults,secrets:secrets)
        let p1=try store.add(name:"account A",baseURL:a,models:[.init(model:model,effort:"auto"),.init(model:m2,effort:"low")],key:"synthetic-a")
        let p2=try store.add(name:"account B",baseURL:a,models:[.init(model:model,effort:"medium")],key:"synthetic-b")
        let id1=p1.id.uuidString,id2=p2.id.uuidString
        try store.setEffort("high",profileID:id1,modelID:model)
        expect("profile model persisted, same profile other model and same endpoint other account untouched",
            store.profile(id1)?.models.first{$0.model==model}?.effort=="high" &&
            store.profile(id1)?.models.first{$0.model==m2}?.effort=="low" &&
            store.profile(id2)?.models.first{$0.model==model}?.effort=="medium")
        expect("model change never reads or updates credentials",reads==0 && writes==2)
        let fallback=APISettings(baseURL:a,model:model)
        let chosen=try store.resolve(selection:id1,fallback:fallback,modelOverride:model,effort:"low")
        expect("stale mode binding cannot override saved profile model effort",chosen.reasoningEffort=="high")
        try store.setEffort("auto",profileID:id1,modelID:model)
        let auto=try store.resolve(selection:id1,fallback:fallback,modelOverride:model,effort:"high")
        expect("profile explicit auto omits reasoning parameter",auto.reasoningEffort==nil)
        let defAuto=try store.resolve(selection:"",fallback:fallback,modelOverride:m2,effort:"high")
        expect("default explicit auto omits reasoning parameter even with stale mode binding",defAuto.reasoningEffort==nil)
        let defHigh=try store.resolve(selection:"",fallback:fallback,modelOverride:model,effort:"low")
        expect("default stored high authoritative across modes",defHigh.reasoningEffort=="high")
        let reopened=SavedAPIProfiles(defaults:UserDefaults(suiteName:suite)!,secrets:secrets)
        expect("profile effort survives reload",reopened.profile(id1)?.models.first{$0.model==model}?.effort=="auto")
        expect("default effort survives reload",DefaultModelEfforts.effort(baseURL:a,model:model,defaults:UserDefaults(suiteName:suite)!)=="high")
        reject("removed/unknown model effort fails"){try store.setEffort("low",profileID:id1,modelID:"unknown")}
        reject("invalid profile effort fails"){try store.setEffort("invalid",profileID:id1,modelID:model)}
        DefaultModelEfforts.rotateCredentialScope(baseURL:a,defaults:defaults)
        expect("credential replacement resets only its canonical default endpoint",
            DefaultModelEfforts.effort(baseURL:a,model:model,defaults:defaults)==nil &&
            DefaultModelEfforts.effort(baseURL:a,model:m2,defaults:defaults)==nil &&
            DefaultModelEfforts.effort(baseURL:b,model:model,defaults:defaults)=="medium")
        expect("default key scope reset leaves named profile preferences untouched",store.profile(id2)?.models.first?.effort=="medium")
        let fresh=try store.resolve(selection:"",fallback:fallback,modelOverride:"not-seen",effort:"auto")
        expect("new model resolves automatic effort without carrying old effort",fresh.reasoningEffort==nil)
    }
}

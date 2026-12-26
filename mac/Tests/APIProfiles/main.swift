import Foundation

final class FakeSecrets {
    var values:[String:String]=[:]
    func read(_ account:String) throws -> String {
        guard let k=values[account]else{throw TestFailure.missing};return k
    }
    func write(_ account:String,_ k:String){values[account]=k}
    func remove(_ account:String){values[account]=nil}
}
enum TestFailure: Error {case missing}
@MainActor func run() throws {
    let suite="virtualchat-profile-test-"+UUID().uuidString
    let defaults=UserDefaults(suiteName:suite)!
    defer{defaults.removePersistentDomain(forName:suite)}
    let fake=FakeSecrets()
    let secrets=ProfileSecrets(read:fake.read,write:fake.write,remove:fake.remove)
    let store=SavedAPIProfiles(defaults:defaults,secrets:secrets)
    func expect(_ name:String,_ passed:Bool) {
        precondition(passed,name);print("PASS "+name)
    }
    func rejects(_ name:String,_ fn:()throws->Void) {
        do{try fn();preconditionFailure("Unexpected success: "+name)}catch{print("PASS "+name)}
    }
    let a=try store.add(name:"A",baseURL:"https://example.com/one/v1",models:[.init(model:"m1"),.init(model:"m2",effort:"high")],key:"fake-a")
    let b=try store.add(name:"B",baseURL:"https://example.com/two/v1",models:[.init(model:"m1")],key:"fake-b")
    let c=try store.add(name:"C",baseURL:a.baseURL,models:[.init(model:"m1")],key:"fake-c")
    let aid=a.id.uuidString,bid=b.id.uuidString,cid=c.id.uuidString
    expect("three profiles and multiple model favorites",store.profiles.count==3 && store.profile(aid)?.models.count==2)
    let ka=try store.key(for:aid,expectedBase:a.baseURL),kb=try store.key(for:bid,expectedBase:b.baseURL),kc=try store.key(for:cid,expectedBase:c.baseURL)
    expect("keys isolated by path and UUID",ka=="fake-a" && kb=="fake-b" && kc=="fake-c")
    rejects("reject wrong endpoint") {_=try store.key(for:aid,expectedBase:b.baseURL)}
    rejects("reject unknown profile") {_=try store.key(for:UUID().uuidString,expectedBase:a.baseURL)}
    let defaultSettings=APISettings(baseURL:"https://example.net/v1",model:"fallback")
    let chosen=try store.resolve(selection:aid,fallback:defaultSettings,modelOverride:"m2",effort:"high")
    expect("saved model and effort resolved",chosen.baseURL==a.baseURL && chosen.model=="m2" && chosen.reasoningEffort=="high")
    let first=try store.resolve(selection:bid,fallback:defaultSettings,modelOverride:"",effort:"auto")
    expect("first model and omit auto",first.model=="m1" && first.reasoningEffort==nil)
    let fallback=try store.resolve(selection:"",fallback:defaultSettings,modelOverride:"custom",effort:"low")
    expect("legacy default unchanged",fallback.baseURL==defaultSettings.baseURL && fallback.model=="custom" && fallback.reasoningEffort=="low")
    rejects("removed/unlisted model fails") {_=try store.resolve(selection:aid,fallback:defaultSettings,modelOverride:"bad",effort:"auto")}
    rejects("invalid effort fails") {_=try store.resolve(selection:aid,fallback:defaultSettings,modelOverride:"m1",effort:"bad")}
    rejects("duplicate model rejected") {_=try store.add(name:"D",baseURL:a.baseURL,models:[.init(model:"same"),.init(model:"same")],key:"fake-d")}
    rejects("unsafe endpoint rejected") {_=try store.add(name:"E",baseURL:"https://user:pass@example.net/v1",models:[.init(model:"ok")],key:"fake-e")}
    let reload=SavedAPIProfiles(defaults:defaults,secrets:secrets)
    expect("persisted metadata reloads",reload.profiles==store.profiles)
    let encoded=String(data:defaults.data(forKey:"savedAPIProfiles.v1")!,encoding:.utf8)!
    expect("no keys in preferences",!encoded.contains("fake-a") && !encoded.contains("fake-b") && !encoded.contains("fake-c"))
    try store.update(aid,name:"Renamed",models:[.init(model:"m2",effort:"low")])
    let unchanged=try store.key(for:aid,expectedBase:a.baseURL)
    expect("metadata update retains key and endpoint",unchanged=="fake-a" && store.profile(aid)?.baseURL==a.baseURL)
    try store.update(aid,name:"Renamed",models:[.init(model:"m2")],replacementKey:"new-a")
    let updated=try store.key(for:aid,expectedBase:a.baseURL)
    expect("explicit key replacement",updated=="new-a")
    try store.delete(aid)
    rejects("deleted profile never falls back") {_=try store.resolve(selection:aid,fallback:defaultSettings,modelOverride:"m2",effort:"auto")}
    rejects("deleted profile key fails") {_=try store.key(for:aid,expectedBase:a.baseURL)}
    expect("only deleted key removed",fake.values.count==2)
}
@main struct APIProfileTests { @MainActor static func main() throws { try run() } }

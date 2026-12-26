import Foundation
final class FakeSecrets: WorkPluginSecrets {
    var values:[UUID:String] = [:]
    func set(_ secret:String,id:UUID)throws {values[id] = secret}
    func get(_ id:UUID)throws->String {values[id] ?? ""}
}
@main struct Smoke {
    @MainActor static func main() async throws {
        let vault = FakeSecrets(), url = URL(fileURLWithPath:CommandLine.arguments[2]), addr = CommandLine.arguments[1]
        let defaults=UserDefaults(suiteName:"VirtualChatPluginTest-"+UUID().uuidString)!
        let s = WorkPluginStore(directory:url,vault:vault,preferences:defaults)
        try s.put(id:nil,name:"Fixture",category:"自定义",endpoint:addr,token:"fixture-only")
        let id = s.configs[0].id, file = url.appendingPathComponent("plugins.json")
        precondition(!s.configs[0].enabled && s.catalogForModel()=="[]")
        try await s.refresh(id)
        precondition(s.configs[0].catalog.count == 2 && s.configs[0].allowed.isEmpty)
        try s.enable(id,true); try s.allow(id,"first",true)
        let p = try s.prepare(pluginID:id.uuidString,tool:"first",argumentsJSON:"{}")
        precondition(p.summary.contains(addr) && !p.summary.contains("fixture-only"))
        let result = try await s.execute(p); precondition(result.contains("first"))
        do {_ = try await s.execute(p);fatalError("proposal reused")} catch {}
        do {_ = try s.prepare(pluginID:id.uuidString,tool:"second",argumentsJSON:"{}");fatalError("unexpected approval")} catch {}
        let pending = try s.prepare(pluginID:id.uuidString,tool:"first",argumentsJSON:"{}")
        s.setFeatureEnabled(false);precondition(s.catalogForModel()=="[]")
        do{_=try await s.execute(pending);fatalError("disabled proposal accepted")}catch{}
        do{_=try s.prepare(pluginID:id.uuidString,tool:"first",argumentsJSON:"{}");fatalError("disabled plugin prepared")}catch{}
        s.setFeatureEnabled(true);precondition(s.catalogForModel().contains("first"))
        precondition(WorkPluginPreset.all.count==15)
        let gh=WorkPluginPreset.lookup("github")!
        let ghID=try s.addPreset(gh);precondition(s.lookup(ghID)?.enabled==false)
        let duplicate=try s.addPreset(gh);precondition(duplicate==ghID)
        try s.remove(ghID)
        let outlook=WorkPluginPreset.lookup("outlook")!
        let configured=try outlook.resolve("00000000-0000-4000-8000-000000000001")
        precondition(outlook.matches(configured.endpoint))
        let persisted = WorkPluginStore(directory:url,vault:vault); precondition(persisted.lookup(id)?.enabled == true)
        let raw = try String(contentsOf:file,encoding:.utf8); precondition(!raw.contains("fixture-only"))
        let fm = FileManager.default
        for (path,mode) in [(url.path,0o700),(file.path,0o600)] {
            let a = try fm.attributesOfItem(atPath:path); precondition((a[.posixPermissions] as? NSNumber)?.intValue == mode)
        }
        try s.put(id:id,name:"Fixture",category:"自定义",endpoint:addr+"/new",token:nil)
        precondition(s.lookup(id)?.enabled == false && vault.values[id] == "" && s.configs[0].catalog.isEmpty)
        do {_ = try await s.execute(pending);fatalError("stale proposal accepted")} catch {}
        do {try s.put(id:nil,name:"bad",category:"",endpoint:"http://remote.invalid",token:nil);fatalError("insecure endpoint")} catch {}
        try s.remove(id); precondition(s.configs.isEmpty)
        try Data("broken".utf8).write(to:file)
        let corrupt = WorkPluginStore(directory:url,vault:vault); precondition(corrupt.loadError != nil)
        do {try corrupt.put(id:nil,name:"F",category:"",endpoint:addr,token:nil);fatalError("overwrote corrupt config")} catch {}
        print("PASS: discovery, gating, local HTTP call, replay/stale rejection, reset, permissions, persistence, corruption preservation; no live accounts or Keychain.")
    }
}

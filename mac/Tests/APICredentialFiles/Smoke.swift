import Foundation
import Darwin

@main struct CredentialTests {
    @MainActor static func main()throws {
        let fm=FileManager.default
        let resolved=realpath(fm.temporaryDirectory.path,nil)!
        defer{free(resolved)}
        let folder=URL(fileURLWithPath:String(cString:resolved),isDirectory:true).appendingPathComponent("virtualchat-key-test-"+UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? fm.removeItem(at:folder)}
        func path(_ name:String)->URL{folder.appendingPathComponent(name)}
        func expect(_ title:String,_ value:Bool){precondition(value,title);fputs("PASS "+title+"\n",stderr)}
        func reject(_ title:String,_ f:()throws->Void){do{try f();preconditionFailure(title)}catch{fputs("PASS "+title+"\n",stderr)}}
        func mode(_ url:URL)->Int{(try! fm.attributesOfItem(atPath:url.path)[.posixPermissions] as! NSNumber).intValue}
        let root=path("store"),files=APICredentialFiles(root:root)
        let a="https://example.com/a/v1", b="https://example.com/b/v1"
        let missing=try KeyStore.load(baseURL:a,files:files)
        expect("default missing credential is empty",missing=="")
        try KeyStore.save("fake-default-a",baseURL:a,files:files)
        try KeyStore.save("fake-default-b",baseURL:b,files:files)
        let da=try KeyStore.load(baseURL:a,files:files),db=try KeyStore.load(baseURL:b,files:files)
        expect("default credentials exact path isolation",da=="fake-default-a" && db=="fake-default-b")
        let full=try KeyStore.load(baseURL:a+"/chat/completions",files:files)
        expect("canonical Base URL and endpoint equivalence",full==da)
        let id=UUID()
        try CallKeychain.save("fake-call-a",for:id,baseURL:a,files:files)
        try CallKeychain.save("fake-call-b",for:id,baseURL:b,files:files)
        let ca=try CallKeychain.load(id,baseURL:a,files:files),cb=try CallKeychain.load(id,baseURL:b,files:files)
        expect("call credentials distinct from default and different destinations",ca=="fake-call-a" && cb=="fake-call-b")
        reject("missing call credential fails closed"){_=try CallKeychain.load(UUID(),baseURL:a,files:files)}
        try CallKeychain.save("",for:id,baseURL:a,files:files)
        let empty=try CallKeychain.load(id,baseURL:a,files:files)
        expect("explicit call no-auth empty persists",empty=="")
        try CallKeychain.remove(id,baseURL:a,files:files)
        reject("deleted call credential is absent"){_=try CallKeychain.load(id,baseURL:a,files:files)}
        let suite="VirtualChat.credentials.test."+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        defer{defaults.removePersistentDomain(forName:suite)}
        let profiles=SavedAPIProfiles(defaults:defaults,secrets:.fileStorage(files))
        let p=try profiles.add(name:"Profile",baseURL:a,models:[.init(model:"test")],key:"fake-profile-a")
        let pp=try profiles.key(for:p.id.uuidString,expectedBase:a)
        expect("profile isolated from default/call",pp=="fake-profile-a")
        reject("profile rejects changed destination"){_=try profiles.key(for:p.id.uuidString,expectedBase:b)}
        expect("root permission 0700",mode(root)==0o700)
        let all=try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
        expect("credential and lock file permission 0600",!all.isEmpty && all.allSatisfy{mode($0)==0o600})
        let metadata=String(data:defaults.data(forKey:"savedAPIProfiles.v1")!,encoding:.utf8)!
        expect("no secret bytes in preferences",!metadata.contains("fake-profile-a"))
        var oldReads=0
        let imported=try files.migrate(service:"migration",account:"first"){
            oldReads+=1;return "fake-legacy"
        }
        let importedValue=try files.read(service:"migration",account:"first")
        let repeated=try files.migrate(service:"migration",account:"first"){oldReads+=1;return "bad"}
        expect("explicit fake migration runs once and preserves new file",imported && !repeated && oldReads==1 && importedValue=="fake-legacy")
        try files.save("",service:"migration",account:"empty")
        let emptyOverride=try files.migrate(service:"migration",account:"empty"){oldReads+=1;return "bad"}
        expect("explicit empty credential never migrated over",!emptyOverride && oldReads==1)
        let legacySuite="VirtualChat.legacy.test."+UUID().uuidString
        let legacyDefaults=UserDefaults(suiteName:legacySuite)!
        defer{legacyDefaults.removePersistentDomain(forName:legacySuite)}
        let legacyFiles=APICredentialFiles(root:path("legacy-default"))
        legacyDefaults.set(a,forKey:"studio.base")
        KeyStore.recordLegacyDestinationIfNeeded(defaults:legacyDefaults)
        legacyDefaults.set(b,forKey:"studio.base")
        KeyStore.recordLegacyDestinationIfNeeded(defaults:legacyDefaults)
        expect("the original legacy endpoint is immutable",KeyStore.canMigrateLegacy(baseURL:a,defaults:legacyDefaults) && !KeyStore.canMigrateLegacy(baseURL:b,defaults:legacyDefaults))
        reject("default refuses migration into switched endpoint"){
            _=try KeyStore.migrateLegacy(baseURL:b,defaults:legacyDefaults,files:legacyFiles,legacyReader:{oldReads+=1;return "bad"})
        }
        let originalImport=try KeyStore.migrateLegacy(baseURL:a,defaults:legacyDefaults,files:legacyFiles,legacyReader:{oldReads+=1;return "fake-original"})
        let legacyValue=try KeyStore.load(baseURL:a,files:legacyFiles)
        expect("one explicit legacy default migration to recorded endpoint",originalImport && legacyValue=="fake-original" && oldReads==2 && !KeyStore.canMigrateLegacy(baseURL:a,defaults:legacyDefaults))
        let newSuite="VirtualChat.new.test."+UUID().uuidString
        let newDefaults=UserDefaults(suiteName:newSuite)!
        defer{newDefaults.removePersistentDomain(forName:newSuite)}
        KeyStore.recordLegacyDestinationIfNeeded(defaults:newDefaults)
        newDefaults.set(a,forKey:"studio.base")
        KeyStore.recordLegacyDestinationIfNeeded(defaults:newDefaults)
        expect("a fresh setup cannot claim a legacy key later",!KeyStore.canMigrateLegacy(baseURL:a,defaults:newDefaults))
        reject("key control characters rejected"){try KeyStore.save("a\nb",baseURL:a,files:files)}
        reject("invalid destination rejected"){try KeyStore.save("fake",baseURL:"https://u:p@example.com",files:files)}
        let unsafeRoot=path("unsafe")
        try fm.createDirectory(at:unsafeRoot,withIntermediateDirectories:false,attributes:[.posixPermissions:0o755])
        reject("unsafe root mode refused"){_=try APICredentialFiles(root:unsafeRoot).read(service:"a",account:"b")}
        let linkRoot=path("symlink")
        try fm.createSymbolicLink(at:linkRoot,withDestinationURL:root)
        reject("symlink root refused"){_=try APICredentialFiles(root:linkRoot).read(service:"a",account:"b")}
        reject("symlink ancestor refused"){_=try APICredentialFiles(root:linkRoot.appendingPathComponent("nested")).read(service:"a",account:"b")}
        let specialRoot=path("special"),special=APICredentialFiles(root:specialRoot)
        try special.save("fake-sensitive",service:"test",account:"test")
        let credential=try fm.contentsOfDirectory(at:specialRoot,includingPropertiesForKeys:nil).first{$0.pathExtension=="key"}!
        let victim=path("victim")
        try Data("fake-victim".utf8).write(to:victim)
        chmod(victim.path,0o600)
        try fm.removeItem(at:credential)
        try fm.createSymbolicLink(at:credential,withDestinationURL:victim)
        reject("symlink credential read refused"){_=try special.read(service:"test",account:"test")}
        reject("symlink credential overwrite refused"){try special.save("not-written",service:"test",account:"test")}
        reject("symlink credential delete refused"){try special.remove(service:"test",account:"test")}
        try fm.removeItem(at:credential)
        expect("hardlink test setup",link(victim.path,credential.path)==0)
        reject("hardlinked credential refused"){_=try special.read(service:"test",account:"test")}
        try fm.removeItem(at:credential)
        try special.save("fake-sensitive",service:"test",account:"test")
        chmod(credential.path,0o644)
        reject("world-readable credential refused"){_=try special.read(service:"test",account:"test")}
        let victimBytes=try Data(contentsOf:victim)
        expect("foreign target not modified",String(data:victimBytes,encoding:.utf8)=="fake-victim")
    }
}

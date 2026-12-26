import Foundation
@main struct Smoke {
    @MainActor static func main() throws {
        let fm=FileManager.default
        // Test root is created under a dedicated, unique subdirectory of the user's home
        // because policy intentionally disallows system /private and /var.
        let root=fm.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatWorkspaceTest-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:root)}
        let suite="work-default-test."+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        defer {defaults.removePersistentDomain(forName:suite)}
        let s=DefaultWorkspaceSettings(defaults:defaults,home:root)
        precondition(!fm.fileExists(atPath:s.location.path))
        let built=try s.resolve()
        precondition(built==s.location)
        let attrs=try fm.attributesOfItem(atPath:built.path)
        precondition((attrs[.posixPermissions] as? NSNumber)?.intValue==0o700)
        let custom=root.appendingPathComponent("custom")
        try fm.createDirectory(at:custom,withIntermediateDirectories:false)
        try s.setLocation(custom)
        let resolved=try s.resolve(); precondition(resolved.path==custom.path)
        let restored=DefaultWorkspaceSettings(defaults:defaults,home:root)
        precondition(restored.location.path==custom.path)
        for p in ["/",root.path,"/System","/private"] {
            do {try s.setLocation(URL(fileURLWithPath:p));fatalError("unsafe selection")} catch{}
        }
        // The saved directory must not be silently followed if later replaced.
        try fm.removeItem(at:custom);try fm.createSymbolicLink(at:custom,withDestinationURL:built)
        do {_=try s.resolve();fatalError("symlink redirected")}catch{}
        try s.reset();precondition(s.location==built)
        print("PASS default creation, permissions, persistence, custom selection, broad path and symlink rejection, reset")
    }
}

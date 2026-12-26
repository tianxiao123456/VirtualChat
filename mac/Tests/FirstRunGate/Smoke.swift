import Foundation
@main struct GateSmoke {
    static func main() {
        let suite="VirtualChat-FirstRunGate-Test-"+UUID().uuidString
        let d=UserDefaults(suiteName:suite)!
        defer {d.removePersistentDomain(forName:suite)}
        precondition(FirstRunGate.shouldShow(defaults:d,existingInstall:false))
        precondition(d.bool(forKey:FirstRunGate.started))
        // An interrupted tour has created archives but must still resume.
        precondition(FirstRunGate.shouldShow(defaults:d,existingInstall:true))
        FirstRunGate.finish(defaults:d)
        precondition(!FirstRunGate.shouldShow(defaults:d,existingInstall:false))
        precondition(!FirstRunGate.shouldShow(defaults:d,existingInstall:true))
        d.removePersistentDomain(forName:suite)
        precondition(!FirstRunGate.shouldShow(defaults:d,existingInstall:true))
        precondition(d.bool(forKey:FirstRunGate.finished))
        print("PASS first run, interrupted tour, finish/skip permanent, existing installation upgrade")
    }
}

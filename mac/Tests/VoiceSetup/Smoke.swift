import Foundation
@main struct Smoke {
    static func main() {
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        precondition(VoiceSetup.isPackageFolder(base.appendingPathComponent("VoiceInstallKit")))
        precondition(VoiceSetup.isPackageFolder(base.appendingPathComponent("VoiceInstallKitPortable")))
        precondition(!VoiceSetup.isPackageFolder(base.appendingPathComponent("missing-test")))
        print("VoiceSetup package detection checks passed. Existing installed:", VoiceSetup.isInstalled)
    }
}

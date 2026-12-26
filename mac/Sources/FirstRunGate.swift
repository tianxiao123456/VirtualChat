import Foundation

/// Only a genuinely new installation sees onboarding. Interrupted first runs
/// resume on next launch; a skipped or finished tour never reopens.
enum FirstRunGate {
    static let started = "studio.onboarding.started.v1"
    static let finished = "studio.onboarding.finished.v1"
    static func shouldShow(defaults:UserDefaults = .standard, existingInstall:Bool) -> Bool {
        if defaults.bool(forKey:finished) {return false}
        if defaults.bool(forKey:started) {return true}
        if existingInstall {
            defaults.set(true,forKey:finished)
            return false
        }
        defaults.set(true,forKey:started)
        return true
    }
    static func finish(defaults:UserDefaults = .standard) {
        defaults.set(true,forKey:finished)
        defaults.removeObject(forKey:started)
    }
}

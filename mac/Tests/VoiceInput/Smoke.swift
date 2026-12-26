import Foundation
@main struct VoiceInputSmoke {
    static func main() {
        var g = VoiceInputGate()
        let old = g.begin(); g.cancel(); precondition(!g.claim(old))
        let first = g.begin(), next = g.begin()
        precondition(!g.claim(first)); precondition(g.claim(next)); precondition(!g.claim(next))
        print("PASS: cancelled, replaced and duplicate callbacks discarded")
    }
}

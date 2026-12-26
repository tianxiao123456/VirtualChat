import Foundation
@main struct Smoke {
    static func main(){
        var prefs=StudioShortcutPreferences.defaults
        precondition(prefs.keyboard(.send) != nil)
        precondition(!prefs.set(.init(key:"n"),for:.send)) // Conflicts with new conversation.
        precondition(!prefs.set(.init(key:"q"),for:.send)) // Reserved system action.
        precondition(prefs.set(.init(modifier:.commandOption,key:"r"),for:.send))
        precondition(prefs.assignment(.send).title=="⌥⌘R")
        precondition(prefs.set(.init(key:"off"),for:.dictation) && prefs.keyboard(.dictation)==nil)
        precondition(StudioShortcutPreferences.load(prefs.data())==prefs)
        precondition(StudioShortcutPreferences.load(Data("bad".utf8)) == .defaults)
        print("PASS 9 shortcuts, safe system reservation, conflict detection, disable and persistence")
    }
}

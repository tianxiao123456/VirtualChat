import SwiftUI
import AppKit
@main struct Smoke {
 @MainActor static func main() throws {
    var secrets:[GoogleTTSProvider:String] = [.gemini:"fixture-key"]
    var committed:[GoogleTTSPreferences]=[]
    var writes=0, deletes=0
    let f = GoogleTTSSettingsEditor(initial:GoogleTTSPreferences(),has:{ secrets[$0] != nil },write:{v,p in writes+=1;secrets[p]=v},clear:{deletes+=1;secrets[$0]=nil},store:{committed.append($0)})
    precondition(f.geminiKey.isEmpty && f.cloudToken.isEmpty && f.saved == [.gemini])
    try f.commit(); precondition(committed.isEmpty && writes == 0 && deletes == 0)
    let _ = NSApplication.shared
    let host = NSHostingView(rootView: Form{GoogleTTSSettingsView(editor:f)}.formStyle(.grouped).frame(width:540,height:460))
    host.frame=NSRect(x:0,y:0,width:540,height:460); host.layoutSubtreeIfNeeded()
    precondition(host.fittingSize.width >= 500)
    f.choose(.gemini,for:.chat);f.choose(.cloud,for:.call)
    do {try f.commit();fatalError("missing Cloud settings allowed")} catch {precondition(committed.isEmpty)}
    f.prefs.cloudProject="fictional-fixture"; f.prefs.cloudAuth = .manualToken
    do {try f.commit();fatalError("missing Cloud token allowed")} catch {precondition(committed.isEmpty)}
    f.geminiKey="new-fixture-key"; f.cloudToken="fake-token"
    precondition(!f.canRefresh(.gemini) && !f.canRefresh(.cloud))
    try f.commit()
    precondition(committed.last?.chat == .gemini && committed.last?.call == .cloud && committed.last?.speech == .local)
    precondition(writes == 2 && f.geminiKey.isEmpty && f.cloudToken.isEmpty && f.canRefresh(.gemini) && f.canRefresh(.cloud))
    f.stageRemoval(.gemini);do {try f.commit();fatalError("active missing credential allowed")} catch{}
    precondition(deletes == 0 && secrets[.gemini] != nil)
    f.undoRemoval(.gemini);f.choose(.local,for:.chat);f.stageRemoval(.gemini);try f.commit()
    precondition(deletes==1 && secrets[.gemini] == nil && !f.canRefresh(.gemini))
    f.prefs.cloudAuth = .adc;f.stageRemoval(.cloud);try f.commit();precondition(f.canRefresh(.cloud) && secrets[.cloud] == nil)
    f.prefs.geminiStyle=String(repeating:"x",count:10000)
    do {try f.commit();fatalError("too-large preference silently persisted")} catch {}
    let snapshot=committed.count
    do {let canceled=GoogleTTSSettingsEditor(initial:GoogleTTSPreferences(),has:{_ in false},write:{_,_ in fatalError()},clear:{_ in fatalError()},store:{_ in fatalError()})
      canceled.choose(.gemini,for:.speech);canceled.geminiKey="not-saved"}
    precondition(committed.count==snapshot)
    print("PASS: native settings mounted; isolated route selection, draft/save/cancel, no credential echo, validation, ADC/token, explicit voice refresh gating. No network or real credentials.")
 }
}

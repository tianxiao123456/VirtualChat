import Foundation
import SwiftUI

enum StudioShortcutAction:String,CaseIterable,Identifiable,Codable {
    case send,newConversation,settings,dictation,stop,files,workActions,appearance,chatActions
    var id:String{rawValue}
    var title:String{switch self {
        case .send:return "发送消息或生成语音";case .newConversation:return "新建对话";case .settings:return "打开设置"
        case .dictation:return "语音输入";case .stop:return "停止当前任务";case .files:return "浏览项目文件"
        case .workActions:return "更多工作功能";case .appearance:return "切换外观";case .chatActions:return "对话操作"
    }}
}
struct StudioShortcutAssignment:Codable,Equatable,Hashable {
    enum Modifier:String,CaseIterable,Codable {
        case command,commandShift,commandOption,commandControl
        var symbols:String {switch self{case .command:return "⌘";case .commandShift:return "⇧⌘";case .commandOption:return "⌥⌘";case .commandControl:return "⌃⌘"}}
        var flags:EventModifiers {switch self{case .command:return .command;case .commandShift:return [.command,.shift];case .commandOption:return [.command,.option];case .commandControl:return [.command,.control]}}
    }
    var modifier:Modifier = .command
    var key:String
    static let keys=["off","return",",","."]+Array("abcdefghijklmnopqrstuvwxyz0123456789").map(String.init)
    var enabled:Bool{key != "off"}
    var valid:Bool{
        guard Self.keys.contains(key) else{return false}
        // Retain system/window and standard editing shortcuts.
        let reserved:Set<String>=["q","w","h","m","c","v","x","a","z","s","p","f"]
        if modifier == .command && reserved.contains(key){return false}
        if modifier == .commandOption && ["escape","space"].contains(key){return false}
        return true
    }
    var keyTitle:String {key=="return" ? "↩":key=="off" ? "—":key.uppercased()}
    var title:String{enabled ? modifier.symbols+keyTitle:"—"}
    var shortcut:KeyboardShortcut? {
        guard valid,enabled else{return nil}
        let equivalent:KeyEquivalent=key=="return" ? .return:KeyEquivalent(Character(key))
        return KeyboardShortcut(equivalent,modifiers:modifier.flags)
    }
}
struct StudioShortcutPreferences:Codable,Equatable {
    static let key="studio.shortcuts.v1"
    var values:[String:StudioShortcutAssignment]
    static let defaults=Self(values:[
        StudioShortcutAction.send.rawValue:.init(key:"return"),StudioShortcutAction.newConversation.rawValue:.init(key:"n"),
        StudioShortcutAction.settings.rawValue:.init(key:","),StudioShortcutAction.dictation.rawValue:.init(modifier:.commandShift,key:"m"),
        StudioShortcutAction.stop.rawValue:.init(key:"."),StudioShortcutAction.files.rawValue:.init(modifier:.commandShift,key:"o"),
        StudioShortcutAction.workActions.rawValue:.init(modifier:.commandShift,key:"b"),StudioShortcutAction.appearance.rawValue:.init(modifier:.commandOption,key:"l"),
        StudioShortcutAction.chatActions.rawValue:.init(modifier:.commandOption,key:"m")])
    func assignment(_ action:StudioShortcutAction)->StudioShortcutAssignment {values[action.rawValue] ?? Self.defaults.values[action.rawValue]!}
    func keyboard(_ action:StudioShortcutAction)->KeyboardShortcut? {assignment(action).shortcut}
    func hint(_ text:String,_ action:StudioShortcutAction)->String {let value=assignment(action);return value.enabled ? text+" · "+value.title:text}
    mutating func set(_ value:StudioShortcutAssignment,for action:StudioShortcutAction)->Bool {
        guard value.valid,(!value.enabled || !StudioShortcutAction.allCases.contains(where:{$0 != action && assignment($0)==value})) else{return false}
        values[action.rawValue]=value;return true
    }
    static func load(_ data:Data)->Self {
        guard let stored=try? JSONDecoder().decode(Self.self,from:data) else{return .defaults}
        let all=StudioShortcutAction.allCases.map{stored.assignment($0)}
        guard all.allSatisfy(\.valid),Set(all.filter(\.enabled)).count==all.filter(\.enabled).count else{return .defaults}
        return stored
    }
    func data()->Data {(try? JSONEncoder().encode(self)) ?? Data()}
}

struct StudioShortcutSettingsView:View {
    @AppStorage(StudioShortcutPreferences.key) private var data=Data()
    @State private var issue=""
    private var prefs:StudioShortcutPreferences{.load(data)}
    private func update(_ value:StudioShortcutAssignment,for action:StudioShortcutAction){
        var next=prefs
        guard next.set(value,for:action) else{issue="快捷键已被其他操作占用，或与系统保留快捷键冲突。";return}
        data=next.data();issue=""
    }
    var body:some View {
        Section("快捷键") {
            ForEach(StudioShortcutAction.allCases){action in
                let value=prefs.assignment(action)
                HStack(spacing:8){
                    Text(LocalizedStringKey(action.title)).lineLimit(2)
                    Spacer(minLength:2)
                    Picker("组合键",selection:Binding(get:{value.modifier},set:{var next=value;next.modifier=$0;update(next,for:action)})){
                        ForEach(StudioShortcutAssignment.Modifier.allCases,id:\.self){modifier in Text(modifier.symbols).tag(modifier)}
                    }.labelsHidden().frame(width:82).disabled(!value.enabled)
                    Picker("按键",selection:Binding(get:{value.key},set:{var next=value;next.key=$0;update(next,for:action)})) {
                        ForEach(StudioShortcutAssignment.keys,id:\.self){key in
                            if key=="off"{Text("关闭").tag(key)}else{Text(key=="return" ? "↩":key.uppercased()).tag(key)}
                        }
                    }.labelsHidden().frame(width:83)
                }
            }
            if !issue.isEmpty{Text(LocalizedStringKey(issue)).font(.caption).foregroundStyle(.orange)}
            Button("恢复默认快捷键"){data=StudioShortcutPreferences.defaults.data();issue=""}
            Text("仅在 VirtualChat 内生效。保留 macOS 常用系统和编辑快捷键；选择关闭可取消此操作快捷键。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

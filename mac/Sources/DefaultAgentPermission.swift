import Foundation
import SwiftUI

/// Persist the requested default separately from an explicitly approved
/// automatic scope. An inode/device change or a different folder falls back
/// to confirm-each; selecting a default never grants broader system access.
enum DefaultAgentPermission {
    static let choiceKey="work.defaultAgentPermission.v1"
    static let scopeKey="work.defaultAgentPermissionScope.v1"
    static func scope(_ directory:URL?)->String? {
        guard let directory else{return nil}
        let root=directory.standardizedFileURL.resolvingSymlinksInPath()
        guard let attrs=try? FileManager.default.attributesOfItem(atPath:root.path),attrs[.type] as? FileAttributeType == .typeDirectory,
              let dev=attrs[.systemNumber] as? NSNumber,let ino=attrs[.systemFileNumber] as? NSNumber else{return nil}
        return "\(root.path)\n\(dev)\n\(ino)"
    }
    static func load(_ defaults:UserDefaults)->WorkPermission {
        WorkPermission(rawValue:defaults.string(forKey:choiceKey) ?? "") ?? .confirmEach
    }
    static func effective(_ requested:WorkPermission,approvedScope:String?,workspace:URL?)->WorkPermission {
        guard requested == .autoWorkspace else{return requested}
        guard let approvedScope,let current=scope(workspace),current==approvedScope else{return .confirmEach}
        return .autoWorkspace
    }
    static func store(_ value:WorkPermission,approvedScope:String?,defaults:UserDefaults) {
        // A read-only/confirm default explicitly revokes any previous auto default.
        defaults.set(value.rawValue,forKey:choiceKey)
        if value == .autoWorkspace,let approvedScope{defaults.set(approvedScope,forKey:scopeKey)}
        else{defaults.removeObject(forKey:scopeKey)}
    }
}
struct DefaultAgentPermissionSettingsView:View {
    @ObservedObject var model:WorkModeModel
    @State private var askAuto=false
    @State private var proposedScope:String?
    var body:some View {
        Section("默认智能体权限") {
            Picker("默认智能体权限",selection:Binding(get:{model.defaultPermission},set:{value in
                if value == .autoWorkspace {proposedScope=DefaultAgentPermission.scope(model.workspace);askAuto=proposedScope != nil}
                else {model.updateDefaultPermission(value)}
            })) {
                Text("只读").tag(WorkPermission.readOnly)
                Text("逐次确认").tag(WorkPermission.confirmEach)
                Text("工作区自动").tag(WorkPermission.autoWorkspace).disabled(model.workspace==nil)
            }
            if model.defaultPermission == .autoWorkspace && !model.defaultAutoApplies {
                Button("授权当前工作区作为自动默认范围…"){
                    proposedScope=DefaultAgentPermission.scope(model.workspace);askAuto=proposedScope != nil
                }.disabled(model.workspace==nil)
            }
            Text("新工作对话使用此默认权限。自动权限仅适用于已授权的同一工作区，其他目录恢复逐次确认。系统权限、应用操作及发送工具结果仍需确认。")
                .font(.caption).foregroundStyle(.secondary)
        }.disabled(model.running)
        .alert("将自动权限设为默认？",isPresented:$askAuto){
            Button("取消",role:.cancel){proposedScope=nil}
            Button("授权当前目录"){model.updateDefaultPermission(.autoWorkspace,approvedScope:proposedScope);proposedScope=nil}
        } message:{Text("仅允许此目录内受沙箱限制的普通文本读取、创建或修改：\n"+(model.workspace?.path ?? "")+"\n不会授予其他目录、联网、系统或应用操作权限。")}
    }
}

import SwiftUI

/// Preserves the existing default connection panel; this is an independent set
/// of additional connections and model favorites. Keys are never populated into UI.
struct SavedAPIProfilesSettings: View {
    @ObservedObject var store:SavedAPIProfiles
    @State private var editing=false
    @State private var existing:SavedAPIProfile?
    @State private var deleting:SavedAPIProfile?
    @State private var migrating:SavedAPIProfile?
    @State private var issue=""
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            ForEach(store.profiles) { p in
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        Text(p.name).font(.subheadline.weight(.medium))
                        Text("\(p.models.count) 个模型 · \(p.baseURL)").font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button {migrating=p} label:{Image(systemName:"arrow.down.doc")}.help("从旧钥匙串迁移此 API Key").accessibilityLabel("迁移旧 API Key")
                    Button {existing=p;editing=true} label:{Image(systemName:"pencil")}.help("编辑连接和模型")
                    Button(role:.destructive){deleting=p}label:{Image(systemName:"trash")}.help("删除连接")
                }
            }
            Button {existing=nil;editing=true} label:{Label("添加 API 连接",systemImage:"plus")}
            if !issue.isEmpty {Text(issue).foregroundStyle(.red).font(.caption)}
        }
        .sheet(isPresented:$editing){ProfileEditor(store:store,existing:existing)}
        .alert("迁移旧版 API Key？",isPresented:Binding(get:{migrating != nil},set:{if !$0 {migrating=nil}}),presenting:migrating) {p in
            Button("迁移"){do{let ok=try store.migrateLegacy(p.id.uuidString);issue=ok ? "旧密钥已迁移到本机私有文件。" : "没有旧密钥或已存在本机配置。"}catch{issue="迁移未完成："+error.localizedDescription};migrating=nil}
            Button("取消",role:.cancel){migrating=nil}
        } message:{p in Text("仅迁移「"+p.name+"」对应的凭据；可能出现一次钥匙串确认，原凭据不删除，不发起联网请求。")}
        .confirmationDialog("删除此 API 连接？",isPresented:Binding(get:{deleting != nil},set:{if !$0 {deleting=nil}}),titleVisibility:.visible,presenting:deleting) { p in
            Button("删除",role:.destructive){do{try store.delete(p.id.uuidString);issue=""}catch{issue=error.localizedDescription};deleting=nil}
            Button("取消",role:.cancel){deleting=nil}
        } message:{_ in Text("此连接的本地配置和对应密钥将被删除；正在选择该连接的会话需要重新选择。")}
    }
}
private struct ProfileEditor:View {
    @ObservedObject var store:SavedAPIProfiles
    let existing:SavedAPIProfile?
    @Environment(\.dismiss) private var dismiss
    @State private var name=""
    @State private var base=""
    @State private var key=""
    @State private var replaceKey=false
    @State private var models:[SavedAPIModel]=[]
    @State private var issue=""
    private let efforts=[("auto","自动"),("low","低"),("medium","中"),("high","高")]
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text(existing==nil ? "添加 API 连接":"编辑 API 连接").font(.title2.weight(.semibold))
            TextField("连接名称",text:$name).textFieldStyle(.roundedBorder)
            if existing==nil {
                Menu("服务商预设") {
                    ForEach(APIProviderPreset.choices){preset in
                        Button(preset.name){name=preset.name;base=preset.baseURL;key=""}
                    }
                }
            }
            TextField("Base URL",text:$base).textFieldStyle(.roundedBorder).disabled(existing != nil)
                .onChange(of:base){_,_ in key=""}
            if existing != nil {Toggle("替换 API Key",isOn:$replaceKey)}
            if existing==nil || replaceKey {
                SecureField("API Key（本机无鉴权服务可留空）",text:$key).textFieldStyle(.roundedBorder)
            }
            Divider()
            HStack {
                Text("保存的模型").font(.headline)
                Spacer()
                Button {models.append(.init(model:""))} label:{Label("添加模型",systemImage:"plus")}.disabled(models.count>=100)
            }
            ScrollView {
                VStack(spacing:8) {
                    ForEach($models) { $model in
                        HStack {
                            TextField("模型 ID",text:$model.model).textFieldStyle(.roundedBorder)
                            Picker("推理强度",selection:$model.effort){
                                ForEach(efforts,id:\.0){Text($0.1).tag($0.0)}
                            }.labelsHidden().frame(width:85)
                            Button(role:.destructive){models.removeAll{$0.id==model.id}}label:{Image(systemName:"minus.circle")}.disabled(models.count<=1)
                        }
                    }
                }.padding(.vertical,2)
            }.frame(minHeight:110,maxHeight:260)
            if !issue.isEmpty{Text(issue).font(.caption).foregroundStyle(.red)}
            HStack {
                Spacer()
                Button("取消"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("保存"){save()}.keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width:490)
        .onAppear {
            name=existing?.name ?? "";base=existing?.baseURL ?? "";models=existing?.models ?? [.init(model:"")]
        }
    }
    private func save(){
        do{
            if let existing {try store.update(existing.id.uuidString,name:name,models:models,replacementKey:replaceKey ? key:nil)}
            else {try store.add(name:name,baseURL:base,models:models,key:key)}
            key="";dismiss()
        }catch{issue=error.localizedDescription}
    }
}

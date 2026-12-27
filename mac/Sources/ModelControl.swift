import SwiftUI

/// Compact model selector. Every model owns its own persisted reasoning
/// preference. A single expanded model row reveals the effort chips inline.
struct ModelControlView: View {
    let base: String
    let defaultModel: String
    @Binding var modelOverride: String
    @Binding var effort: String
    var profiles: SavedAPIProfiles? = nil
    var profileSelection: Binding<String>? = nil
    @Environment(\.locale) private var locale
    private func tr(_ key:String)->String {AppLanguage.localized(key,locale:locale)}

    private var selection:String { profileSelection?.wrappedValue ?? "" }
    private var activeProfile:SavedAPIProfile? { profiles?.profile(selection) }
    private var resolvedModel:String {
        ModelSelection.resolvedModel(override:modelOverride,defaultModel:activeProfile?.models.first?.model ?? defaultModel)
    }
    private var modelLabel:String {
        if !selection.isEmpty && activeProfile==nil {return tr("连接已删除")}
        return resolvedModel.isEmpty ? tr("选择模型"):resolvedModel
    }
    private var selectedEffort:String {
        if !selection.isEmpty{return activeProfile?.models.first(where:{$0.model==resolvedModel})?.effort ?? "auto"}
        return DefaultModelEfforts.effort(baseURL:base,model:resolvedModel) ?? normalize(effort)
    }
    private var effortLabel:String {
        switch selectedEffort {
        case "low":return tr("低")
        case "medium":return tr("中")
        case "high":return tr("高")
        default:return tr("自动")
        }
    }
    private var accessibleSelection:String { [tr("模型：")+modelLabel,tr("推理强度：")+effortLabel].joined(separator:" · ") }
    private let efforts=[("auto","自动","由服务决定，不发送推理强度参数"),
                         ("low","低","更轻量的推理请求"),
                         ("medium","中","适中的推理请求"),
                         ("high","高","更高的推理请求，可能耗费更多时间与额度")]
    private struct RowID:Hashable {
        let profile:String
        let model:String
        let followsDefault:Bool
        static func profile(_ profile:String,_ model:String)->Self{.init(profile:profile,model:model,followsDefault:false)}
        static func standard(_ model:String)->Self{.init(profile:"",model:model,followsDefault:false)}
        static func follow(_ model:String)->Self{.init(profile:"",model:model,followsDefault:true)}
    }
    @State private var expanded:RowID?
    @State private var modelsOpen=false
    @State private var manual=""
    @State private var search=""
    @State private var models:[String]=[]
    @State private var loading=false
    @State private var fetched=false
    @State private var issue=""
    @State private var effortIssue=""
    @State private var refreshID=UUID()
    @State private var refreshTask: Task<Void,Never>?
    @AppStorage("defaultModelEfforts.revision.v1") private var defaultPrefsRevision=0
    var body:some View {
        Button {
            clearCatalog();manual=selection.isEmpty ? modelOverride:"";search="";expanded=nil;effortIssue=""
            synchronizeCurrent();modelsOpen=true
        } label:{
            HStack(spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        Text(verbatim: modelLabel)
                        Text(verbatim: effortLabel).foregroundStyle(.secondary)
                    }.fixedSize()
                    Text(verbatim: modelLabel).lineLimit(1).truncationMode(.middle)
                }.frame(maxWidth: 200, alignment: .trailing)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
            }
            .padding(.horizontal, 4).frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).font(.system(size: 13, weight: .medium))
        .accessibilityLabel(accessibleSelection)
        .help(accessibleSelection)
        .popover(isPresented:$modelsOpen,arrowEdge:.bottom) { modelPopover }
        .onAppear{synchronizeCurrent(legacySeed:true)}
        .onChange(of:base) {_,_ in clearCatalog();modelsOpen=false;expanded=nil;synchronizeCurrent()}
        .onChange(of:defaultModel) {_,_ in clearCatalog();modelsOpen=false;expanded=nil;synchronizeCurrent()}
        .onChange(of:selection) {_,_ in clearCatalog();synchronizeCurrent()}
        .onChange(of:modelOverride) {_,_ in synchronizeCurrent()}
        .onChange(of:profiles?.profiles) {_,_ in synchronizeCurrent()}
        .onChange(of:defaultPrefsRevision) {_,_ in synchronizeCurrent()}
        .onChange(of:modelsOpen) {_,open in if !open {clearCatalog();expanded=nil;effortIssue=""} }
        .onDisappear {clearCatalog()}
    }
    private var modelPopover:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("模型与推理强度").font(.headline)
            if let profiles,profileSelection != nil,!profiles.profiles.isEmpty {
                ScrollView {
                    VStack(alignment:.leading,spacing:7) {
                        ForEach(profiles.profiles) { p in
                            Text(p.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(p.models) { m in
                                modelRow(.profile(p.id.uuidString,m.model),title:m.model,subtitle:nil,savedEffort:m.effort)
                                    .help(p.name+" · "+m.model)
                            }
                        }
                    }
                }.frame(maxHeight:205)
                Divider()
            }
            modelRow(.follow(defaultModel),title:tr("跟随默认"),subtitle:defaultModel.isEmpty ? tr("尚未配置默认模型"):defaultModel,
                     savedEffort:DefaultModelEfforts.effort(baseURL:base,model:defaultModel) ?? "auto")
            Divider()
            if selection.isEmpty { defaultCatalog }
            if !effortIssue.isEmpty {
                Text(verbatim:tr(effortIssue)).font(.caption).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true)
            }
            Text("自动不发送推理强度参数，其他选项需服务及模型支持。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {Spacer();Button("完成"){modelsOpen=false}.buttonStyle(.borderedProminent)}
        }.padding(14).frame(width:430)
    }
    private var defaultCatalog:some View {
        VStack(alignment:.leading,spacing:8){
            HStack(spacing:6) {
                TextField("自定义模型 ID",text:$manual)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("自定义模型 ID")
                Button("使用") { choose(.standard(manual.trimmingCharacters(in:.whitespacesAndNewlines))) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ModelSelection.validModel(manual))
            }
            if !manual.isEmpty && !ModelSelection.validModel(manual) {
                Text("模型 ID 最多 256 字，不能含控制字符。").font(.caption).foregroundStyle(.secondary)
            }
            // Keep the active custom/catalog choice visible even before a
            // catalog refresh or while filtering for a different model.
            if !modelOverride.isEmpty {
                modelRow(.standard(modelOverride),title:modelOverride,subtitle:nil,
                         savedEffort:DefaultModelEfforts.effort(baseURL:base,model:modelOverride) ?? normalize(effort))
            }
            HStack {
                Text("服务可用模型").font(.subheadline.weight(.medium))
                Spacer()
                Button {refresh()} label:{Label("刷新",systemImage:"arrow.clockwise")}
                    .buttonStyle(.borderless).disabled(loading || (try? APIExtras.modelsEndpoint(base))==nil)
                    .help("向当前配置的 API 请求模型列表（不会发送聊天或人设）")
                    .accessibilityLabel("获取模型列表")
            }
            if loading {
                HStack {ProgressView().controlSize(.small);Text("正在获取…").font(.caption)}
                    .foregroundStyle(.secondary)
            }
            if !issue.isEmpty {
                Text(issue).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if fetched && models.isEmpty && issue.isEmpty {
                Text("服务没有返回可用模型。").font(.caption).foregroundStyle(.secondary)
            }
            if !models.isEmpty {
                TextField("搜索模型",text:$search).textFieldStyle(.roundedBorder)
                let filtered=(search.isEmpty ? models : models.filter{$0.localizedCaseInsensitiveContains(search)}).filter{$0 != modelOverride}
                if filtered.isEmpty && !search.isEmpty {Text("无匹配模型").font(.caption).foregroundStyle(.secondary)}
                else {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:2) {
                            ForEach(Array(filtered.prefix(250)),id:\.self) { id in
                                modelRow(.standard(id),title:id,subtitle:nil,
                                         savedEffort:DefaultModelEfforts.effort(baseURL:base,model:id) ?? "auto")
                                    .help(id)
                            }
                        }
                    }.frame(maxHeight:205)
                    if filtered.count>250 {Text("仅显示前 250 项，可搜索其他模型。").font(.caption).foregroundStyle(.secondary)}
                }
            }
            Text("仅在按下刷新时，使用当前配置的 API 和密钥查询模型列表。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
    private func isSelected(_ row:RowID)->Bool {
        guard selection==row.profile else{return false}
        if row.followsDefault{return modelOverride.isEmpty}
        return modelOverride==row.model || (!selection.isEmpty && resolvedModel==row.model)
    }
    private func modelRow(_ row:RowID,title:String,subtitle:String?,savedEffort:String)->some View {
        let selected=isSelected(row)
        return HStack(spacing:6) {
            Button {choose(row)} label:{
                HStack(spacing:5){
                    VStack(alignment:.leading,spacing:2){
                        Text(title).font(.subheadline.weight(selected ? .medium:.regular))
                            .lineLimit(1).truncationMode(.middle)
                        if let subtitle {Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)}
                    }
                    Spacer(minLength:2)
                    if selected {Image(systemName:"checkmark").foregroundStyle(.tint)}
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(tr("使用模型 ")+title)
            if expanded==row && selected && ModelSelection.validModel(row.model){
                HStack(spacing:3){
                    ForEach(efforts,id:\.0){item in
                        Button {changeEffort(item.0,row:row)} label:{
                            Text(verbatim:tr(item.1)).font(.caption2.weight(normalize(savedEffort)==item.0 ? .semibold:.regular))
                                .padding(.horizontal,6).padding(.vertical,5)
                                .background(normalize(savedEffort)==item.0 ? Color.accentColor.opacity(0.2):Color.secondary.opacity(0.08),in:Capsule())
                                .foregroundStyle(normalize(savedEffort)==item.0 ? Color.accentColor:Color.secondary)
                        }.buttonStyle(.plain).help(tr(item.2)).accessibilityLabel(tr("推理强度 ")+tr(item.1))
                    }
                }.fixedSize()
            }
        }.padding(6).background(selected ? Color.accentColor.opacity(0.06):Color.clear,
                                  in:RoundedRectangle(cornerRadius:9))
    }
    private func normalize(_ value:String)->String{
        (value=="auto" || ModelSelection.allowedEfforts.contains(value)) ? value:"auto"
    }
    @MainActor private func synchronizeCurrent(legacySeed:Bool=false){
        if !selection.isEmpty {
            effort=activeProfile?.models.first(where:{$0.model==resolvedModel})?.effort ?? "auto"
            return
        }
        guard ModelSelection.validModel(resolvedModel),(try? ChatAPI.endpoint(base)) != nil else {effort="auto";return}
        if let saved=DefaultModelEfforts.effort(baseURL:base,model:resolvedModel){effort=saved}
        else {
            let value=legacySeed ? normalize(effort):"auto"
            _=DefaultModelEfforts.save(value,baseURL:base,model:resolvedModel)
            effort=value
        }
    }
    @MainActor private func choose(_ row:RowID) {
        effortIssue=""
        if !row.profile.isEmpty {
            guard let entry=profiles?.profile(row.profile)?.models.first(where:{$0.model==row.model}) else{return}
            clearCatalog();profileSelection?.wrappedValue=row.profile
            modelOverride=entry.model;effort=entry.effort;expanded=row
        }else{
            guard row.followsDefault || ModelSelection.validModel(row.model) else{return}
            profileSelection?.wrappedValue=""
            modelOverride=row.followsDefault ? "":row.model
            manual=modelOverride
            // Never carry the previous model's global value to a new model.
            synchronizeCurrent();expanded=row
        }
    }
    @MainActor private func changeEffort(_ value:String,row:RowID){
        guard expanded==row,isSelected(row),ModelSelection.validModel(row.model) else{return}
        do{
            if !row.profile.isEmpty {
                guard let profiles else{return}
                try profiles.setEffort(value,profileID:row.profile,modelID:row.model)
            }else{
                guard DefaultModelEfforts.save(value,baseURL:base,model:row.model)else{
                    // Keep the previous value rather than claiming a setting
                    // has been persisted when its destination is invalid.
                    effortIssue="无法保存该模型的推理强度。"
                    return
                }
            }
            effort=value;effortIssue=""
        }catch{effortIssue=error.localizedDescription}
    }
    @MainActor private func clearCatalog() {
        refreshID=UUID()
        refreshTask?.cancel();refreshTask=nil
        loading=false;fetched=false;models=[];issue=""
    }
    @MainActor private func refresh() {
        clearCatalog()
        let capturedBase=base
        let capturedKey:String
        do {capturedKey=try KeyStore.load(baseURL:capturedBase)}
        catch {issue=error.localizedDescription;return}
        guard selection.isEmpty else{return}
        let token=refreshID
        loading=true
        refreshTask=Task { @MainActor in
            do {
                let items=try await APIExtras.models(base:capturedBase,apiKey:capturedKey)
                guard !Task.isCancelled,refreshID==token else{return}
                if selection.isEmpty,base==capturedBase,(try? KeyStore.load(baseURL:base))==capturedKey,
                   let encoded=try? JSONEncoder().encode(CallModelPolicy.Catalog(base:base,models:items)){
                    UserDefaults.standard.set(encoded,forKey:CallModelPolicy.catalogKey)
                }
                models=items;fetched=true;loading=false;refreshTask=nil
            } catch {
                guard !Task.isCancelled,refreshID==token else{return}
                issue=error.localizedDescription;loading=false;fetched=true;refreshTask=nil
            }
        }
    }
}

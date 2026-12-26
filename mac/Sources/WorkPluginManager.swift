import SwiftUI
import Security

struct WorkPluginEntry: Codable, Identifiable {
    var name: String, description: String, inputSchemaJSON: String
    var id: String { name }
}
struct WorkPluginConfig: Codable, Identifiable {
    var id = UUID()
    var name: String
    var category: String
    var endpoint: String
    var enabled = false
    var allowed: Set<String> = []
    var catalog: [WorkPluginEntry] = []
    var revision = UUID()
    var presetID:String? = nil
}
struct WorkPluginProposal {
    let id: UUID, revision: UUID, pluginID: UUID
    let title: String, endpoint: String, tool: String, argumentsJSON: String
    var host: String { URL(string:endpoint)?.host ?? endpoint }
    var summary: String { [title,endpoint,tool,argumentsJSON].joined(separator:"\n") }
}
struct WorkPluginFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
protocol WorkPluginSecrets {
    func set(_ secret: String, id: UUID) throws
    func get(_ id: UUID) throws -> String
}
struct WorkPluginVault: WorkPluginSecrets {
    var service = (Bundle.main.bundleIdentifier ?? "VirtualChatCompanion") + ".work.mcp.v1"
    private func query(_ id: UUID) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:id.uuidString]
    }
    func get(_ id: UUID) throws -> String {
        var q = query(id), item: CFTypeRef?
        q[kSecReturnData as String] = true
        let s = SecItemCopyMatching(q as CFDictionary,&item)
        if s == errSecItemNotFound { return "" }
        guard s == errSecSuccess, let bytes = item as? Data, let str = String(data: bytes, encoding:.utf8) else { throw WorkPluginFailure("无法读取钥匙串。") }
        return str
    }
    func set(_ secret: String, id: UUID) throws {
        var q = query(id)
        if secret.isEmpty {
            let s = SecItemDelete(q as CFDictionary)
            guard s == errSecSuccess || s == errSecItemNotFound else { throw WorkPluginFailure("无法清除钥匙串凭据。") }; return
        }
        let attrs = [kSecValueData as String:Data(secret.utf8), kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String:Any]
        let update = SecItemUpdate(q as CFDictionary,attrs as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw WorkPluginFailure("无法更新钥匙串凭据。") }
        q.merge(attrs){_,new in new}
        guard SecItemAdd(q as CFDictionary,nil) == errSecSuccess else { throw WorkPluginFailure("无法保存钥匙串凭据。") }
    }
}

@MainActor final class WorkPluginStore: ObservableObject {
    @Published private(set) var configs: [WorkPluginConfig] = []
    @Published private(set) var loadError: String?
    @Published private(set) var featureEnabled=true
    static let featureKey="studio.pluginsEnabled.v1"
    private let preferences:UserDefaults
    private let directory: URL, vault: any WorkPluginSecrets
    private var file: URL { directory.appendingPathComponent("plugins.json") }
    private var pending: [UUID:WorkPluginProposal] = [:]
    init(directory: URL? = nil, vault: any WorkPluginSecrets = WorkPluginVault(),preferences:UserDefaults = .standard) {
        self.preferences=preferences;featureEnabled=preferences.object(forKey:Self.featureKey)==nil ? true:preferences.bool(forKey:Self.featureKey)
        let bundle=Bundle.main.bundleIdentifier ?? "VirtualChatCompanion"
        let folder=bundle=="org.virtualchat.app.companion" ? "VirtualChatCompanion":bundle
        self.directory = directory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent(folder+"/WorkPlugins",isDirectory:true)
        self.vault = vault
        if FileManager.default.fileExists(atPath:file.path) {
            do { let d = try Data(contentsOf:file); guard d.count <= 8_000_000 else { throw WorkPluginFailure("文件过大") }; configs = try JSONDecoder().decode([WorkPluginConfig].self,from:d) }
            catch { loadError = "插件配置无法读取，已停止写入，原文件未覆盖。" }
        }
    }
    func setFeatureEnabled(_ value:Bool){featureEnabled=value;preferences.set(value,forKey:Self.featureKey);if !value{pending.removeAll()}}
    func lookup(_ id: UUID) -> WorkPluginConfig? { configs.first{$0.id == id} }
    private func save(_ a: [WorkPluginConfig]) throws {
        guard loadError == nil else { throw WorkPluginFailure(loadError!) }
        let fm = FileManager.default
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:directory.path)
        let bytes = try JSONEncoder().encode(a)
        guard bytes.count <= 8_000_000 else { throw WorkPluginFailure("目录太大。") }
        let tmp = directory.appendingPathComponent(".tmp-" + UUID().uuidString)
        guard fm.createFile(atPath:tmp.path,contents:nil,attributes:[.posixPermissions:0o600]) else { throw WorkPluginFailure("无法创建插件配置。") }
        defer { try? fm.removeItem(at:tmp) }
        try bytes.write(to:tmp)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:tmp.path)
        guard Darwin.rename(tmp.path,file.path) == 0 else { throw WorkPluginFailure("无法替换插件配置。") }
        configs = a
    }
    func put(id: UUID?, name: String, category: String, endpoint: String, token: String?) throws {
        let addr = endpoint.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let c = URLComponents(string:addr), let host = c.host?.lowercased(), !host.isEmpty, c.user == nil,c.password == nil,c.query == nil,c.fragment == nil,
              c.scheme?.lowercased() == "https" || (c.scheme?.lowercased() == "http" && ["localhost","127.0.0.1","[::1]","::1"].contains(host)),
              !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.count <= 100 else { throw WorkPluginFailure("请输入名称和 HTTPS MCP 地址（本机可用 HTTP；不要在地址中包含凭据或查询串）。") }
        guard loadError == nil else { throw WorkPluginFailure("插件配置不可写。") }
        let old = id.flatMap { lookup($0) }
        let preset=WorkPluginPreset.lookup(old?.presetID).flatMap{$0.matches(addr) ? $0:nil}
        _ = try WorkMCPClient(connection: WorkMCPConnection(endpoint:addr,token:token ?? "",authMode:preset?.auth ?? .bearer))
        guard id == nil || old != nil else { throw WorkPluginFailure("插件不存在。") }
        var item = old ?? WorkPluginConfig(name:name,category:category,endpoint:addr)
        let reset = item.endpoint != addr || token != nil
        item.name = name; item.category = category; item.endpoint = addr;item.presetID=preset?.id
        if reset { item.enabled = false; item.allowed = []; item.catalog = []; item.revision = UUID() }
        // Revoke old authority before saving new endpoint. Never attach new token to old endpoint on a failed save.
        if reset { try vault.set("",id:item.id) }
        var a = configs.filter{$0.id != item.id}; a.append(item); try save(a)
        if let token, !token.isEmpty { try vault.set(token,id:item.id) }
    }
    func addPreset(_ preset:WorkPluginPreset,input:String="")throws->UUID {
        guard loadError==nil else{throw WorkPluginFailure("插件配置不可写。")}
        let resolved=try preset.resolve(input)
        guard preset.matches(resolved.endpoint) else{throw WorkPluginFailure("预设地址无效。")}
        if let existing=configs.first(where:{$0.endpoint==resolved.endpoint}){return existing.id}
        _=try WorkMCPClient(connection:.init(endpoint:resolved.endpoint,token:resolved.credential ?? "",authMode:preset.auth))
        let item=WorkPluginConfig(name:preset.name,category:preset.name,endpoint:resolved.endpoint,presetID:preset.id)
        if let credential=resolved.credential {try vault.set(credential,id:item.id)}
        do{try save(configs+[item])}catch{try? vault.set("",id:item.id);throw error}
        return item.id
    }
    func remove(_ id: UUID) throws { try vault.set("",id:id); try save(configs.filter{$0.id != id}) }
    private func mutate(_ id: UUID,_ block: (inout WorkPluginConfig) throws -> Void) throws {
        var a = configs; guard let i = a.firstIndex(where:{$0.id == id}) else { throw WorkPluginFailure("插件不存在。") }
        try block(&a[i]); a[i].revision = UUID(); try save(a)
    }
    func enable(_ id: UUID,_ on: Bool) throws {guard featureEnabled || !on else{throw WorkPluginFailure("插件总开关已关闭。")};try mutate(id){$0.enabled = on} }
    func allow(_ id: UUID,_ tool: String,_ on: Bool) throws { try mutate(id){ c in
        guard c.catalog.contains(where:{$0.name == tool}) else { throw WorkPluginFailure("该工具不在目录中。") }
        if on { c.allowed.insert(tool) } else { c.allowed.remove(tool) }
    } }
    private func client(_ c:WorkPluginConfig)throws->WorkMCPClient {
        let preset=WorkPluginPreset.lookup(c.presetID)
        if let preset,!preset.matches(c.endpoint){throw WorkPluginFailure("预设地址已改变，需重新添加。")}
        let token=try vault.get(c.id)
        if preset != nil && token.isEmpty{throw WorkPluginFailure("请先完成官方授权并编辑插件，保存对应凭据。")}
        return try WorkMCPClient(connection:.init(endpoint:c.endpoint,token:token,authMode:preset?.auth ?? .bearer))
    }
    func refresh(_ id: UUID) async throws {
        guard featureEnabled else{throw WorkPluginFailure("插件总开关已关闭。")};guard let c = lookup(id) else { throw WorkPluginFailure("插件不存在。") }
        let tools = try await client(c).listTools()
        guard featureEnabled,lookup(id)?.revision == c.revision else { throw WorkPluginFailure("插件配置已更改，请重新查询。") }
        let entries = tools.map { WorkPluginEntry(name:$0.name,description:$0.description,inputSchemaJSON:$0.inputSchemaJSON) }
        guard entries.count <= 256, Set(entries.map(\.name)).count == entries.count else { throw WorkPluginFailure("目录过大或存在重复工具。") }
        try mutate(id) { v in
            v.allowed = v.allowed.filter { n in
                guard let old = v.catalog.first(where:{$0.name == n}), let new = entries.first(where:{$0.name == n}) else {return false}
                return old.description == new.description && old.inputSchemaJSON == new.inputSchemaJSON
            }; v.catalog = entries
        }
    }
    func catalogForModel() -> String {
        guard featureEnabled else{return "[]"}
        let rows = configs.filter(\.enabled).flatMap { c in c.catalog.filter{c.allowed.contains($0.name)}.map{
            ["pluginID":c.id.uuidString,"tool":$0.name,"description":String($0.description.prefix(400)), "schema":String($0.inputSchemaJSON.prefix(4000))]
        } }
        guard let data = try? JSONSerialization.data(withJSONObject:rows) else { return "[]" }
        return String(data:data,encoding:.utf8) ?? "[]"
    }
    func prepare(pluginID: String, tool: String, argumentsJSON: String) throws -> WorkPluginProposal {
        guard featureEnabled,let id = UUID(uuidString:pluginID), let c = lookup(id), c.enabled,c.allowed.contains(tool),c.catalog.contains(where:{$0.name == tool}),
              argumentsJSON.utf8.count <= 65536, (try? JSONSerialization.jsonObject(with:Data(argumentsJSON.utf8))) is [String:Any] else { throw WorkPluginFailure("未允许此插件工具，或参数不是 JSON 对象。") }
        let p = WorkPluginProposal(id:UUID(),revision:c.revision,pluginID:id,title:c.name,endpoint:c.endpoint,tool:tool,argumentsJSON:argumentsJSON)
        if pending.count >= 64 { pending.removeAll() }; pending[p.id] = p; return p
    }
    func execute(_ proposal: WorkPluginProposal) async throws -> String {
        guard featureEnabled,let p = pending.removeValue(forKey:proposal.id),let c = lookup(p.pluginID),c.revision == p.revision,c.enabled,c.allowed.contains(p.tool) else { throw WorkPluginFailure("授权已失效。") }
        return try await client(c).call(name:p.tool,argumentsJSON:p.argumentsJSON)
    }
}

struct WorkPluginManagerView:View {
    @ObservedObject var store:WorkPluginStore
    @State private var editing=false
    @State private var category="自定义"
    @State private var name=""
    @State private var address=""
    @State private var token=""
    @State private var clearToken=false
    @State private var selected:UUID?
    @State private var deleting:UUID?
    @State private var error=""
    @State private var busy=Set<UUID>()
    @State private var query=""
    @State private var showingInstalled=false
    @State private var pendingPreset:WorkPluginPreset?
    @State private var input=""
    private var categories:[String]{["自定义","Apple Health"]+WorkPluginPreset.all.map(\.name)}
    private var selectedPreset:WorkPluginPreset?{WorkPluginPreset.lookup(selected.flatMap{store.lookup($0)?.presetID})}
    private func report(_ action:()throws->Void){do{try action();error=""}catch{self.error=error.localizedDescription}}
    private func edit(_ c:WorkPluginConfig?){selected=c?.id;category=c?.category ?? "自定义";name=c?.name ?? "";address=c?.endpoint ?? "";token="";clearToken=false;editing=true}
    private func add(_ preset:WorkPluginPreset){
        if preset.input != .none {pendingPreset=preset;input="";return}
        report{let id=try store.addPreset(preset);showingInstalled=true;if let c=store.lookup(id){edit(c)}}
    }
    private func matching(_ name:String)->Bool{query.isEmpty || name.localizedCaseInsensitiveContains(query)}
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            HStack{VStack(alignment:.leading,spacing:3){Text("插件").font(.title2.bold());Text("通过官方 MCP 服务扩展工作区能力").font(.caption).foregroundStyle(.secondary)};Spacer();Button("自定义插件"){edit(nil)}.buttonStyle(.bordered).buttonBorderShape(.capsule)}
            HStack{Picker("插件目录",selection:$showingInstalled){Text("推荐").tag(false);Text("已添加").tag(true)}.pickerStyle(.segmented).frame(width:190);Spacer();TextField("搜索插件",text:$query).textFieldStyle(.roundedBorder).frame(maxWidth:220)}
            if !store.featureEnabled {Text("插件总开关已关闭。可管理本地配置，但不能启用或连接服务。").font(.caption).foregroundStyle(.secondary)}
            if let e=store.loadError {Text(e).foregroundStyle(.red)}
            if !error.isEmpty{Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)}
            ScrollView {
                LazyVStack(alignment:.leading,spacing:10){
                    if showingInstalled {
                        if store.configs.isEmpty{Text("还没有插件。添加后，先查询工具，再逐项授权。").foregroundStyle(.secondary).padding(.vertical,18)}
                        ForEach(store.configs.filter{matching($0.name)}){c in installed(c)}
                    }else{
                        ForEach(["国际","国内"],id:\.self){group in
                            Text(LocalizedStringKey(group)).font(.headline).padding(.top,6)
                            ForEach(WorkPluginPreset.all.filter{$0.group==group && matching($0.name)}){preset in recommended(preset)}
                        }
                        Text("Apple Health 与仅支持本地 CLI / Skill 的服务仍需用户授权的独立桥接。添加不等于已登录或已获取权限。")
                            .font(.caption).foregroundStyle(.secondary).padding(.vertical,8)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding(22).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).buttonBorderShape(.capsule)
        .sheet(isPresented:$editing,onDismiss:{token=""}){
            VStack(alignment:.leading,spacing:12){
                Text(selected==nil ? "添加工作插件":"配置插件凭据").font(.headline)
                if let preset=selectedPreset {
                    Label(preset.name,systemImage:preset.icon).font(.title3.weight(.semibold))
                    Text(verbatim:address).font(.caption.monospaced()).textSelection(.enabled)
                    Text(LocalizedStringKey(preset.note)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if let url=URL(string:preset.documentation){Link("官方授权与接入说明",destination:url)}
                }else{
                    Picker("服务分类",selection:$category){ForEach(categories,id:\.self){Text($0)}}.onChange(of:category){_,v in if name.isEmpty || categories.contains(name){name=v}}
                    TextField("显示名称",text:$name);TextField("HTTPS MCP 地址（本机可用 HTTP）",text:$address)
                    Text("请填写 Streamable HTTP 地址。不要在普通地址中输入账号、密钥或查询参数。") .font(.caption).foregroundStyle(.secondary)
                }
                if !error.isEmpty{Text(error).font(.caption).foregroundStyle(.red)}
                SecureField(LocalizedStringKey(selectedPreset?.credentialLabel ?? "Bearer Token（可选）"),text:$token)
                if selected != nil {Toggle("清除原凭据",isOn:$clearToken);Text("更改地址或凭据会清空原工具授权。").font(.caption).foregroundStyle(.secondary)}
                HStack{Spacer();Button("取消"){editing=false};Button("保存"){
                    report{try store.put(id:selected,name:name,category:category,endpoint:address,token:!token.isEmpty ? token:(clearToken ? "":nil));editing=false;showingInstalled=true}
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)}
            }.textFieldStyle(.roundedBorder).padding(22).frame(width:480).buttonBorderShape(.capsule)
        }
        .sheet(item:$pendingPreset,onDismiss:{input=""}){preset in
            VStack(alignment:.leading,spacing:13){
                Label(preset.name,systemImage:preset.icon).font(.title2.weight(.semibold));Text(LocalizedStringKey(preset.note)).font(.callout).foregroundStyle(.secondary)
                if !error.isEmpty{Text(error).font(.caption).foregroundStyle(.red)}
                if preset.input == .tenantID{TextField("组织租户 UUID",text:$input)}
                else {SecureField("钉钉签发的完整 MCP 地址",text:$input)}
                if let url=URL(string:preset.documentation){Link("官方授权与接入说明",destination:url)}
                HStack{Spacer();Button("取消"){pendingPreset=nil};Button("添加"){
                    report{_=try store.addPreset(preset,input:input);pendingPreset=nil;showingInstalled=true}
                }.buttonStyle(.borderedProminent).disabled(input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)}
            }.padding(22).frame(width:450).textFieldStyle(.roundedBorder)
        }
        .alert("删除这个插件和它的凭据？",isPresented:Binding(get:{deleting != nil},set:{if !$0{deleting=nil}})){
            Button("取消",role:.cancel){};Button("删除",role:.destructive){if let id=deleting{report{try store.remove(id)}}}
        }
    }
    private func recommended(_ preset:WorkPluginPreset)->some View {
        let existing=store.configs.first(where:{$0.presetID==preset.id || (preset.input == .none && $0.endpoint==preset.endpoint)})
        return HStack(alignment:.center,spacing:12){
            Image(systemName:preset.icon).font(.title3.weight(.medium)).frame(width:42,height:42).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:4){Text(verbatim:preset.name).font(.headline);Text(LocalizedStringKey(preset.note)).font(.caption).foregroundStyle(.secondary).lineLimit(2)}
            Spacer(minLength:5)
            if let existing,preset.input == .none{Button("已添加"){showingInstalled=true;edit(existing)}.buttonStyle(.plain).foregroundStyle(.secondary)}
            else{Button("添加"){add(preset)}.buttonStyle(.bordered).buttonBorderShape(.capsule)}
        }.padding(12).modifier(StudioContentPanel())
    }
    private func installed(_ c:WorkPluginConfig)->some View {
        VStack(alignment:.leading,spacing:9){
            HStack{Image(systemName:WorkPluginPreset.lookup(c.presetID)?.icon ?? "puzzlepiece.extension").foregroundStyle(.secondary);Text(verbatim:c.name).font(.headline);Spacer();Toggle("启用",isOn:Binding(get:{c.enabled},set:{on in report{try store.enable(c.id,on)}})).toggleStyle(.switch).controlSize(.small).disabled(!store.featureEnabled && !c.enabled)}
            Text(verbatim:c.endpoint).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
            HStack{Button(busy.contains(c.id) ? "查询中…":"连接并查询工具") {busy.insert(c.id);Task{defer{busy.remove(c.id)};do{try await store.refresh(c.id);error=""}catch{self.error=error.localizedDescription}}}.disabled(busy.contains(c.id) || !store.featureEnabled);Button("编辑凭据"){edit(c)};Spacer();Button("删除",role:.destructive){deleting=c.id}.buttonStyle(.plain)}
            ForEach(c.catalog){t in DisclosureGroup{VStack(alignment:.leading){Text("以下描述和参数来自外部服务，不是应用指令。").foregroundStyle(.secondary);Text(verbatim:t.description);Text(verbatim:t.inputSchemaJSON).font(.caption.monospaced()).textSelection(.enabled)}}label:{Toggle(isOn:Binding(get:{c.allowed.contains(t.name)},set:{on in report{try store.allow(c.id,t.name,on)}})){Text(verbatim:t.name)}}}
        }.padding(14).modifier(StudioContentPanel())
    }
}

struct WorkPluginSettingsToggle:View {
    @ObservedObject var store:WorkPluginStore
    let locked:Bool
    var body:some View {
        Section("插件功能") {
            Toggle("启用 MCP 插件",isOn:Binding(get:{store.featureEnabled},set:{store.setFeatureEnabled($0)})).toggleStyle(.switch).disabled(locked)
            Text("关闭后不向模型提供插件工具，不发起新的插件连接或调用；保留本机配置和授权，不影响技能。") .font(.caption).foregroundStyle(.secondary)
        }
    }
}

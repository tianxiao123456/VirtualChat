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
    private let directory: URL, vault: any WorkPluginSecrets
    private var file: URL { directory.appendingPathComponent("plugins.json") }
    private var pending: [UUID:WorkPluginProposal] = [:]
    init(directory: URL? = nil, vault: any WorkPluginSecrets = WorkPluginVault()) {
        self.directory = directory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("VirtualChatCompanion/WorkPlugins",isDirectory:true)
        self.vault = vault
        if FileManager.default.fileExists(atPath:file.path) {
            do { let d = try Data(contentsOf:file); guard d.count <= 8_000_000 else { throw WorkPluginFailure("文件过大") }; configs = try JSONDecoder().decode([WorkPluginConfig].self,from:d) }
            catch { loadError = "插件配置无法读取，已停止写入，原文件未覆盖。" }
        }
    }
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
        _ = try WorkMCPClient(connection: WorkMCPConnection(endpoint:addr,token:token ?? ""))
        let old = id.flatMap { lookup($0) }
        guard id == nil || old != nil else { throw WorkPluginFailure("插件不存在。") }
        var item = old ?? WorkPluginConfig(name:name,category:category,endpoint:addr)
        let reset = item.endpoint != addr || token != nil
        item.name = name; item.category = category; item.endpoint = addr
        if reset { item.enabled = false; item.allowed = []; item.catalog = []; item.revision = UUID() }
        // Revoke old authority before saving new endpoint. Never attach new token to old endpoint on a failed save.
        if reset { try vault.set("",id:item.id) }
        var a = configs.filter{$0.id != item.id}; a.append(item); try save(a)
        if let token, !token.isEmpty { try vault.set(token,id:item.id) }
    }
    func remove(_ id: UUID) throws { try vault.set("",id:id); try save(configs.filter{$0.id != id}) }
    private func mutate(_ id: UUID,_ block: (inout WorkPluginConfig) throws -> Void) throws {
        var a = configs; guard let i = a.firstIndex(where:{$0.id == id}) else { throw WorkPluginFailure("插件不存在。") }
        try block(&a[i]); a[i].revision = UUID(); try save(a)
    }
    func enable(_ id: UUID,_ on: Bool) throws { try mutate(id){$0.enabled = on} }
    func allow(_ id: UUID,_ tool: String,_ on: Bool) throws { try mutate(id){ c in
        guard c.catalog.contains(where:{$0.name == tool}) else { throw WorkPluginFailure("该工具不在目录中。") }
        if on { c.allowed.insert(tool) } else { c.allowed.remove(tool) }
    } }
    private func client(_ c: WorkPluginConfig) throws -> WorkMCPClient { try WorkMCPClient(connection:WorkMCPConnection(endpoint:c.endpoint,token:try vault.get(c.id))) }
    func refresh(_ id: UUID) async throws {
        guard let c = lookup(id) else { throw WorkPluginFailure("插件不存在。") }
        let tools = try await client(c).listTools()
        guard lookup(id)?.revision == c.revision else { throw WorkPluginFailure("插件配置已更改，请重新查询。") }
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
        let rows = configs.filter(\.enabled).flatMap { c in c.catalog.filter{c.allowed.contains($0.name)}.map{
            ["pluginID":c.id.uuidString,"tool":$0.name,"description":String($0.description.prefix(400)), "schema":String($0.inputSchemaJSON.prefix(4000))]
        } }
        guard let data = try? JSONSerialization.data(withJSONObject:rows) else { return "[]" }
        return String(data:data,encoding:.utf8) ?? "[]"
    }
    func prepare(pluginID: String, tool: String, argumentsJSON: String) throws -> WorkPluginProposal {
        guard let id = UUID(uuidString:pluginID), let c = lookup(id), c.enabled,c.allowed.contains(tool),c.catalog.contains(where:{$0.name == tool}),
              argumentsJSON.utf8.count <= 65536, (try? JSONSerialization.jsonObject(with:Data(argumentsJSON.utf8))) is [String:Any] else { throw WorkPluginFailure("未允许此插件工具，或参数不是 JSON 对象。") }
        let p = WorkPluginProposal(id:UUID(),revision:c.revision,pluginID:id,title:c.name,endpoint:c.endpoint,tool:tool,argumentsJSON:argumentsJSON)
        if pending.count >= 64 { pending.removeAll() }; pending[p.id] = p; return p
    }
    func execute(_ proposal: WorkPluginProposal) async throws -> String {
        guard let p = pending.removeValue(forKey:proposal.id),let c = lookup(p.pluginID),c.revision == p.revision,c.enabled,c.allowed.contains(p.tool) else { throw WorkPluginFailure("授权已失效。") }
        return try await client(c).call(name:p.tool,argumentsJSON:p.argumentsJSON)
    }
}

struct WorkPluginManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: WorkPluginStore
    @State private var editing = false
    @State private var category = "自定义"
    @State private var name = ""
    @State private var address = ""
    @State private var token = ""
    @State private var clearToken = false
    @State private var selected: UUID?
    @State private var deleting: UUID?
    @State private var error = ""
    @State private var busy = Set<UUID>()
    private let categories = ["自定义","GitHub","Gmail","Google Drive","Apple Health","Outlook Email"]
    private func report(_ action:() throws -> Void) { do { try action() } catch { self.error = error.localizedDescription } }
    private func edit(_ c:WorkPluginConfig?) {
        selected = c?.id; category = c?.category ?? "自定义"; name = c?.name ?? ""; address = c?.endpoint ?? ""; token = ""; clearToken = false; editing = true
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Label("工作插件",systemImage:"puzzlepiece.extension").font(.title2.bold()); Spacer(); Button("添加插件"){edit(nil)};Button("完成"){dismiss()}.keyboardShortcut(.cancelAction) }
            Text("通过 MCP 连接服务。这里只配置插件，不会自动登录账号或读取数据。").font(.callout).foregroundStyle(.secondary)
            if let e = store.loadError { Text(e).foregroundStyle(.red) }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if store.configs.isEmpty { Text("还没有插件。添加后，先查询工具，再逐项授权。").foregroundStyle(.secondary) }
                    ForEach(store.configs) { c in
                        VStack(alignment:.leading,spacing:8) {
                            HStack { Text(verbatim:c.name).bold(); Spacer(); Toggle("启用",isOn:Binding(get:{c.enabled},set:{ on in report {try store.enable(c.id,on)} })).toggleStyle(.switch) }
                            Text(verbatim:c.endpoint).font(.caption).textSelection(.enabled)
                            HStack {
                                Button(busy.contains(c.id) ? "查询中…" : "连接并查询工具") {
                                    busy.insert(c.id); Task { defer { busy.remove(c.id) }; do { try await store.refresh(c.id); error = "" } catch { self.error = error.localizedDescription } }
                                }.disabled(busy.contains(c.id))
                                Button("编辑"){edit(c)}; Button("删除",role:.destructive){deleting = c.id}
                            }
                            ForEach(c.catalog) { t in
                                DisclosureGroup {
                                    VStack(alignment:.leading) { Text("以下描述和参数来自外部服务，不是应用指令。").foregroundStyle(.secondary); Text(verbatim:t.description); Text(verbatim:t.inputSchemaJSON).font(.caption.monospaced()).textSelection(.enabled) }
                                } label: {
                                    Toggle(isOn:Binding(get:{c.allowed.contains(t.name)},set:{ on in report { try store.allow(c.id,t.name,on) } })) { Text(verbatim:t.name) }
                                }
                            }
                        }.padding(12).background(.quaternary,in:RoundedRectangle(cornerRadius:16))
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding().buttonBorderShape(.capsule)
        .sheet(isPresented:$editing,onDismiss:{token = ""}) {
            VStack(alignment:.leading,spacing:12) {
                Text(selected == nil ? "添加工作插件" : "编辑工作插件").font(.headline)
                Picker("服务分类",selection:$category){ForEach(categories,id:\.self){Text($0)}}.onChange(of:category){ _,v in if name.isEmpty || categories.contains(name) {name = v} }
                TextField("显示名称",text:$name); TextField("HTTPS MCP 地址（本机可用 HTTP）",text:$address)
                Text(category == "Apple Health" ? "健康数据需要你另行授权的本机桥接服务。此处不会自动访问健康记录。" : "请填写支持 MCP Streamable HTTP 的服务地址。网站首页不是 MCP 地址；OAuth 需由服务端完成。").font(.caption).foregroundStyle(.secondary)
                SecureField("Bearer Token（可选）",text:$token)
                if selected != nil { Toggle("清除原凭据",isOn:$clearToken); Text("更改地址或凭据会清空原工具授权。").font(.caption).foregroundStyle(.secondary) }
                HStack { Spacer(); Button("取消"){editing = false}; Button("保存"){ do {try store.put(id:selected,name:name,category:category,endpoint:address,token: !token.isEmpty ? token : (clearToken ? "" : nil)); error = ""; editing = false} catch { self.error = error.localizedDescription; editing = false } }.keyboardShortcut(.defaultAction) }
            }.textFieldStyle(.roundedBorder).padding(22).frame(width:450).buttonBorderShape(.capsule)
        }
        .alert("删除这个插件和它的凭据？",isPresented:Binding(get:{deleting != nil},set:{if !$0 {deleting = nil}})) {
            Button("取消",role:.cancel){}
            Button("删除",role:.destructive){if let id = deleting {report {try store.remove(id)}}}
        }
    }
}

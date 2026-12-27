import SwiftUI

/// Insert after the manual URL / model / key fields in SettingsCard.
/// Never reads/writes the Keychain itself: settings Save/Cancel owns that.
struct APIConnectionPanel: View {
    @Binding var base: String
    @Binding var modelID: String
    @Binding var key: String
    var onModels:([String])->Void = {_ in}
    @State private var models = [String]()
    @State private var modelSearch = ""
    @State private var status = ""
    @State private var succeeded = false
    @State private var operation: UUID?
    @State private var testingChat = false
    @State private var work: Task<Void,Never>?
    @State private var askTest = false
    @State private var showCatalog = false

    private var selectedPreset: APIProviderPreset? {
        APIProviderPreset.choices.first {
            !APIExtras.credentialDestinationChanged(from:base,to:$0.baseURL)
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("服务商预设")
                Spacer()
                Menu {
                    ForEach(APIProviderPreset.choices) { preset in
                        Button(preset.name) { apply(preset) }
                    }
                } label: {
                    Text(selectedPreset?.name ?? "自定义地址")
                }
                .disabled(operation != nil)
                .accessibilityLabel("选择 API 服务商预设")
            }
            if let selectedPreset {
                Link("服务商接口文档",destination:selectedPreset.documentation)
                    .font(.caption)
                if selectedPreset.id.hasPrefix("qwen"){
                    Text("地区密钥需匹配；如控制台提供工作空间专属地址，可直接替换 Base URL。").font(.caption).foregroundStyle(.secondary)
                }else if selectedPreset.id=="hunyuan-legacy"{
                    Text("腾讯原混元平台正在迁移；新开通建议选择 TokenHub。").font(.caption).foregroundStyle(.secondary)
                }else if selectedPreset.id=="anthropic-compatible"{
                    Text("Claude 官方兼容层可能忽略推理强度；推荐原生 Messages 预设。").font(.caption).foregroundStyle(.secondary)
                }else if selectedPreset.id=="anthropic"{
                    Text("原生 Messages 接口；使用 Claude Console 的开发者 API Key。").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing:10) {
                Button {
                    fetchModels()
                } label: {
                    Label("获取模型列表",systemImage:"list.bullet.rectangle")
                }
                .disabled(operation != nil || base.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Button {
                    askTest = true
                } label: {
                    Label("测试对话连接",systemImage:"checkmark.circle")
                }
                .disabled(operation != nil || modelID.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || base.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                if operation != nil {
                    ProgressView().controlSize(.small)
                    Button("取消") { cancelWork() }
                }
            }
            if !models.isEmpty {
                HStack {
                    Text("已获取 \(models.count) 个模型").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("选择模型…") { modelSearch=""; showCatalog=true }
                        .popover(isPresented:$showCatalog) {
                            VStack(alignment:.leading,spacing:10) {
                                Text("选择服务商返回的模型").font(.headline)
                                TextField("搜索模型 ID",text:$modelSearch)
                                    .textFieldStyle(.roundedBorder)
                                List {
                                    ForEach(models.filter { modelSearch.isEmpty || $0.localizedCaseInsensitiveContains(modelSearch) },id:\.self) { id in
                                        Button {
                                            modelID=id
                                            showCatalog=false
                                        } label: {
                                            HStack {
                                                Text(id).font(.system(.body,design:.monospaced))
                                                Spacer()
                                                if modelID == id { Image(systemName:"checkmark") }
                                            }.contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                    }
                                }.listStyle(.plain)
                                Text("列表可能含非聊天模型；可用连接测试确认。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(14).frame(width:370,height:330)
                        }
                }
            }
            if !status.isEmpty {
                Label(status,systemImage:succeeded ? "checkmark.circle.fill" : "info.circle")
                    .font(.caption)
                    .foregroundStyle(succeeded ? Color.green : Color.secondary)
                    .fixedSize(horizontal:false,vertical:true)
            }
            Text("预设仅填入地址；换地址需重新输入 Key。获取列表会向当前地址发送 Key；测试对话需用户确认，可能消耗额度，不上传聊天记录或人设。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
        }
        .onChange(of:base) { old,new in
            guard APIExtras.credentialDestinationChanged(from:old,to:new) else { return }
            // The settings form's synchronous Base URL setter clears the
            // old key/model before the destination changes. Do not erase
            // newly typed credentials from an asynchronous onChange.
            cancelWork(clearStatus:true)
            models=[]; showCatalog=false
        }
        .onChange(of:key) { _,_ in
            cancelWork(clearStatus:true); models=[]; showCatalog=false
        }
        .onChange(of:modelID) { _,_ in
            if testingChat { cancelWork(clearStatus:true) }
            else if status.hasPrefix("连接测试通过") { status=""; succeeded=false }
        }
        .onDisappear { cancelWork(clearStatus:true) }
        .confirmationDialog("进行一次 API 测试？",isPresented:$askTest,titleVisibility:.visible) {
            Button("发送测试请求") { testChat() }
            Button("取消",role:.cancel) {}
        } message: {
            Text("将使用当前 API 地址、Key 和模型发送固定测试短句。可能消耗少量服务商额度；不会发送任何聊天记录或自定义人设。")
        }
    }

    private func apply(_ preset: APIProviderPreset) {
        let changed=APIExtras.credentialDestinationChanged(from:base,to:preset.baseURL)
        if changed {
            key=""; modelID=""; models=[]
            cancelWork(clearStatus:true)
        }
        base=preset.baseURL
    }

    private func cancelWork(clearStatus: Bool = false) {
        let active = operation != nil
        operation=nil; work?.cancel(); work=nil; testingChat=false
        if clearStatus { status="" }
        else if active { status="请求已取消。"; succeeded=false }
    }

    private func fetchModels() {
        cancelWork(clearStatus:true)
        models=[]
        let id=UUID(), requestBase=base, requestKey=key
        operation=id; status="正在获取模型列表…"; succeeded=false
        work=Task { @MainActor in
            do {
                let results=try await APIExtras.models(base:requestBase,apiKey:requestKey)
                guard !Task.isCancelled,operation == id,
                      !APIExtras.credentialDestinationChanged(from:requestBase,to:base),
                      requestKey == key else { return }
                models=results; onModels(results); succeeded=true
                status=results.isEmpty ? "服务已响应，但没有返回可用模型。请检查账号或本机模型。" : "已获取模型列表。请选择需要的模型。"
            } catch {
                guard !Task.isCancelled,operation == id else { return }
                status=error.localizedDescription; succeeded=false
            }
            if operation == id { operation=nil; work=nil }
        }
    }

    private func testChat() {
        cancelWork(clearStatus:true)
        let id=UUID(), requestBase=base, requestKey=key, requestModel=modelID
        operation=id; testingChat=true; status="正在测试对话连接…"; succeeded=false
        work=Task { @MainActor in
            do {
                try await APIExtras.testChat(base:requestBase,modelID:requestModel,apiKey:requestKey)
                guard !Task.isCancelled,operation == id,
                      !APIExtras.credentialDestinationChanged(from:requestBase,to:base),
                      requestKey == key,requestModel == modelID else {
                    if operation == id { operation=nil; work=nil;testingChat=false;status="测试配置已改变，请重新测试。" }
                    return
                }
                status="连接测试通过；当前模型返回了有效文字。"; succeeded=true
            } catch {
                guard !Task.isCancelled,operation == id else { return }
                status=error.localizedDescription; succeeded=false
            }
            if operation == id { operation=nil; work=nil; testingChat=false }
        }
    }
}

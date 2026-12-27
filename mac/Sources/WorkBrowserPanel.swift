import AppKit
import SwiftUI

@MainActor
struct WorkBrowserPanel: View {
    @ObservedObject var browser: WorkChrome
    var embedded = false
    var autoStart = false
    var locked = false
    var onClose: (() -> Void)? = nil
    @State private var attemptedStart = false
    @State private var panelVisible=false
    @State private var panelID=UUID()
    @State private var needsAppearanceSync=false
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var image: NSImage?
    @State private var page = ""
    @State private var el = ""
    @State private var input = ""
    @State private var issue = ""
    @State private var busy = false
    @State private var ticket = UUID()
    @State private var action: Task<Void, Never>?

    static func destination(_ raw: String) -> (query: Bool, value: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("://") || (URLComponents(string: text)?.scheme != nil && !text.contains(" ")) { return (false,text) }
        if !text.contains(where: { $0.isWhitespace }), let c = URLComponents(string: "https://" + text), let host = c.host, host.contains(".") {
            return (false,"https://" + text)
        }
        return (true,text)
    }
    struct Control: Identifiable {
        let id: String, kind: String, label: String
    }
    static func controls(_ text: String) -> [Control] {
        text.components(separatedBy: .newlines).compactMap { line in
            guard line.first == "[", let close = line.firstIndex(of: "]") else { return nil }
            let id = String(line[line.index(after: line.startIndex)..<close])
            guard id.range(of: #"^[A-Za-z0-9]+-[0-9]+$"#, options: .regularExpression) != nil else { return nil }
            let pair = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces).components(separatedBy: " · ")
            guard pair.count >= 2, ["link","search"].contains(pair[0]) else { return nil }
            return Control(id: id, kind: pair[0], label: pair.dropFirst().joined(separator: " · "))
        }
    }
    private func run(_ op: @escaping @MainActor () async throws -> Void) {
        guard !busy, !locked, !browser.operationActive, panelVisible else { return }
        let id = UUID()
        ticket = id; busy = true; issue = ""; el = ""; input = ""
        action = Task { @MainActor in
            defer { if ticket == id { busy = false; action = nil } }
            do {
                try await op()
                guard ticket == id, browser.isRunning, panelVisible else { return }
                image = nil; page = ""
                if browser.currentURL.isEmpty || browser.currentURL == "about:blank" {
                    address = ""; page = "输入网址或搜索词开始浏览。"; return
                }
                let snapshot = try await browser.snapshot()
                guard ticket == id, panelVisible else { return }
                page = snapshot
                address = browser.currentURL
                let bytes = try await browser.screenshot()
                guard ticket == id, panelVisible else { return }
                image = NSImage(data: bytes)
                if image == nil { issue = "未能显示页面截图。仍可使用页面控件。" }
            } catch { if ticket == id && panelVisible { issue = error.localizedDescription } }
        }
    }
    private func stop() {
        ticket = UUID(); action?.cancel(); action = nil
        browser.stop(); busy = false; image = nil; page = ""; address = ""; el = ""; input = ""; issue = ""
    }
    private func go() {
        let d = Self.destination(address)
        guard !d.value.isEmpty else { return }
        run { if d.query { try await browser.search(query: d.value) } else { try await browser.navigate(url: d.value) } }
    }
    private func pill(_ name: String, _ icon: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Label(name, systemImage: icon) }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
    }
    private func firstAppearance() {
        if browser.operationActive {needsAppearanceSync=true}
        else if browser.isRunning { run {} }
        else if autoStart && (!attemptedStart || browser.releasedForIdle) {
            attemptedStart = true
            run { try await browser.start() }
        }
    }
    private func icon(_ name: String, _ symbol: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: symbol).frame(minWidth: 18) }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).help(Text(LocalizedStringKey(name))).accessibilityLabel(Text(LocalizedStringKey(name)))
    }
    private var preview: some View {
        GeometryReader { geo in
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let image {
                    ScrollView([.horizontal,.vertical]) {
                        Image(nsImage:image).resizable().scaledToFit()
                            .frame(minWidth:geo.size.width, minHeight:geo.size.height)
                            .accessibilityLabel("当前 Chrome 页面截图")
                    }
                } else {
                    VStack(spacing:8) {
                        Image(systemName:"globe").font(.largeTitle).foregroundStyle(.tertiary)
                        Text("输入网址或搜索词开始浏览").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.clipShape(RoundedRectangle(cornerRadius:16))
    }
    private var pageControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text("页面控件").font(.headline); Spacer(); icon("同步", "arrow.triangle.2.circlepath") { run {} } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(Self.controls(page).filter { (try? browser.elementSummary(elementID: $0.id)) != nil }) { entry in
                        Button {
                            if entry.kind == "search" { el = entry.id; input = "" }
                            else { run { try await browser.click(elementID: entry.id) } }
                        } label: {
                            HStack {
                                Image(systemName: entry.kind == "search" ? "text.cursor" : "link")
                                Text(entry.label).lineLimit(2)
                                Spacer()
                                if el == entry.id { Image(systemName: "checkmark") }
                            }.padding(5).contentShape(Rectangle())
                        }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 10))
                    }
                    DisclosureGroup("页面文本和编号") {
                        Text(page).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
            TextField("页面控件编号", text: $el).textFieldStyle(.roundedBorder)
            TextField("输入普通文本（勿填密码）", text: $input).textFieldStyle(.roundedBorder)
            HStack {
                pill("点击控件", "cursorarrow.click") {
                    let selected = el; run { try await browser.click(elementID: selected) }
                }.disabled(el.isEmpty)
                pill("填入", "text.cursor") {
                    let selected = el, value = input; run { try await browser.typeText(elementID: selected, text: value) }
                }.disabled(el.isEmpty || input.isEmpty)
            }
        }.padding(8).disabled(busy || locked)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("工作浏览器", systemImage:"globe").font(embedded ? .headline : .title2.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength:0)
                if busy || browser.operationActive { ProgressView().controlSize(.small) }
                if browser.isRunning || busy { icon("停止浏览器", "stop.fill", stop).disabled(locked) }
                icon("收起", "sidebar.right") { if let onClose { onClose() } else { dismiss() } }
            }
            if browser.isRunning {
                HStack(spacing:6) {
                    icon("后退", "chevron.left") { run { try await browser.back() } }
                    icon("刷新", "arrow.clockwise") { run { try await browser.reload() } }
                    TextField("网址或搜索词", text:$address).textFieldStyle(.roundedBorder).onSubmit(go)
                    icon("前往", "arrow.right", go)
                }.disabled(busy || locked)
                HStack {
                    Picker("搜索引擎",selection:$browser.searchEngine){ForEach(WorkSearchEngine.allCases){Text($0.displayName).tag($0)}}.labelsHidden().frame(width:116).help("选择发送搜索查询的服务")
                    Spacer(minLength:0)
                    Text(LocalizedStringKey(browser.runtimeDescription.isEmpty ? "独立临时会话" : browser.runtimeDescription))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(Text(LocalizedStringKey(browser.runtimeDescription)))
                }.disabled(busy || locked)
                if embedded {
                    VSplitView {
                        preview.frame(minHeight:130,idealHeight:280)
                        pageControls.frame(minHeight:180,idealHeight:240)
                    }
                } else {
                    HSplitView {
                        preview.frame(minWidth:285)
                        pageControls.frame(minWidth:255,idealWidth:300)
                    }
                }
                Text(LocalizedStringKey(locked ? "工作任务进行中；完成后可同步页面。" : "收起保留会话，停止清理临时数据；登录、支付请使用自己的浏览器。")).font(.caption).foregroundStyle(.secondary)
            } else {
                Spacer()
                VStack(spacing: 14) {
                    Image(systemName: "globe").font(.system(size: 44)).foregroundStyle(.tint)
                    Text("独立浏览器内核").font(.title3.weight(.semibold))
                    Text("不读取日常浏览器的登录状态。手动浏览不会自动把网页发送给模型。").foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if browser.releasedForIdle { Text("空白浏览器闲置后已释放，可随时重新启动。").font(.caption).foregroundStyle(.secondary) }
                    if busy { Text("正在启动独立 Chrome…").font(.caption).foregroundStyle(.secondary) }
                    else { pill("启动浏览器", "play.fill") { run { try await browser.start() } }.disabled(locked) }
                }.frame(maxWidth: .infinity)
                Spacer()
            }
            if !browser.lightweightEngineInstalled {
                VStack(alignment:.leading,spacing:5){
                    Label("轻量内核尚未安装",systemImage:"info.circle").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text("安装轻量内核后，停止并重新启动浏览器即可切换。").font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if let official=URL(string:WorkChrome.runtimeInstallURL){Link("查看官方安装资源",destination:official).font(.caption)}
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).textSelection(.enabled).font(.callout) }
        }.padding(embedded ? 12 : 20)
        .frame(minWidth:embedded ? 310 : 740, idealWidth:embedded ? 430 : 900, minHeight:embedded ? 360 : 470, idealHeight:620)
        .onAppear{panelVisible=true;browser.panelDidAppear(panelID);firstAppearance()}
        .onDisappear{
            panelVisible=false;needsAppearanceSync=false;browser.panelDidDisappear(panelID)
            // A decoded screenshot can be several megabytes. Hidden browser
            // panels do not capture or keep one, and never cancel active work.
            image=nil;page=""
        }
        .onChange(of:browser.operationActive){_,active in
            if !active && needsAppearanceSync && panelVisible && !busy && !locked && browser.isRunning{
                needsAppearanceSync=false;run {}
            }
        }
        .onChange(of:locked){_,locked in
            if !locked && needsAppearanceSync && panelVisible && !busy && !browser.operationActive && browser.isRunning{
                needsAppearanceSync=false;run {}
            }
        }
        .onChange(of:browser.isRunning) { _,running in
            if !running && !busy { image = nil; page = ""; address = ""; el = ""; input = "" }
        }
    }
}

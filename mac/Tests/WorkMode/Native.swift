import AppKit
import Foundation

// Opt-in only. A local scripted provider drives the real work-mode approval
// flow. Do not request permission, open an existing document or use the network.
private struct CheckFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@main struct NativeWorkCheck {
    static func feedback(_ message: String) throws -> String {
        guard let line = message.split(separator: "\n").last,
              let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String:String],
              let value = json["untrusted_data"] else { throw CheckFailure("Missing tool feedback") }
        return value
    }

    static func element(_ line: Substring) throws -> String {
        guard let open = line.firstIndex(of: "["), let close = line.firstIndex(of: "]"), open < close else {
            throw CheckFailure("Missing AX element ID")
        }
        return String(line[line.index(after: open)..<close])
    }

    @MainActor static func checkCallReader(target: WorkAppTarget, work: WorkComputer) async throws {
        let call = CallComputerCoordinator(approvalTimeout: .seconds(5))
        call.setEnabled(true)
        defer { call.setEnabled(false) }
        guard call.state.trusted && work.isTrusted, call.state.selected == nil, work.selected == target else {
            throw CheckFailure("Call must share trust but not inherit the work target")
        }
        try call.select(target)
        let task = Task {
            try await call.execute(.snapshot, expected: target, endpoint: URL(string: "https://fixture.invalid")!)
        }
        defer { task.cancel() }
        for title in ["读取本机应用控件", "确认发送控件快照"] {
            for _ in 0..<100 where call.state.approval == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let pending = call.state.approval, pending.title == title else {
                throw CheckFailure("Missing independent call approval")
            }
            call.approve(pending.id)
        }
        guard case .feedback(let payload) = try await task.value,
              try feedback(payload).contains("AXButton"), work.selected == target else {
            throw CheckFailure("Missing call snapshot or changed work selection")
        }
        print("PASS native call coordinator, separate target and two approvals, calculator snapshot retained locally")
    }

    @MainActor static func check(editor: Bool, folder: URL) async throws {
        let name = editor ? "TextEdit" : "Calculator"
        let bundleID = editor ? "com.apple.TextEdit" : "com.apple.calculator"
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
            throw CheckFailure("\(name) already running. Leaving it untouched.")
        }
        let marker = "VC-fixture-" + UUID().uuidString
        let file = folder.appendingPathComponent(marker + ".txt")
        let url = URL(fileURLWithPath: "/System/Applications/\(name).app")
        let launch = NSWorkspace.OpenConfiguration()
        launch.arguments = ["-ApplePersistenceIgnoreState", "YES"]
        launch.activates = false
        launch.createsNewApplicationInstance = true
        let app: NSRunningApplication
        if editor {
            try Data(marker.utf8).write(to: file, options: .withoutOverwriting)
            app = try await NSWorkspace.shared.open([file], withApplicationAt: url, configuration: launch)
        } else {
            app = try await NSWorkspace.shared.openApplication(at: url, configuration: launch)
        }
        defer { app.terminate() }
        try await Task.sleep(for: .seconds(2))
        let work = WorkComputer()
        let target = try work.resolveTarget(bundleID: bundleID)
        guard target.id == app.processIdentifier, app.bundleURL?.standardizedFileURL.path == url.path else {
            throw CheckFailure("Unexpected target")
        }
        let suite = "VirtualChat.NativeWorkCheck." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var step = 0
        var verified = false
        let model = WorkModeModel(archiveURL: folder.appendingPathComponent(name + ".json"),
            personaURL: folder.appendingPathComponent(name + "-persona.json"), sessionDefaults: defaults,
            computer: work, provider: { _,_,messages,_ in
                step += 1
                if step == 1 { return #"{"type":"tool","name":"computer_select","bundleID":"\#(bundleID)"}"# }
                guard work.selected == target else { throw CheckFailure("App selection changed") }
                if step.isMultiple(of: 2) {
                    if step > 2 { try await Task.sleep(for: .milliseconds(500)) }
                    return #"{"type":"tool","name":"computer_snapshot"}"#
                }
                let result = try feedback(messages.last?.content ?? "")
                let lines = result.split(separator: "\n")
                if editor {
                    let old = step == 5 ? marker + "-edited" : marker
                    guard let field = lines.first(where: { $0.contains("AXTextArea") && $0.contains("value=\"\(old)\"") && $0.contains("可请求替换文档正文") }) else {
                        throw CheckFailure("Synthetic document not found as editable text")
                    }
                    if step < 7 {
                        let id = try element(field)
                        let new = step == 3 ? marker + "-edited" : marker
                        return #"{"type":"tool","name":"computer_set_text","element":"\#(id)","text":"\#(new)"}"#
                    }
                } else {
                    let expected = step == 5 ? "7" : "0"
                    guard lines.contains(where: { ($0.contains("AXStaticText") || $0.contains("AXTextField")) && $0.contains("value=\"\(expected)\"") }) else {
                        throw CheckFailure("Did not see expected calculator display at step \(step)")
                    }
                    if step < 7 {
                        let labels = step == 3 ? ["7"] : ["清除","全部清除","Clear","All Clear","C","AC"]
                        guard let button = lines.first(where: { line in
                            line.contains("AXButton") && line.contains("可请求点击") && labels.contains { line.contains("=\"\($0)\"") }
                        }) else { throw CheckFailure("Missing digit or clear button") }
                        let id = try element(button)
                        return #"{"type":"tool","name":"computer_press","element":"\#(id)"}"#
                    }
                }
                verified = true
                return #"{"type":"final","text":"Fixture complete"}"#
            })
        model.draft = "Local integration check"
        model.start(settings: APISettings(baseURL: "http://127.0.0.1:1/v1", model: "fixture"), originalPersona: "fixture", testKey: "")
        let action = editor ? "在应用中填入文字" : "操作应用控件"
        let expected = ["选择目标应用","读取应用的可访问性控件","确认发送工具结果"] +
            Array(repeating: [action,"读取应用的可访问性控件","确认发送工具结果"], count: 2).flatMap { $0 }
        var approvals = 0
        for _ in 0..<600 {
            if !model.running { break }
            if let id = model.pendingApprovalID {
                guard approvals < expected.count, expected[approvals] == model.pendingApprovalTitle,
                      try work.resolveTarget(bundleID: bundleID) == target else { throw CheckFailure("Unexpected proposal") }
                approvals += 1
                model.approve(id)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard !model.running, verified, approvals == expected.count, model.messages.last?.content == "Fixture complete",
              !model.messages.contains(where: { $0.content.contains(marker) || $0.content.contains("AXButton") }) else {
            throw CheckFailure("\(name), step \(step), approvals \(approvals): \(model.status)")
        }
        print("PASS native work mode \(name), \(approvals) approvals, " + (editor ? "temporary document replaced, verified and restored" : "display 0 → 7 → 0 verified"))
        if !editor { try await checkCallReader(target:target, work:work) }
    }

    @MainActor static func main() async {
        _ = NSApplication.shared
        guard WorkComputer().isTrusted else { print("SKIP: test host has no accessibility permission"); exit(2) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes:[.posixPermissions:0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            var issues = [String]()
            for editor in [false,true] {
                do { try await check(editor:editor, folder:folder) }
                catch { issues.append(error.localizedDescription) }
            }
            if !issues.isEmpty { throw CheckFailure(issues.joined(separator: "\n")) }
        } catch { print("FAILED",error.localizedDescription); exit(1) }
    }
}

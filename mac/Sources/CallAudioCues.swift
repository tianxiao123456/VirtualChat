import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum RingVolume {
    static let key="studio.call.ringVolume.v1"
    static func load(inheriting old:Float,defaults:UserDefaults = .standard)->Float {
        if let number=defaults.object(forKey:key) as? NSNumber,number.floatValue.isFinite {
            return max(0,min(1,number.floatValue))
        }
        let value=old.isFinite ? max(0,min(1,old)):1
        defaults.set(value,forKey:key)
        return value
    }
}

private struct RingtoneError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

/// Only an explicitly selected local file is imported. The preferred title
/// alone is not an audio asset. Imported audio is never sent to an API.
enum CallRingtoneChoice: String, CaseIterable, Sendable {
    case preferred, standard, custom
    static let preferenceKey = "studio.call.ringtone.choice.v1"
    static let preferredTitle = "默认电话铃声"
}

struct StoredCallRingtone: Codable, Equatable {
    let title: String
    let bytes: Data
}

struct CallRingtoneStore {
    static let maxBytes = 32 * 1024 * 1024
    let directory: URL
    let defaults: UserDefaults
    init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.directory = directory ?? support
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "org.virtualchat.app.unbundled", isDirectory: true)
            .appendingPathComponent("CallRingtones", isDirectory: true)
        self.defaults = defaults
    }

    var choice: CallRingtoneChoice {
        CallRingtoneChoice(rawValue: defaults.string(forKey: CallRingtoneChoice.preferenceKey) ?? "") ?? .preferred
    }

    func select(_ choice: CallRingtoneChoice) {
        defaults.set(choice.rawValue, forKey: CallRingtoneChoice.preferenceKey)
    }

    private func file(_ slot: CallRingtoneChoice) -> URL? {
        guard slot != .standard else { return nil }
        return directory.appendingPathComponent(slot.rawValue + ".plist", isDirectory: false)
    }

    private func validateDirectory(create: Bool) throws {
        let fm = FileManager.default
        if create {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let value = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard value.isDirectory == true, value.isSymbolicLink != true,
              directory.standardizedFileURL.resolvingSymlinksInPath().path == directory.standardizedFileURL.path
        else { throw RingtoneError("铃声存储位置不可用。") }
    }

    private func boundedData(_ url: URL, limit: Int) throws -> Data {
        guard url.isFileURL else { throw RingtoneError("请选本地音频文件。") }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= limit
        else { throw RingtoneError("请选择不超过 32 MB 的普通音频文件。") }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), data.count > 0, data.count <= limit
        else { throw RingtoneError("音频文件不可读，或文件过大。") }
        return data
    }

    @MainActor private func validateAudio(_ data: Data) throws {
        guard data.count > 0, data.count <= Self.maxBytes,
              let player = try? AVAudioPlayer(data: data), player.duration.isFinite,
              player.duration >= 0.12, player.duration <= 900, (1...2).contains(player.numberOfChannels)
        else { throw RingtoneError("请选择可播放的单声道或双声道本地音频（最长 15 分钟）。") }
    }

    /// Decoding is bounded, and private storage is never included in Resources.
    func record(_ slot: CallRingtoneChoice) -> StoredCallRingtone? {
        guard let url = file(slot) else { return nil }
        do {
            try validateDirectory(create: false)
            let data = try boundedData(url, limit: Self.maxBytes + 256 * 1024)
            let record = try PropertyListDecoder().decode(StoredCallRingtone.self, from: data)
            guard record.title.count > 0, record.title.count <= 180,
                  record.bytes.count > 0, record.bytes.count <= Self.maxBytes else { return nil }
            return record
        } catch { return nil }
    }

    @MainActor func importAudio(_ url: URL, to slot: CallRingtoneChoice) throws {
        guard let target = file(slot), ["wav", "mp3", "m4a", "aac", "aif", "aiff", "caf"].contains(url.pathExtension.lowercased())
        else { throw RingtoneError("支持 WAV、MP3、M4A、AAC、AIFF 和 CAF 文件。") }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let audio = try boundedData(url, limit: Self.maxBytes)
        try validateAudio(audio)
        try validateDirectory(create: true)
        if FileManager.default.fileExists(atPath: target.path) {
            let value = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard value.isRegularFile == true, value.isSymbolicLink != true else {
                throw RingtoneError("已保存的铃声文件位置异常。")
            }
        }
        let name = String(url.lastPathComponent.prefix(180))
        let record = StoredCallRingtone(title: name, bytes: audio)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(record).write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        select(slot)
    }
}

/// Single-owner audio coordinator; no system-volume changes or overlapping
/// ring/cue playback. A generation token prevents cancelled dialing transitions
/// from restarting the ring after connection, hangup, or a new call.
@MainActor final class CallAudioCues: ObservableObject {
    private let store: CallRingtoneStore
    private let assetDirectory: URL?
    private var player: AVAudioPlayer?
    private var previewGain:Float=1
    private var pending: Task<Void, Never>?
    private var token = UUID()
    static let connectedDuration: TimeInterval = 0.27

    init(store: CallRingtoneStore = CallRingtoneStore(), assetDirectory: URL? = nil) {
        self.store = store
        self.assetDirectory = assetDirectory
    }

    private func play(asset: String, volume: Float, loop: Bool = false) -> TimeInterval? {
        let url = assetDirectory?.appendingPathComponent(asset + ".wav")
            ?? Bundle.main.resourceURL?.appendingPathComponent("CallSounds/" + asset + ".wav")
        guard let url, let next = try? AVAudioPlayer(contentsOf: url) else { return nil }
        return start(next, volume: volume, loop: loop) ? next.duration : nil
    }

    private func start(_ next: AVAudioPlayer, volume: Float, loop: Bool) -> Bool {
        guard volume.isFinite && volume > 0 else { return false }
        player?.stop()
        next.numberOfLoops = loop ? -1 : 0
        next.volume = max(0, min(1, volume))
        next.prepareToPlay()
        guard next.play() else { return false }
        player = next
        return true
    }

    private func playRingtone(volume: Float, loop: Bool) {
        previewGain=1
        let choice = store.choice
        if choice != .standard, let rec = store.record(choice),
           let next = try? AVAudioPlayer(data: rec.bytes), start(next, volume: volume * 0.82, loop: loop) {
            previewGain=0.82
            return
        }
        // If no authorized copy of the preferred song has been supplied, use
        // the included, CC0 conventional telephone ringback, not another song.
        _ = play(asset: "ringback", volume: volume, loop: loop)
    }

    func beginDialing(volume: Float) {
        stop()
        guard volume.isFinite && volume > 0 else { return }
        let owned = token
        let duration = play(asset: "dial", volume: volume) ?? 0
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            guard let self, !Task.isCancelled, owned == self.token else { return }
            self.pending = nil
            self.playRingtone(volume: volume, loop: true)
        }
    }

    func connected(volume: Float) {
        stop()
        _ = play(asset: "connected", volume: volume)
    }

    func hungUp(volume: Float) {
        stop()
        _ = play(asset: "hangup", volume: volume)
    }

    func stop() {
        token = UUID()
        pending?.cancel()
        pending = nil
        player?.stop()
        player = nil
    }

    /// Preview for at most eight seconds without looping. Settings disappear
    /// also stop the preview. It never competes with the call coordinator.
    func preview(volume: Float) {
        stop()
        let owned = token
        playRingtone(volume: volume, loop: false)
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self, owned == self.token, !Task.isCancelled else { return }
            self.stop()
        }
    }

    func updatePreviewVolume(_ value:Float) {
        guard value.isFinite else{return}
        player?.volume=max(0,min(1,value))*previewGain
    }
    var isPlaying: Bool { player?.isPlaying == true }
}

struct CallRingtoneSettingsView: View {
    @Binding var ringVolume:Double
    private var volume:Float{Float(ringVolume)}
    @AppStorage(CallRingtoneChoice.preferenceKey) private var raw = CallRingtoneChoice.preferred.rawValue
    @State private var preferredName: String?
    @State private var customName: String?
    @State private var error = ""
    @StateObject private var preview = CallAudioCues()
    private let store = CallRingtoneStore()

    var body: some View {
        Section("语音通话铃声") {
            HStack {
                Label("铃声音量",systemImage:volume==0 ? "bell.slash":"bell")
                Slider(value:$ringVolume,in:0...1,step:0.01)
                    .accessibilityLabel("铃声音量")
                    .onChange(of:volume){_,value in preview.updatePreviewVolume(value)}
                Text("\(Int((ringVolume*100).rounded()))%").font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary).frame(width:48,alignment:.trailing)
            }
            Picker("拨打等待铃声", selection: Binding(get: { raw }, set: { value in
                preview.stop()
                raw = value
                if let choice = CallRingtoneChoice(rawValue: value) { store.select(choice) }
            })) {
                Text("默认 · " + CallRingtoneChoice.preferredTitle).tag(CallRingtoneChoice.preferred.rawValue)
                Text("内置电话回铃音").tag(CallRingtoneChoice.standard.rawValue)
                Text("自定义铃声").tag(CallRingtoneChoice.custom.rawValue)
            }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("默认曲目")
                    Text(preferredName ?? "未导入本地音源").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("导入…") { choose(.preferred) }
                    .help("选择你有权使用的本地铃声音频")
            }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("自定义曲目")
                    Text(customName ?? "未选择").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("选择…") { choose(.custom) }
                    .help("选择并保存本地铃声")
            }
            HStack(spacing: 10) {
                Button { preview.preview(volume: volume) } label: { Label("试听", systemImage: "play.fill") }
                    .disabled(volume.isNaN || volume <= 0)
                Button { preview.stop() } label: { Label("停止", systemImage: "stop.fill") }
                Spacer()
            }.buttonStyle(.bordered)
            if (raw == CallRingtoneChoice.preferred.rawValue && preferredName == nil) ||
                (raw == CallRingtoneChoice.custom.rawValue && customName == nil) {
                Text("未导入音源时，使用内置 CC0 回铃音。不会联网下载音乐。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onAppear { reload() }
        .onDisappear { preview.stop() }
    }

    @MainActor private func reload() {
        preferredName = store.record(.preferred)?.title
        customName = store.record(.custom)?.title
    }

    @MainActor private func choose(_ slot: CallRingtoneChoice) {
        preview.stop()
        error = ""
        let panel = NSOpenPanel()
        panel.title = slot == .preferred ? "导入默认曲目的本地音频" : "选择自定义铃声"
        panel.prompt = "导入"
        panel.message = "仅选择你有权使用的本地音频；音源不会上传或打包发布。"
        panel.allowedContentTypes = [.audio]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try store.importAudio(url, to: slot); raw = slot.rawValue; reload() }
        catch { self.error = error.localizedDescription }
    }
}

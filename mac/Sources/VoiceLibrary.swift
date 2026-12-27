import SwiftUI
import AppKit
import Foundation
import AVFoundation

/// Metadata only: the audio data itself is read by the app's shared player when
/// the user explicitly plays an item. No recursive search, downloads or deletion.
struct VoiceLibraryItem: Identifiable, Equatable, Sendable {
    let url: URL
    let modifiedAt: Date
    let duration: TimeInterval
    let size: Int64
    var id: String { url.lastPathComponent }
    var filename: String { url.lastPathComponent }
    var kind: String {
        let n = filename.lowercased()
        if n.hasPrefix("custom-voice") { return "自定义" }
        if n.contains("rvc") { return "RVC" }
        if n.contains("long") || n.contains("joined") { return "长文本" }
        if n.contains("e6") { return "e6" }
        if n.contains("e4") { return "e4" }
        return "WAV"
    }
}
enum VoiceLibraryIndex {
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice/outputs", isDirectory: true)
    }

    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey, .contentModificationDateKey, .fileSizeKey]

    // Never traverse symlinked directories, nor resolve an individual symlink to
    // a file elsewhere. The same check is applied immediately before each action.
    private static func validDirectory(_ directory: URL) -> Bool {
        guard directory.isFileURL,
              let values = try? directory.resourceValues(forKeys: keys),
              values.isDirectory == true,
              values.isSymbolicLink != true else { return false }
        return true
    }

    static func allowedFile(_ candidate: URL, in directory: URL = root) -> Bool {
        guard candidate.isFileURL,
              candidate.pathExtension.lowercased() == "wav",
              candidate.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              !candidate.lastPathComponent.hasPrefix("."),
              validDirectory(directory),
              let values = try? URL(fileURLWithPath: candidate.path).resourceValues(forKeys: keys),
              values.isRegularFile == true, values.isSymbolicLink != true,
              values.isHidden != true, (values.fileSize ?? 0) > 12 else { return false }
        return waveContainer(candidate)
    }

    private static func waveContainer(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 12), header.count == 12 else { return false }
        let prefix = String(decoding: header.prefix(4), as: UTF8.self)
        return ["RIFF", "RF64", "RIFX"].contains(prefix) &&
            String(decoding: header.suffix(4), as: UTF8.self) == "WAVE"
    }

    static func scan(_ directory: URL = root) throws -> [VoiceLibraryItem] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        guard validDirectory(directory) else {
            throw NSError(domain: "VirtualChatVoiceLibrary", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "语音输出路径不是普通文件夹。"])
        }
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants])
        var items: [VoiceLibraryItem] = []
        for file in files {
            if Task.isCancelled { throw CancellationError() }
            guard allowedFile(file, in: directory),
                  let values = try? file.resourceValues(forKeys: keys),
                  let bytes = values.fileSize,
                  let audio = try? AVAudioFile(forReading: file),
                  audio.fileFormat.sampleRate > 0, audio.length > 0 else { continue }
            let duration = Double(audio.length) / audio.fileFormat.sampleRate
            guard duration.isFinite && duration > 0 else { continue }
            items.append(VoiceLibraryItem(url: file, modifiedAt: values.contentModificationDate ?? .distantPast,
                                          duration: duration, size: Int64(bytes)))
        }
        return items.sorted {
            if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
            return $0.filename.localizedStandardCompare($1.filename) == .orderedAscending
        }
    }
}

struct VoiceLibraryView: View {
    var busy: Bool
    var onPlay: (URL) -> Void
    var onExport: (URL) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var entries: [VoiceLibraryItem] = []
    @State private var search = ""
    @State private var onlyFavorites = false
    @State private var oldestFirst = false
    @State private var loading = false
    @State private var refreshID = UUID()
    @State private var failure = ""
    @AppStorage("studio.voiceFavorites.v1") private var favoriteData = Data()

    private var favorites: Set<String> {
        Set((try? JSONDecoder().decode([String].self, from: favoriteData)) ?? [])
    }

    private var results: [VoiceLibraryItem] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let favoriteNames = onlyFavorites ? favorites : []
        var filtered = entries.filter { entry in
            (!onlyFavorites || favoriteNames.contains(entry.filename)) &&
            (needle.isEmpty || entry.filename.localizedCaseInsensitiveContains(needle) || entry.kind.localizedCaseInsensitiveContains(needle))
        }
        if oldestFirst { filtered.reverse() }
        return filtered
    }

    private var accent: Color { StudioTheme.accent(scheme) }

    var body: some View {
        let visible = results
        let favoriteNames = favorites
        return VStack(alignment: .leading, spacing: 18) {
            header
            filters
            if !failure.isEmpty {
                Label(failure, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if loading && entries.isEmpty {
                Spacer()
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在读取本机语音记录…").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity)
                Spacer()
            } else if visible.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 9) {
                        ForEach(visible) { entry in row(entry, saved:favoriteNames.contains(entry.filename)) }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.automatic)
            }

        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(maxWidth: 860, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: refreshID) {
            await reload()
        }
        .onChange(of: busy) { _, nowBusy in
            if !nowBusy { refreshID = UUID() }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 13) {
            Image(systemName: "waveform")
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 49, height: 49)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 15))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("语音记录").font(.system(size: 26, weight: .semibold))
                Text("\(entries.count) 条 · \(Self.time(entries.reduce(0) { $0 + $1.duration }))")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if loading { ProgressView().controlSize(.small) }
            Button {
                refreshID = UUID()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .modifier(StudioActionStyle(prominent: false))
            .accessibilityLabel("刷新语音记录").studioTip("重新读取本机音频")
        }
    }

    private var filters: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("搜文件名或声库", text: $search)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("搜索语音记录")
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索").studioTip("清空搜索")
                }
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)))
            Picker("分类", selection: $onlyFavorites) {
                Text("全部").tag(false)
                Text("收藏").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 124)
            Menu {
                Picker("排序", selection: $oldestFirst) {
                    Text("最新优先").tag(false)
                    Text("最早优先").tag(true)
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .modifier(StudioActionStyle(prominent: false))
            .accessibilityLabel("语音记录排序")
            .studioTip(oldestFirst ? "排序：最早优先" : "排序：最新优先")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: onlyFavorites ? "star" : (search.isEmpty ? "waveform" : "magnifyingglass"))
                .font(.system(size: 35, weight: .light))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(onlyFavorites ? "暂无收藏" : (search.isEmpty ? "还没有语音记录" : "没有找到匹配的语音"))
                .font(.title3.weight(.semibold))
            Spacer()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ entry: VoiceLibraryItem, saved: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                checked(entry, perform: onPlay)
            } label: {
                Image(systemName: "play.fill").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 38, height: 38)
                    .background(accent.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .studioTip("播放语音")
            .accessibilityLabel("播放 \(entry.filename)")
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(entry.filename)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(entry.filename)
                    Text(entry.kind).font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .foregroundStyle(accent)
                        .background(accent.opacity(0.10), in: Capsule())
                }
                HStack(spacing: 9) {
                    Text(entry.modifiedAt, format: .dateTime.year().month().day().hour().minute())
                    Text(Self.time(entry.duration))
                    Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                }
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                toggleFavorite(entry)
            } label: {
                Image(systemName: saved ? "star.fill" : "star")
                    .foregroundStyle(saved ? Color.orange : .secondary)
            }
            .buttonStyle(StudioQuietButtonStyle())
            .studioTip(saved ? "取消收藏" : "收藏")
            .accessibilityLabel(saved ? "取消收藏" : "收藏")
            Button {
                checked(entry, perform: onExport)
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(StudioQuietButtonStyle())
            .disabled(busy)
            .studioTip("导出 WAV")
            .accessibilityLabel("导出 WAV")
            Button {
                checked(entry) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(StudioQuietButtonStyle())
            .studioTip("在 Finder 中显示")
            .accessibilityLabel("在 Finder 中显示")
        }
        .padding(12)
        .modifier(StudioContentPanel())
    }

    private func toggleFavorite(_ entry: VoiceLibraryItem) {
        var next = favorites
        if next.contains(entry.filename) {
            next.remove(entry.filename)
        } else {
            next.insert(entry.filename)
        }
        if let data = try? JSONEncoder().encode(next.sorted()) { favoriteData = data }
    }

    private func checked(_ entry: VoiceLibraryItem, perform: (URL) -> Void) {
        guard VoiceLibraryIndex.allowedFile(entry.url) else {
            failure = "文件已移动或不可访问，请刷新记录。"
            refreshID = UUID()
            return
        }
        perform(entry.url)
    }

    @MainActor private func reload() async {
        loading = true
        failure = ""
        let worker = Task.detached(priority: .utility) { try VoiceLibraryIndex.scan() }
        do {
            let items = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            entries = items
            loading = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
            loading = false
        }
    }

    private static func time(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.rounded()))
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3600 { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
        return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

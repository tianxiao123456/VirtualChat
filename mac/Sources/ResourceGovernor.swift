import Foundation
import Darwin
import SwiftUI

/// One event-driven observer for the whole app. Never evict active work or
/// user-owned data: individual subsystems decide whether their cache is idle.
/// No timer or process scan is needed when the diagnostics disclosure is shut.
@MainActor final class StudioResourceGovernor {
    static let shared = StudioResourceGovernor()
    private var source: DispatchSourceMemoryPressure?
    private var trim: (() -> Void)?
    private var lastTrim: ContinuousClock.Instant?
    private(set) var trimCount = 0

    func bind(_ trim: @escaping () -> Void) {
        self.trim = trim
        guard source == nil else { return }
        let observer = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        observer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.requestTrim() }
        }
        source = observer
        observer.resume()
    }

    func requestTrim(at now: ContinuousClock.Instant = .now) {
        guard let trim else { return }
        // SwiftUI can re-render while a memory pressure event is pending. A
        // burst of notifications must not repeatedly rebuild the same cache.
        if let lastTrim, now - lastTrim < .seconds(2) { return }
        lastTrim = now
        trimCount += 1
        trim()
    }
}

struct StudioProcessUsage: Sendable {
    struct ProcessSample: Sendable {
        let residentBytes: UInt64
        let cpuNanoseconds: UInt64
        let threads: Int
    }
    let samples: [pid_t: ProcessSample]
    let mainPID: pid_t
    let timestamp: ContinuousClock.Instant
    var ownBytes: UInt64 { samples[mainPID]?.residentBytes ?? 0 }
    var childBytes: UInt64 { samples.filter { $0.key != mainPID }.values.reduce(0) { $0 + $1.residentBytes } }
    var threads: Int { samples.values.reduce(0) { $0 + $1.threads } }
    var childCount: Int { max(0, samples.count - (samples[mainPID] == nil ? 0 : 1)) }
    func cpuPercent(since previous: Self?) -> Double? {
        guard let previous, previous.mainPID == mainPID else { return nil }
        let duration = timestamp - previous.timestamp
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        guard seconds > 0 else { return nil }
        let ns = samples.reduce(UInt64(0)) { total, pair in
            guard let old = previous.samples[pair.key], pair.value.cpuNanoseconds >= old.cpuNanoseconds else { return total }
            return total + pair.value.cpuNanoseconds - old.cpuNanoseconds
        }
        return Double(ns) / 1e9 / seconds * 100
    }
    static func capture(mainPID: pid_t = getpid()) -> Self {
        // Read only this application's own process tree, without invoking ps
        // or enumerating unrelated applications. RSS includes shared pages.
        var queue = [mainPID], seen = Set<pid_t>(), samples: [pid_t: ProcessSample] = [:]
        while let pid = queue.popLast(), seen.count < 512 {
            guard pid > 0, seen.insert(pid).inserted else { continue }
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
            samples[pid] = ProcessSample(residentBytes: info.pti_resident_size,
                cpuNanoseconds: info.pti_total_user + info.pti_total_system, threads: Int(info.pti_threadnum))
            var children = [pid_t](repeating: 0, count: 512)
            let used = children.withUnsafeMutableBytes { bytes in
                proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), bytes.baseAddress, Int32(bytes.count))
            }
            if used > 0 {
                queue.append(contentsOf: children.prefix(min(children.count, Int(used) / MemoryLayout<pid_t>.size)).filter { $0 > 0 })
            }
        }
        return Self(samples: samples, mainPID: mainPID, timestamp: .now)
    }
}

struct ResourceUsageSettingsView: View {
    @State private var expanded = false
    @State private var current: StudioProcessUsage?
    @State private var cpu: Double?
    private func mb(_ bytes: UInt64) -> String { String(format:"%.1f MiB", Double(bytes) / 1048576) }

    var body: some View {
        Section {
            DisclosureGroup("资源占用", isExpanded: $expanded) {
                if let current {
                    LabeledContent("主应用 RSS", value: mb(current.ownBytes))
                    LabeledContent("子进程 RSS", value: mb(current.childBytes))
                    LabeledContent("线程 / 子进程", value: "\(current.threads) / \(current.childCount)")
                    LabeledContent("CPU", value: cpu.map { String(format:"%.1f%%", $0) } ?? "—")
                    Text("本机采样；RSS 可能包含共享内存，CPU 按单核百分比估算。关闭此面板即停止采样。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .task(id: expanded) {
                guard expanded else { current = nil; cpu = nil; return }
                var previous: StudioProcessUsage?
                while !Task.isCancelled {
                    let next = await Task.detached(priority: .utility) { StudioProcessUsage.capture() }.value
                    guard !Task.isCancelled else { return }
                    cpu = next.cpuPercent(since: previous)
                    current = next
                    previous = next
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
        }
    }
}

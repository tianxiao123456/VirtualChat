import Foundation
import Darwin
import Security

/// Instance belongs to one serial capture/DSP queue. Never call from audio
/// render callbacks, main actor, or concurrently against the same instance.
/// 16 kHz Float32 mono in/out, each accepted PCM input yields exactly the
/// same count. Native path has fixed 340-sample (~21.25 ms) latency; raw
/// passthrough has zero latency. Reset/discard on mute, stop and new capture.
/// Endpoint logic uses natural pauses (far longer than the fixed delay).
final class CallInputDSP {
    private typealias Create = @convention(c) () -> UnsafeMutableRawPointer?
    private typealias Action = @convention(c) (UnsafeMutableRawPointer) -> Void
    private typealias Query = @convention(c) () -> UInt32
    private typealias Process = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<Float>, UnsafeMutablePointer<Float>, UInt32) -> Void
    private typealias ProcessPair = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<Float>, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, UInt32) -> Void
    private final class Library {
        let handle: UnsafeMutableRawPointer
        let create: Create
        let destroy: Action
        let reset: Action
        let process: Process
        let processPair: ProcessPair
        let latencySamples: Int
        init?(_ url: URL) {
            // Never search PATH, user-selected files, or relative locations.
            guard url.isFileURL, url.path.hasPrefix("/"),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
                  let code, SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess,
                  let handle = dlopen(url.path, RTLD_LOCAL | RTLD_NOW) else { return nil }
            guard let rawVersion = dlsym(handle, "vc_input_dsp_version"),
                  let rawLatency = dlsym(handle, "vc_input_dsp_latency_samples"),
                  let rawCreate = dlsym(handle, "vc_input_dsp_create"),
                  let rawDestroy = dlsym(handle, "vc_input_dsp_destroy"),
                  let rawReset = dlsym(handle, "vc_input_dsp_reset"),
                  let rawProcess = dlsym(handle, "vc_input_dsp_process"),
                  let rawProcessPair = dlsym(handle, "vc_input_dsp_process_pair"),
                  unsafeBitCast(rawVersion, to: Query.self)() == 1 else {
                dlclose(handle); return nil
            }
            let latency = Int(unsafeBitCast(rawLatency, to: Query.self)())
            guard latency == 340 else { dlclose(handle); return nil }
            self.handle = handle
            self.latencySamples = latency
            self.create = unsafeBitCast(rawCreate, to: Create.self)
            self.destroy = unsafeBitCast(rawDestroy, to: Action.self)
            self.reset = unsafeBitCast(rawReset, to: Action.self)
            self.process = unsafeBitCast(rawProcess, to: Process.self)
            self.processPair = unsafeBitCast(rawProcessPair, to: ProcessPair.self)
        }
        deinit { dlclose(handle) }
    }
    // One strongly retained, verified bundled library, not reloaded on calls.
    private static let bundled: Library? = Bundle.main.resourceURL
        .map { $0.appendingPathComponent("call-input-dsp/libvc_input_dsp.dylib") }
        .flatMap { Library($0) }
    private let library: Library?
    private let state: UnsafeMutableRawPointer?
    var isEnhanced: Bool { state != nil }
    var latencySamples: Int { isEnhanced ? (library?.latencySamples ?? 0) : 0 }

    /// Explicit absolute path exists solely for isolated native fixture tests.
    /// App code must use nil (bundled signed resource), never user input.
    init(libraryURL: URL? = nil) {
        let loaded = libraryURL.map { Library($0) } ?? (libraryURL == nil ? Self.bundled : nil)
        library = loaded
        state = loaded?.create()
    }
    deinit {
        if let state { library?.destroy(state) }
    }
    func reset() {
        if let state { library?.reset(state) }
    }
    func process(_ pcm: [Float]) -> [Float] {
        guard let library, let state, !pcm.isEmpty,
              pcm.count <= Int(UInt32.max) else { return pcm }
        var result = [Float](repeating: 0, count: pcm.count)
        pcm.withUnsafeBufferPointer { source in
            result.withUnsafeMutableBufferPointer { destination in
                if let input = source.baseAddress, let output = destination.baseAddress {
                    library.process(state, input, output, UInt32(pcm.count))
                }
            }
        }
        return result
    }
    /// One pass with an exact 340-sample delayed dry copy. Both output
    /// arrays have identical length, timebase and frame count. Use enhanced
    /// audio for VAD, dry audio for lexical full-ASR verification. Raw
    /// passthrough returns shared COW arrays and zero algorithm delay.
    func processWithDry(_ pcm: [Float]) -> (enhanced: [Float], dry: [Float]) {
        guard let library, let state, !pcm.isEmpty,
              pcm.count <= Int(UInt32.max) else { return (pcm, pcm) }
        var enhanced = [Float](repeating: 0, count: pcm.count)
        var dry = [Float](repeating: 0, count: pcm.count)
        pcm.withUnsafeBufferPointer { source in
            enhanced.withUnsafeMutableBufferPointer { destination in
                dry.withUnsafeMutableBufferPointer { reference in
                    if let input = source.baseAddress, let output = destination.baseAddress,
                       let raw = reference.baseAddress {
                        library.processPair(state, input, output, raw, UInt32(pcm.count))
                    }
                }
            }
        }
        return (enhanced, dry)
    }
    func finishWithDry() -> (enhanced: [Float], dry: [Float]) {
        let tail = latencySamples > 0 ? processWithDry([Float](repeating: 0, count: latencySamples)) : ([], [])
        reset()
        return tail
    }
    /// Integration-friendly names, dry first to make lexical input explicit.
    func processPair(_ pcm: [Float]) -> (dry: [Float], enhanced: [Float]) {
        let pair = processWithDry(pcm)
        return (pair.dry, pair.enhanced)
    }
    func finishPair() -> (dry: [Float], enhanced: [Float]) {
        let pair = finishWithDry()
        return (pair.dry, pair.enhanced)
    }
    /// Optional drain for finite offline streams only. For continuous
    /// capture stop/mute discard instead, ensuring old audio doesn't leak.
    func finish() -> [Float] {
        let tail = latencySamples > 0 ? process([Float](repeating: 0, count: latencySamples)) : []
        reset()
        return tail
    }
}

import Foundation

/// Immutable selection for a single utterance/call. Credentials are never part of the snapshot.
struct StudioTTSRoute {
    let mode: GoogleTTSMode
    let preferences: GoogleTTSPreferences
    let provider: GoogleTTSProvider
    init(_ mode: GoogleTTSMode, _ prefs: GoogleTTSPreferences) {
        self.mode = mode; preferences = prefs; provider = prefs.provider(for: mode)
    }
    var local: Bool { provider == .local }
    var name: String {
        switch provider {
        case .local: return "本地声库"
        case .gemini: return "Gemini · " + preferences.geminiVoice
        case .cloud: return "Google Cloud · " + (preferences.cloudVoice.isEmpty ? preferences.cloudLanguage : preferences.cloudVoice)
        }
    }
    func synthesize(_ text: String, call: Bool) async throws -> URL {
        try Task.checkCancellation()
        return try await GoogleTTSClient.synthesize(text:text,provider:provider,preferences:preferences,lowLatency:call,privateCall:call,mode:mode)
    }

    /// Only called BEFORE the sentence is handed to the player; this layer never plays audio.
    /// An interrupted turn, including one with a late successful producer, cannot retry or publish.
    @MainActor static func renderUnplayed(
        current: () throws -> Void, cloud: () async throws -> URL,
        retryable: (Error) -> Bool, local: () async throws -> URL
    ) async throws -> (file: URL, usedLocal: Bool) {
        func check() throws { try Task.checkCancellation(); try current() }
        func publish(_ file:URL,_ local:Bool)throws -> (URL,Bool) {
            do {try check();return(file,local)} catch {try? FileManager.default.removeItem(at:file);throw error}
        }
        for attempt in 0..<2 {
            try check()
            let rendered: URL
            do { rendered=try await cloud() } catch {
                try check()
                if error is CancellationError || (error as? URLError)?.code == .cancelled {throw CancellationError()}
                if attempt == 0 && retryable(error) {
                    try await Task.sleep(for:.milliseconds(80))
                    continue
                }
                break // e.g. billing/auth/config failures cannot improve on immediate retry
            }
            return try publish(rendered,false)
        }
        try check()
        return try publish(try await local(),true)
    }
}

/// Narrow injection point shared by real call entry and offline call fixtures.
/// No chat history, microphone inputs, or conversation-provider key can be given to synthesize.
struct CallCloudTTS {
    var configured:(StudioTTSRoute)->Bool = {GoogleTTSClient.isConfigured(provider:$0.provider,preferences:$0.preferences)}
    var synthesize:(String,StudioTTSRoute) async throws->URL = {text,route in try await route.synthesize(text,call:true)}
}

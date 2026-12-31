import FluidAudio
import Foundation

/// The speaking voice: Gradium's Phonon 31m (Apache 2.0) on the Neural Engine, inside this app.
/// The first sound comes within a few hundredths of a second, so there is no separate voice service.
@available(macOS 15.0, *)
public actor LocalVoice {
    public static let shared = LocalVoice()
    public static let sampleRate = 24_000.0
    private var loading: Task<PocketTtsSmallManager, Error>?

    public nonisolated static func knows(_ voice: String?) -> Bool {
        guard let voice else { return false }
        return voice.hasPrefix("en_") || voice.hasPrefix("characters_")
    }

    /// Loads the model and prepares the voice, so the first answer does not wait.
    public func warm(voice: String) async throws {
        for try await _ in try await stream("Yes.", voice: voice) {}
    }

    public func stream(_ text: String, voice: String) async throws -> AsyncThrowingStream<PocketTtsSynthesizer.AudioFrame, Error> {
        try await manager().synthesizeStreaming(text: text, voice: voice)
    }

    public func voices() async throws -> [String] { try await manager().availableVoices() }

    public func unload() { loading = nil }

    private func manager() async throws -> PocketTtsSmallManager {
        if let loading { return try await loading.value }
        let task = Task {
            let tts = PocketTtsSmallManager(model: .phonon31m)
            try await tts.initialize()
            return tts
        }
        loading = task
        do { return try await task.value } catch { loading = nil; throw error }
    }
}

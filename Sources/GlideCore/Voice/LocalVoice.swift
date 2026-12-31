import FluidAudio
import Foundation

/// The speaking voice: Gradium's Phonon 31m (Apache 2.0) on the Neural Engine or the graphics chip, inside this app.
/// The first sound comes within a few hundredths of a second, so there is no separate voice service.
@available(macOS 15.0, *)
public actor LocalVoice {
    public static let shared = LocalVoice()
    public static let sampleRate = 24_000.0
    private var loading: Task<PocketTtsSmallManager, Error>?

    /// On an M1 with macOS 15 the Neural Engine cannot build this model. Remembered per macOS version, so an update gets a new chance.
    private static var needsGPU: Bool {
        get { ProcessInfo.processInfo.environment["PIP_VOICE_ON"] == "gpu" || UserDefaults.standard.string(forKey: "voiceOnGPU") == ProcessInfo.processInfo.operatingSystemVersionString }
        set { UserDefaults.standard.set(newValue ? ProcessInfo.processInfo.operatingSystemVersionString : nil, forKey: "voiceOnGPU") }
    }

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
            let known = Self.needsGPU
            if !known {
                let tts = PocketTtsSmallManager(model: .phonon31m)
                do {
                    try await tts.initialize()
                    return tts
                } catch let error where !(error is CancellationError || error is URLError) {
                    VoiceLog.write("voice does not run on the Neural Engine here, trying the graphics chip: \(error.localizedDescription)")
                }
            }
            let tts = PocketTtsSmallManager(model: .phonon31m, computeUnits: .cpuAndGPU, mimiPrecision: .fp16Fused)
            try await tts.initialize()
            if !known { Self.needsGPU = true }
            return tts
        }
        loading = task
        do { return try await task.value } catch { loading = nil; throw error }
    }
}

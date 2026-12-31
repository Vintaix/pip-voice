import CoreML
import FluidAudio
import Foundation

/// The speech models for dictation. All of them run on this Mac.
public enum DictationModel: String, Codable, Sendable, CaseIterable {
    /// Cohere Transcribe 2.0: 2B, 14 languages, finds the language itself. 4 GB.
    case cohere
    /// Its 450M sibling: a tenth of the size and near instant.
    case cohereNano = "cohere-nano"
    /// Parakeet, the model that also listens for Pip.
    case parakeet

    /// The big one needs 4 GB, too much next to everything else on a Mac with 16.
    public static func fitting(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> DictationModel { memory < 20 << 30 ? .parakeet : .cohere }

    public var title: String {
        switch self {
        case .cohere: return "Cohere Transcribe 2 (most accurate)"
        case .cohereNano: return "Cohere Transcribe 2 Nano (fastest)"
        case .parakeet: return "Parakeet Ultra"
        }
    }

    fileprivate var checkpoint: (model: CohereAsrConfig.Model, repo: Repo)? {
        switch self {
        case .cohere: return (.transcribe2, .cohereTranscribe2Coreml)
        case .cohereNano: return (.transcribe2Nano, .cohereTranscribe2NanoCoreml)
        case .parakeet: return nil
        }
    }
}

/// Turns one dictation into text. Separate from `FluidAudioSTT`, which listens for commands.
public actor DictationSTT {
    public static let shared = DictationSTT()

    private let pipeline = CoherePipeline()
    private var loaded: (which: DictationModel, models: CoherePipeline.LoadedModels)?
    /// The first text after a start, or after a long rest, takes 7 seconds instead of 1.
    private var usedAt = Date.distantPast
    private var loading: (which: DictationModel, task: Task<CoherePipeline.LoadedModels, Error>)?

    public init() {}

    private static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/FluidAudio/Models")
    }

    public func isReady(_ which: DictationModel) -> Bool { loaded?.which == which }

    /// Downloads once, then loads. A second caller waits for the first.
    public func ensureLoaded(_ which: DictationModel) async throws {
        guard let checkpoint = which.checkpoint else {
            unload()
            return try await FluidAudioSTT.shared.ensureLoaded(model: .ultra)
        }
        if loaded?.which == which { return }
        if loading?.which != which {
            loading?.task.cancel()
            loaded = nil
            loading = (which, Task {
                let name = which.rawValue
                SpeechLoad.shared.begin(name)
                var done = false
                defer { SpeechLoad.shared.end(name, failed: !done) }
                try await ModelHub.download(checkpoint.repo, to: Self.folder, variant: "base") { SpeechLoad.shared.move(name, to: $0.fractionCompleted) }
                let dir = Self.folder.appendingPathComponent(checkpoint.repo.folderName)
                let models = try await CoherePipeline.loadModels(encoderDir: dir, decoderDir: dir, vocabDir: dir, model: checkpoint.model, wordTimestamps: false)
                done = true
                return models
            })
        }
        guard let job = loading else { return }
        do {
            let models = try await job.task.value
            guard loading?.which == which else { return }  // another model was chosen meanwhile
            loaded = (which, models)
            loading = nil
        } catch {
            if loading?.which == which { loading = nil }
            throw error
        }
    }

    /// Runs the model once on a second of noise, so his own first sentence does not have to wait for that.
    public func warmUp(_ which: DictationModel, after rest: TimeInterval = 0) async {
        guard which != .parakeet, Date().timeIntervalSince(usedAt) > rest else { return }
        let begin = Date()
        _ = try? await transcribe((0..<16_000).map { _ in Float.random(in: -0.1...0.1) }, with: which, language: "en")
        let took = Date().timeIntervalSince(begin)
        if rest == 0 || took > 1.5 { VoiceLog.write("dictation model warmed up in \(Int(took * 1000)) ms") }
    }

    public func unload() {
        usedAt = .distantPast
        loading?.task.cancel()
        loading = nil
        loaded = nil
    }

    /// Brings soft speech up to a normal level. Nil when there is nothing but silence.
    /// The key is held on purpose, so soft sound counts here, unlike in `FluidAudioSTT`.
    public static func levelled(_ samples: [Float]) -> [Float]? {
        let loudest = samples.reduce(Float(0)) { $1.isFinite ? max($0, abs($1)) : $0 }
        guard loudest >= 0.0015 else { return nil }
        // Steps of two, so a growing recording mostly keeps its gain and its finished windows can be used again.
        let gain = min(32, exp2((log2(0.5 / loudest)).rounded(.down)))
        return gain <= 1 ? samples : samples.map { $0 * gain }
    }

    /// 16 kHz mono. `language` is nil to let the model hear which one it is.
    public func transcribe(_ samples: [Float], with which: DictationModel, language: String? = nil, reuse: CohereWindowReuseContext? = nil) async throws -> STTResult {
        guard let samples = Self.levelled(samples) else {
            return STTResult(text: "", engine: "none", model: which.rawValue, latencyMs: 0)
        }
        guard which != .parakeet else { return try await FluidAudioSTT.shared.transcribe(samples16k: samples) }
        if loaded?.which != which, SpeechLoad.shared.isSlow() { throw SpeechStillLoading() }
        try await ensureLoaded(which)
        guard let models = loaded?.models else { throw CancellationError() }
        let begin = CFAbsoluteTimeGetCurrent()
        let result = try await pipeline.transcribeLong(
            audio: samples, models: models, language: language.flatMap(CohereAsrConfig.Language.init(rawValue:)),
            transcriptMode: .clean, skipSilentWindows: true, reuse: reuse)
        usedAt = Date()
        return STTResult(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines), engine: "cohere", model: which.rawValue,
                         latencyMs: (CFAbsoluteTimeGetCurrent() - begin) * 1000)
    }
}

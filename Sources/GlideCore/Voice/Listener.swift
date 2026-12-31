import FluidAudio
import Foundation

/// The microphone while Pip is on: cuts continuous sound into spoken sentences and turns them into text.
/// Everything stays on this Mac. Holding the dictation key marks what is said as dictation.
@MainActor
public final class Listener {
    public var onSpeechStart: (() -> Void)?
    public var onFinal: ((_ text: String, _ dictated: Bool) -> Void)?
    /// He pauses. This is what he said if he turns out to be done; nil when he goes on.
    public var onPause: ((_ text: String?) -> Void)?
    /// The very first sign of a voice; `onSpeechStart` follows when it lasts.
    public var onVoice: (() -> Void)?
    /// A sound that turned out to hold no words.
    public var onNothing: (() -> Void)?
    /// The sound of what `onFinal` or `onPause` is delivering, during that call.
    public private(set) var lastSound: [Float] = []
    /// The dictation key was released and its text, if any, was delivered.
    public var onDictationEnd: (() -> Void)?
    public var onLevel: ((Float) -> Void)?
    /// Loudness per 20 ms, straight from the microphone.
    public var onWave: (([Float]) -> Void)?
    public var onStateChange: ((Bool) -> Void)?
    public private(set) var isOpen = false
    public private(set) var openedAt = Date.distantPast
    public private(set) var peak: Float = 0

    private var mic: Microphone?
    private let cutter = SpeechCutter()
    private var feed: AsyncStream<SpeechCutter.Input>.Continuation?
    private var reader: Task<Void, Never>?
    private var waves: Task<Void, Never>?
    private var wave: AsyncStream<[Float]>.Continuation?
    /// From key down until the text is delivered.
    private var dictating = 0

    public init() {}

    /// What Pip is saying through loudspeakers, so he does not answer himself but can still be interrupted. Nil: he is done.
    /// `music`: something else plays from those speakers too.
    public func setOwnVoice(_ text: String?, music: Bool = false) { feed?.yield(.ownVoice(text, music: music)) }

    /// `commands` false: only dictation, so nothing is loaded to follow what is said in between.
    public func open(model: FluidSTTModel, dictation: DictationModel, commands: Bool = true) async throws {
        while let opening { _ = try? await opening.value }  // somebody else is opening it right now
        guard !isOpen else { return }
        let (stream, feed) = AsyncStream<SpeechCutter.Input>.makeStream()
        let (levels, wave) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingNewest(4))
        let begin = Date(), round = closed
        let task = Task { try await microphone(feed: feed, wave: wave) }
        opening = task
        defer { opening = nil }
        do {
            let opened = try await task.value
            guard closed == round else {  // closed again in the meantime
                opened.close()
                throw CancellationError()
            }
            mic = opened
        } catch {
            feed.finish()
            wave.finish()
            throw error
        }
        VoiceLog.write("listening: \(AudioRoute.microphone ?? "?"), \(Int(mic?.format.sampleRate ?? 0)) Hz, open in \(Int(Date().timeIntervalSince(begin) * 1000)) ms")
        self.feed = feed
        self.wave = wave
        isOpen = true
        openedAt = Date()
        peak = 0
        onStateChange?(true)

        waves = Task { [weak self] in
            for await part in levels { self?.onWave?(part) }
        }
        guardian = Task { [weak self] in await self?.watchForSilence() }
        reader = Task { [cutter, weak self] in
            await cutter.begin(model: model, dictation: dictation, commands: commands)
            for await input in stream {
                if case .sound(let samples) = input { self?.heard(FluidAudioSTT.rms(of: samples)) }
                for event in await cutter.take(input) where !Task.isCancelled { self?.deliver(event) }
            }
        }
    }
    private var opening: Task<Microphone, any Error>?
    private var guardian: Task<Void, Never>?
    private var swapping = false

    /// AirPods that were playing for another device, or were only just put in, first give pure silence, and go on doing so
    /// until the microphone is opened again. Also in the middle of a dictation: then every second counts.
    private func watchForSilence() async {
        var tries = 0
        while !Task.isCancelled, isOpen {
            try? await Task.sleep(for: .milliseconds(150))
            guard let mic, !swapping else { continue }
            if mic.givesSound, mic.silentFor < 1 { tries = 0; continue }
            // A normal start takes up to 1.2 s before the first sound.
            guard mic.silentFor > (tries == 0 ? 1.8 : tries < 4 ? 2.5 : 20) else { continue }
            tries += 1
            VoiceLog.write("microphone gives only silence, opening it again (\(tries))")
            await swap()
        }
    }

    /// Another go at the microphone, without losing what was said.
    private func swap() async {
        guard let feed, let wave, !swapping else { return }
        swapping = true
        defer { swapping = false }
        let round = closed, old = mic
        mic = nil
        await old?.closeAndWait()
        try? await Task.sleep(for: .milliseconds(80))
        for attempt in 0..<2 {
            guard closed == round else { return }
            guard await AirPodsSound.shared.microphoneOpens(asked: dictating > 0) else { return close() }
            do {
                let next = try await microphone(feed: feed, wave: wave)
                if closed == round {
                    mic = next
                    VoiceLog.write("listening again: \(AudioRoute.microphone ?? "?"), \(Int(next.format.sampleRate)) Hz")
                } else { next.close() }
                return
            } catch { VoiceLog.write("microphone again, try \(attempt + 1): \(error.localizedDescription)") }
        }
        // No microphone left. What he said so far still becomes text when he lets go; otherwise whoever keeps us open tries again.
        if closed == round, dictating == 0 { close() }
    }
    /// Goes up with every close.
    private var closed = 0

    /// The microphone that is in use now, running into the streams.
    private func microphone(feed: AsyncStream<SpeechCutter.Input>.Continuation, wave: AsyncStream<[Float]>.Continuation) async throws -> Microphone {
        try await Microphone.open { samples in
            feed.yield(.sound(samples))
            wave.yield(stride(from: 0, to: samples.count, by: 320).map { FluidAudioSTT.rms(of: Array(samples[$0..<min($0 + 320, samples.count)])) })
        } changed: { [weak self] in
            Task { @MainActor in
                VoiceLog.write("sound device changed")
                self?.deviceChanged()
            }
        }
    }

    /// In the middle of a dictation the new device takes over and what was said is kept.
    /// Otherwise: close, and whoever keeps us open will reopen on the new one.
    private func deviceChanged() {
        guard dictating > 0 else { return close() }
        Task { await swap() }
    }

    public func close() {
        closed += 1
        guard isOpen else { return }
        isOpen = false
        dictating = 0
        guardian?.cancel()
        guardian = nil
        mic?.close()
        mic = nil
        wave?.finish()
        wave = nil
        feed?.finish()
        feed = nil
        reader?.cancel()
        reader = nil
        waves?.cancel()
        waves = nil
        onLevel?(0)
        onStateChange?(false)
    }

    public func setDictation(_ which: DictationModel) { feed?.yield(.model(which)) }

    /// Dictation key down.
    public func hold() {
        dictating += 1
        feed?.yield(.hold)
    }

    /// Dictation key up: everything since `hold()` becomes one text, or is thrown away.
    public func release(keep: Bool = true) async {
        if keep { try? await Task.sleep(for: .milliseconds(180)) }  // the last syllable is still on its way over Bluetooth
        feed?.yield(.release(keep: keep))
    }

    private func heard(_ level: Float) {
        guard isOpen else { return }
        peak = max(peak, level)
        onLevel?(min(1, level * 10))
    }

    private func deliver(_ event: SpeechCutter.Event) {
        switch event {
        case .voice: onVoice?()
        case .started: onSpeechStart?()
        case .pause(let text, let sound):
            lastSound = sound
            onPause?(text)
            lastSound = []
        case .nothing: onNothing?()
        case .sentence(let text, let sound):
            lastSound = sound
            onFinal?(text, false)
            lastSound = []
        case .dictation(let text, let sound):
            lastSound = sound
            if !text.isEmpty { onFinal?(text, true) }
            lastSound = []
            dictating = max(0, dictating - 1)
            onDictationEnd?()
        }
    }
}

/// Finds sentences in a stream of 16 kHz sound. Separate from the microphone, so recordings can test it.
public actor SpeechCutter {
    public enum Input: Sendable {
        case sound([Float])
        case hold
        case release(keep: Bool)
        case model(DictationModel)
        case ownVoice(String?, music: Bool)
    }

    public enum Event: Sendable, Equatable {
        case voice
        case started
        case pause(String?, sound: [Float] = [])
        case nothing
        case sentence(String, sound: [Float] = [])
        case dictation(String, sound: [Float] = [])
    }

    private static let block = VadManager.chunkSize  // 0.256 s
    private static let preRoll = 8_000               // keep 0.5 s from before the voice was noticed
    private static let maxOpen = 16_000 * 60
    private static let maxHeld = 16_000 * 1_200

    private var model: FluidSTTModel = .ultra
    private var dictation = DictationModel.parakeet
    private var commands = true
    /// Long dictations are transcribed while he talks, so the end does not take longer than a short one.
    private static let window = 16_000 * 35
    private static let windowStep = 16_000 * 30
    private var windows = CohereWindowReuseContext()
    private var nextEarly = window
    private var earlyWork: Task<Void, Never>?
    private var vad: VadManager?
    private var vadState = VadStreamState.initial()
    private var pending: [Float] = []
    private var sound: [Float] = []
    private var speaking = false
    private var voicedBlocks = 0
    private var quietBlocks = 0
    private var blocksToWait = 3
    private var early: String?
    private var held = false
    /// Pip is talking through the loudspeakers: only someone else counts.
    private var own: SelfVoice?
    private var talking = false
    private var begun = false
    /// The loudest the echo has been, and for how many blocks we have heard it. His own voice is much closer to the microphone.
    private var echo: (peak: Float, blocks: Int) = (0, 0)
    private var louder = 0
    /// While he talks only the last seconds matter; his own story can be long.
    private static let ownWindow = 16_000 * 3

    public init() {}

    public func begin(model: FluidSTTModel, dictation: DictationModel = .parakeet, commands: Bool = true) async {
        self.model = model
        self.dictation = dictation
        self.commands = commands
        reset()
        pending = []
        guard commands else { return }
        if vad == nil {
            do { vad = try await VadManager(config: VadConfig(defaultThreshold: 0.5, computeUnits: .cpuOnly)) }
            catch { VoiceLog.write("speech detector failed: \(error.localizedDescription)") }
        }
        if let vad { vadState = await vad.makeStreamState() }
        SmartTurnController.shared.setEnabled(true)
        try? await FluidAudioSTT.shared.ensureLoaded(model: model)
    }

    /// Sound and key presses come in one line, in the order they happened.
    public func take(_ input: Input) async -> [Event] {
        switch input {
        case .sound(let samples):
            return await push(samples)
        case .ownVoice(let text, let music):
            talking = text != nil
            guard let text else {
                if !speaking { own = nil }  // otherwise the sentence that is going on is still judged by it
                return []
            }
            if own == nil { (own, echo, louder) = (SelfVoice(text, strict: music), (0, 0), 0) } else {
                own?.add(text)
                own?.strict = music
            }
            return []
        case .model(let which):
            dictation = which
            return []
        case .hold:
            held = true
            speaking = false
            sound = Array(sound.suffix(Self.preRoll / 2))
            windows = CohereWindowReuseContext()
            nextEarly = Self.window
            earlyWork = nil
            return []
        case .release(let keep):
            guard held else { return [] }
            held = false
            let taken = sound + pending
            pending = []
            reset()
            guard keep else { return [.dictation("")] }
            let begin = Date()
            let text = await dictate(taken)
            VoiceLog.write("dictation: \(taken.count / 16) ms, \(text.count) characters, \(dictation.rawValue) took \(Int(Date().timeIntervalSince(begin) * 1000)) ms")
            return [.dictation(text, sound: text.isEmpty ? [] : taken)]
        }
    }

    private func push(_ samples: [Float]) async -> [Event] {
        pending += samples
        var events: [Event] = []
        while pending.count >= Self.block {
            let chunk = Array(pending.prefix(Self.block))
            pending.removeFirst(Self.block)
            events += await step(chunk)
        }
        return events
    }

    private func step(_ chunk: [Float]) async -> [Event] {
        if held {
            if sound.count < Self.maxHeld { sound += chunk }
            if sound.count >= nextEarly { workAhead() }
            return []
        }
        guard commands else {
            sound = Array((sound + chunk).suffix(Self.preRoll))
            return []
        }
        let voice = await hasVoice(chunk)
        sound += chunk
        if own != nil, voice, !begun {
            let level = FluidAudioSTT.rms(of: chunk)
            if echo.blocks >= 4, level > echo.peak * 1.8 { louder = 5 } else {
                louder = max(0, louder - 1)
                echo = (max(echo.peak, level), echo.blocks + 1)
            }
        }

        if !speaking {
            guard voice else {
                sound = Array(sound.suffix(Self.preRoll))
                return []
            }
            speaking = true
            begun = false
            voicedBlocks = 1
            return own == nil ? [.voice] : []
        }
        if voice {
            voicedBlocks += 1
            quietBlocks = 0
            var events: [Event] = early?.isEmpty == false ? [.pause(nil)] : []
            early = nil
            // Half a second of voice before anyone reacts to it: a cough must not interrupt an answer.
            if !begun, voicedBlocks >= 2 {
                if let own {
                    if talking { sound = Array(sound.suffix(Self.ownWindow)) }
                    let heard = await transcribe(sound)
                    Self.debug(heard)
                    if own.isSomeoneElse(heard, loud: louder > 0) {
                        begun = true
                        VoiceLog.write("interrupted while talking")
                    }
                } else { begun = true }
                if begun { events.append(.started) }
            }
            if sound.count < Self.maxOpen { return events }
        } else {
            quietBlocks += 1
        }
        if quietBlocks == 1 {
            // First quarter second of quiet: transcribe now and judge whether the sentence is finished.
            var text = await transcribe(sound)
            if let own {
                Self.debug("end: " + text)
                // A short "stop" ends before the half second is over.
                if !begun, own.isSomeoneElse(text, loud: louder > 0) {
                    begun = true
                    VoiceLog.write("interrupted while talking")
                    early = own.withoutOwn(text)
                    blocksToWait = 2
                    return [.started]
                }
                text = begun ? own.withoutOwn(text) : ""
            }
            early = text
            blocksToWait = Self.patience(text: text, finished: await SmartTurnController.shared.predictEndOfTurn(pcm16k: sound))
            if !text.isEmpty { return [.pause(text, sound: sound)] }
        }
        guard quietBlocks >= blocksToWait || sound.count >= Self.maxOpen else { return [] }
        let length = sound.count, echo = own != nil && !begun, all = sound
        var text = ""
        if let early { text = early } else if !echo {
            text = await transcribe(sound)
            if let own { text = own.withoutOwn(text) }
        }
        reset()
        if echo { return [] }  // it was only himself
        VoiceLog.write("heard: \(length / 16) ms, \(text.count) characters")
        return [text.isEmpty ? .nothing : .sentence(text, sound: all)]
    }

    /// Only for `listen-file`, never in the app: what it compares.
    private static func debug(_ heard: String) {
        if ProcessInfo.processInfo.environment["GLIDE_LISTEN_DEBUG"] == "1" { print("          compares:", heard) }
    }

    /// Quiet blocks (0.256 s each) before a sentence counts as finished.
    static func patience(text: String, finished: Float?) -> Int {
        let last = text.lowercased().split(separator: " ").last?.trimmingCharacters(in: .punctuationCharacters) ?? ""
        if text.hasSuffix(",") || trailing.contains(last) { return 7 }
        guard let finished else { return 3 }
        if finished >= 0.7 { return 2 }
        if finished >= 0.3 { return 3 }
        return text.hasSuffix(".") || text.hasSuffix("?") || text.hasSuffix("!") ? 4 : 6
    }

    private static let trailing: Set<String> = [
        "and", "or", "but", "um", "uh", "to", "the", "a", "an", "of", "for", "with", "in", "on", "my",
        "en", "of", "maar", "de", "het", "een", "van", "voor", "met", "naar", "et", "ou", "le", "la", "les", "de", "pour",
    ]

    private func hasVoice(_ chunk: [Float]) async -> Bool {
        guard let vad, let result = try? await vad.processStreamingChunk(
            SileroVADController.normalizedChunkForVAD(chunk), state: vadState) else {
            return FluidAudioSTT.rms(of: chunk) >= 0.015
        }
        vadState = result.state
        return result.probability >= 0.5
    }

    private func transcribe(_ sound: [Float]) async -> String {
        guard sound.count >= 4_800 else { return "" }
        do { return try await FluidAudioSTT.shared.transcribe(samples16k: sound, model: model).text }
        catch {
            VoiceLog.write("transcription failed: \(error.localizedDescription)")
            return ""
        }
    }

    private func workAhead() {
        guard dictation != .parakeet else { return }
        let part = Array(sound.prefix(nextEarly)), previous = earlyWork
        nextEarly += Self.windowStep
        earlyWork = Task { [dictation, windows] in
            await previous?.value
            _ = try? await DictationSTT.shared.transcribe(part, with: dictation, reuse: windows)
        }
    }

    /// Dictation goes through its own, better model. Parakeet steps in when that one fails.
    private func dictate(_ sound: [Float]) async -> String {
        guard sound.count >= 4_800 else { return "" }
        await earlyWork?.value
        do { return try await DictationSTT.shared.transcribe(sound, with: dictation, reuse: windows).text }
        catch {
            VoiceLog.write("\(dictation.rawValue) failed, using Parakeet: \(error.localizedDescription)")
            return (try? await DictationSTT.shared.transcribe(sound, with: .parakeet).text) ?? ""
        }
    }

    private func reset() {
        sound = []
        speaking = false
        begun = false
        if !talking { own = nil }
        voicedBlocks = 0
        quietBlocks = 0
        blocksToWait = 3
        early = nil
    }
}

import AppKit
import ApplicationServices
import AVFoundation
import GlideCore
import SwiftUI

/// Manages transparent, notch-safe, screen-share-invisible (`sharingType = .none`) floating `NSPanel`s.
@MainActor
final class OverlayController: OverlaySink, DaemonUIHandler {
    let model = OverlayModel()
    var onAgentWorkingChanged: ((Bool) -> Void)?
    var onTogglePip: (() -> Void)?
    var onBrainChanged: ((String) -> Void)?
    /// The subscription and model in use, see `Brain`.
    var brain = "claude-cli:haiku"
    var onTalkingChanged: ((Bool) -> Void)?
    private var canvasPanel: NSPanel?
    private let engine: EscalationEngine
    private let listener = Listener()
    private let speaker = SpeechSpeaker()
    private let dictation = DictationSession()
    private var lastAgentSummary = ""
    private var mode = PipMode.off
    private var sttModel = FluidSTTModel.ultra
    private var keeper: Timer?
    private var lastNote: String?
    private var holding = false
    private let blob = DictationBlob()
    private var dictationModel = DictationModel.cohere
    /// Dictations still being turned into text or typed.
    private var finishing = 0
    private var pressedAt: Date?
    private var releasing: Task<Void, Never>?
    private var lastDictation = Date.distantPast
    private var typing: Task<Void, Never>?
    private var dictationPid: Int32 = 0
    private var lastWasPaste = false
    private var stopping: Task<Void, Never>?
    private var running: Task<Void, Never>?
    private var generation = 0
    private var canConfirmByVoiceUntil = Date.distantPast
    private var lastSpoken = ""
    private var spokenUntil = Date.distantPast

    init(engine: EscalationEngine) {
        self.engine = engine
        blob.onShowEnd = { [weak self] in self?.refresh() }
        wireVoice()
    }

    func setupPanels() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        // Invisible to screen sharing/recordings by default; set GLIDE_CAPTURE_OVERLAY=1 when recording demos.
        let hideFromCapture = ProcessInfo.processInfo.environment["GLIDE_CAPTURE_OVERLAY"] != "1"

        // Full-screen click-through overlay canvas for numbered hints & guide arrows/rings.
        let canvas = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        canvas.isOpaque = false
        canvas.backgroundColor = .clear
        canvas.hasShadow = false
        canvas.ignoresMouseEvents = true
        canvas.level = .screenSaver
        canvas.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        canvas.sharingType = hideFromCapture ? .none : .readOnly
        canvas.contentView = NSHostingView(rootView: AnnotationsCanvasView(model: model, screenOrigin: screen.frame.origin))
        canvasPanel = canvas
    }

    // MARK: - What Pip shows

    /// His voice is coming in and nobody holds the key: a request, or talk in the room.
    private var hearing = false
    /// The request being carried out, or nil.
    private var workingTurn: Int?
    private var workingForOthers = false
    private var pending: (command: String, reason: String)?
    private var closing: Task<Void, Never>?
    private var opening: Task<Bool, Never>?
    private var isWorking: Bool { workingTurn != nil || workingForOthers }

    /// One place decides what Pip looks like. Dictation goes first and looks after itself.
    private func refresh() {
        onAgentWorkingChanged?(isWorking)
        guard !holding, finishing == 0, mode != .off else { return }
        closing?.cancel()
        if hearing { return blob.listen() }
        if let pending { return blob.ask(pending.reason) { [weak self] yes in self?.decide(pending.command, yes: yes) } }
        if speaker.isSpeaking { return blob.speak() }
        if isWorking { return blob.work() }
        guard !blob.showsNote, !blob.isShowing else { return }
        closing = Task {  // the next thing often follows at once: do not close in between
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled, !holding, finishing == 0, !blob.showsNote, !blob.isShowing { blob.close() }
        }
    }

    /// A short message under Pip, without sound.
    func tell(_ text: String) {
        guard !holding, finishing == 0, !text.isEmpty else { return }
        blob.note(text)
    }

    private func decide(_ command: String, yes: Bool) {
        guard pending?.command == command, Date().timeIntervalSince(askedAt) > 0.5 else { return }  // not a click meant for something else
        if yes { return approve(command) }
        pending = nil
        refresh()
    }
    private var askedAt = Date.distantPast
    /// For the welcome window: what he said and how loud.
    var onHeard: ((String) -> Void)?
    var onLevels: (([Float]) -> Void)?

    // MARK: - Listening

    /// Pip is on. In `pip` the microphone stays open; in `dictation` it opens only while the key is held.
    func wake(_ mode: PipMode) {
        self.mode = mode
        blob.appear(mode == .pip ? .rested : .reading)
        MacSpeaker.shared.wake(true)
        news.start()
        keeper?.invalidate()
        keeper = nil
        Task {
            let cfg = await engine.store.loadConfig()
            guard self.mode == mode else { return }
            sttModel = FluidSTTModel(rawValue: cfg.sttModel) ?? .ultra
            dictationModel = cfg.dictationModel
            warmDictation()
            // Left alone for 40 minutes the model needed 7 seconds for the next text.
            if warmer == nil {
                warmer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
                    MainActor.assumeIsolated {
                        guard self.mode != .off, !self.holding, self.finishing == 0 else { return }
                        let which = self.dictationModel
                        Task.detached(priority: .utility) { await DictationSTT.shared.warmUp(which, after: 240) }
                    }
                }
            }
            if mode == .pip {
                AirPodsSound.shared.mayBringOverAgain()
                try? await FluidAudioSTT.shared.ensureLoaded(model: sttModel)
                if #available(macOS 15.0, *), cfg.speakReplies, let voice = cfg.ttsVoice, LocalVoice.knows(voice) {
                    try? await LocalVoice.shared.warm(voice: voice)
                }
                guard self.mode == mode else { return }
                keepWarm()
                learnShortcuts()
                keepListening()
                keeper?.invalidate()
                keeper = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
                    MainActor.assumeIsolated { self.keepListening() }
                }
            } else if !holding, finishing == 0 {
                closeMicrophone()
            }
            if self.mode == .off { await unloadSpeech() }
        }
    }

    /// Pip is off, or only takes dictation: stop talking and doing, and give the memory back.
    func sleep(_ mode: PipMode) {
        self.mode = mode
        MacSpeaker.shared.wake(mode != .off)
        keeper?.invalidate()
        keeper = nil
        holding = false
        finishing = 0
        stopAll()
        closeMicrophone()
        WarmClaude.shared.stop()
        WarmClaude.dictation.stop()
        WarmClaude.edit.stop()
        WarmClaude.steps.stop()
        Lookup.sleep()
        Task {
            if #available(macOS 15.0, *) { await LocalVoice.shared.unload() }
            // Switching past Off must not cost him the loaded models.
            try? await Task.sleep(for: .seconds(60))
            if self.mode == .off { await unloadSpeech() }
        }
        hearing = false
        if mode == .off { blob.leave(); news.stop() }
    }

    private var warmer: Timer?

    private func unloadSpeech() async {
        await FluidAudioSTT.shared.unload()
        await DictationSTT.shared.unload()
    }

    private func closeMicrophone() {
        hearing = false
        listener.close()
        AirPodsSound.shared.microphoneClosed()
    }

    /// Two Claude processes stand ready while Pip listens, so an answer never waits for their start.
    private func keepWarm() {
        guard mode == .pip, let (model, account) = Brain.claudeParts(brain) else { return }
        let name = account.isEmpty ? model : "\(model)@\(account)"
        Task.detached(priority: .utility) {
            WarmClaude.shared.prepare(system: GlidePrompts.plannerSystem, model: name)
            Lookup.prepare()
            if let editor = DictationTone.model(for: "claude-cli:" + name) { WarmClaude.edit.prepare(system: TextEditor.system, model: editor) }
        }
    }

    /// Reads the shortcuts of the open apps, and later of each app he opens.
    private func learnShortcuts() {
        Task.detached(priority: .utility) { await AppShortcuts.learnRunning() }
        guard appOpened == nil else { return }
        appOpened = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, PipMode.saved == .pip else { return }
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(3))  // first let it open
                await AppShortcuts.learn(app)
            }
        }
    }
    private var appOpened: (any NSObjectProtocol)?

    /// Loads the dictation model, and downloads it the first time.
    private func warmDictation() {
        let which = dictationModel
        Task {
            let begin = Date()
            // From the disk this takes a few seconds. Longer means a download.
            let slow = Task {
                try await Task.sleep(for: .seconds(15))
                VoiceLog.write("dictation model \(which.rawValue) is still loading or downloading")
                tell("Getting the speech model. Only this once.")
            }
            defer { slow.cancel() }
            do {
                try await DictationSTT.shared.ensureLoaded(which)
                VoiceLog.write("dictation model \(which.rawValue) ready in \(Int(Date().timeIntervalSince(begin) * 1000)) ms")
                await DictationSTT.shared.warmUp(which, after: 300)
            } catch { VoiceLog.write("dictation model \(which.rawValue) failed: \(error.localizedDescription)") }
        }
    }

    func setDictationModel(_ which: DictationModel) async {
        var cfg = await engine.store.loadConfig()
        cfg.dictationModel = which
        try? await engine.store.saveConfig(cfg)
        dictationModel = which
        listener.setDictation(which)
        if mode != .off { warmDictation() }
    }

    /// Runs every 1.5 s: reopens the microphone after AirPods come back, and stays out of calls.
    private func keepListening() {
        guard mode == .pip, !holding, !reopening else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return note("Pip may not use the microphone yet. System Settings > Privacy & Security > Microphone > Pip.")
        }
        if let app = AudioRoute.otherAppUsingMicrophone {
            closeMicrophone()
            return note("Paused while \(app) uses the microphone.")
        }
        guard AudioRoute.microphone != nil else {
            closeMicrophone()
            return note("No microphone. Put in your AirPods.")
        }
        if listener.isOpen {
            guard !isWorking, !hearing, finishing == 0, !speaker.isSpeaking, AirPodsSound.shared.wantsAnotherGo else { return }
            listener.close()
            reopening = true
            Task {
                await AirPodsSound.shared.letGo()
                reopening = false
                keepListening()
            }
            return
        }
        reopening = true
        Task {
            let ours = await AirPodsSound.shared.microphoneOpens(asked: false)
            reopening = false
            guard ours else { return note("Your AirPods are with another device. Hold Fn to bring them here.") }
            guard mode == .pip, !listener.isOpen else { return }
            do {
                try await listener.open(model: sttModel, dictation: dictationModel)
                note(nil)
            } catch {
                note("Microphone: \(error.localizedDescription)")
            }
        }
    }
    private var reopening = false

    /// Shows why Pip is not listening, once per reason.
    private func note(_ reason: String?) {
        guard reason != lastNote else { return }
        lastNote = reason
        guard let reason else { return }
        VoiceLog.write(reason)
        tell(reason)
    }

    func startDictation() {
        guard mode != .off, !holding else { return }
        speaker.stop()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return blob.note("Allow Pip to use the microphone in System Settings")
        }
        guard !SpeechLoad.shared.isSlow() else { return blob.note("Still getting the speech model") }
        holding = true
        hearing = false
        closing?.cancel()
        pressedAt = Date()
        blob.perk()
        let press = pressedAt
        Task {  // a stray tap on the key must not open it
            try? await Task.sleep(for: .milliseconds(90))
            if holding, pressedAt == press { blob.listen() }
        }
        // The end of the previous one goes first, or the two would get mixed up.
        let previous = releasing
        opening = Task {
            await previous?.value
            do {
                if !listener.isOpen {
                    await AirPodsSound.shared.microphoneOpens()
                    if !listener.isOpen { try await listener.open(model: sttModel, dictation: dictationModel, commands: mode == .pip) }
                }
                listener.hold()
                return true
            } catch {
                holding = false
                VoiceLog.write("microphone: \(error.localizedDescription)")
                blob.note(AudioRoute.microphone == nil ? "No microphone. Put in your AirPods." : "The microphone does not start")
                return false
            }
        }
        Task.detached(priority: .userInitiated) { [dictationModel] in await DictationSTT.shared.warmUp(dictationModel, after: 300) }
        Task {  // Claude starts up while he talks
            let cfg = await engine.store.loadConfig()
            let tone = DictationTone.current().tone
            guard cfg.allowCloud, cfg.dictationMatchesApp, cfg.dictationStyle != .verbatim, tone.rewrites, let name = DictationTone.model(for: cfg.provider) else { return }
            WarmClaude.dictation.prepare(system: tone.systemPrompt(voice: cfg.dictationVoice), model: name)
        }
    }

    func stopDictation(cancelled: Bool) {
        guard holding, let opening else { return }
        holding = false
        finishing += 1
        if cancelled { blob.close() } else { blob.work() }
        releasing = Task {
            if await opening.value {
                await listener.release(keep: !cancelled)
            } else {
                finishing = max(0, finishing - 1)
                blob.note(AudioRoute.microphone == nil ? "No microphone. Put in your AirPods." : "The microphone does not start")
            }
            releasing = nil
        }
    }

    /// Esc twice: whatever Pip is doing or saying ends here.
    func stopAll() {
        if isWorking || speaker.isSpeaking || finishing > 0 || greeting != nil { VoiceLog.write("stopped by him") }
        generation += 1
        stops += 1
        speaker.stop()
        blob.endShow()
        trick?.cancel()
        running?.cancel()
        hearing = false
        LocalWatcherManager.shared.cancelAll()
        workingTurn = nil
        workingForOthers = false
        pending = nil
        canConfirmByVoiceUntil = .distantPast
        greeting?.cancel()
        greeting = nil
        model.numberedElements = []
        model.annotations = []
        canvasPanel?.orderOut(nil)
        Task { await engine.cancel() }
        refresh()
    }

    /// A new request takes the place of the one still running, like interrupting a person. `queue` waits for it instead.
    private func submit(_ text: String, openMic: Bool = false, correction: Bool = false, sound: [Float] = []) {
        let previous = running
        // "Send that" comes after what he asked just before it. A request long after the last one means he is done waiting.
        let queue = !correction && (TypeRequest.isSend(text) || TypeRequest.parse(text) != nil || Date().timeIntervalSince(began) < 5)
        if !isWorking || !queue { began = Date() }
        if isWorking, !queue {
            VoiceLog.write("new request replaces the running one")
            generation += 1
            speaker.stop()
            stopping = Task { await engine.cancel() }
        }
        let turn = generation
        let asked = Date()
        workingTurn = turn
        running = Task {
            await stopping?.value  // first the stop, then the new start
            await previous?.value
            defer {
                if workingTurn == turn {
                    workingTurn = nil
                    refresh()
                }
            }
            guard turn == generation, Date().timeIntervalSince(asked) < 30 else { return }
            workingTurn = turn
            pending = nil
            refresh()
            let cfg = await engine.store.loadConfig()
            let text = DictationWords.fix(text, words: cfg.dictationWords)
            if let wanted = TypeRequest.parse(text), await writeDown(wanted, sound: sound, turn: turn) { return }
            guard turn == generation else { return }
            let res = await engine.run(request: text, openMic: openMic, spoken: true)
            await report(res, turn: turn)
        }
    }

    /// Says how it went, or asks for a yes.
    private func report(_ res: AgentRunResponse, turn: Int) async {
            guard turn == generation else { return }
            if res.summary == GlidePrompts.notForMe { return VoiceLog.write("not for Pip") }
            VoiceLog.write("answered in \(Int(res.totalMs)) ms, \(res.steps.count) steps\(res.pendingCommand == nil ? "" : ", waiting for yes")")
            // Only the kind of step and its time, never the contents.
            VoiceLog.write("steps: " + res.steps.map { "\($0.command.prefix { $0 != " " }) \($0.ok ? "" : "FAILED ")\(Int($0.latencyMs))" }.joined(separator: ", "))
            if let command = res.pendingCommand {
                // The riskiest actions keep needing a click on the button.
                let byVoice = res.steps.last?.riskLevel != .critical
                canConfirmByVoiceUntil = byVoice ? Date().addingTimeInterval(30) : .distantPast
                let reason = res.pendingReason ?? "This needs your approval."
                pending = (command, reason)
                askedAt = Date()
                await say(reason + (byVoice ? " Shall I, sir?" : " Please click yes or no."), shown: false)
            } else {
                if !res.summary.isEmpty { lastAgentSummary = res.summary }
                await say(res.summary)
                if res.steps.last?.command == "edit" { spokenUntil = Date() }  // "a bit shorter" may follow without his name
            }
    }

    private var began = Date.distantPast
    /// Goes up when he stops everything, so a dictation that is being written out is not typed any more.
    private var stops = 0

    /// "Type in that box …" goes the same way as holding Fn: the better speech model, his words, the style of the app.
    private func writeDown(_ wanted: TypeRequest, sound: [Float], turn: Int) async -> Bool {
        async let better = hearAgain(sound)
        guard await engine.readyToType(app: wanted.app) else { return false }
        let words = await better.flatMap { TypeRequest.parse($0)?.text } ?? wanted.text
        guard turn == generation else { return true }
        blob.work()
        guard let typed = await type(words, sound: []) else { return false }
        await engine.typed(typed.text, pid: typed.pid)
        spokenUntil = Date()  // "send that" or "a bit shorter" may follow without his name
        return true
    }

    /// The listener's quick model is made for commands. For text he wants to keep, the dictation model listens to it once more.
    private func hearAgain(_ sound: [Float]) async -> String? {
        guard sound.count > 8_000, dictationModel != .parakeet else { return nil }
        return try? await DictationSTT.shared.transcribe(sound, with: dictationModel).text
    }

    /// Off: Pip keeps listening and doing things, and only writes its answers in the panel.
    // MARK: - Who he listens to

    /// Only what starts with his name, so a conversation in the room is left alone.
    var onlyByName: Bool {
        get { UserDefaults.standard.bool(forKey: "onlyByName") }
        set {
            UserDefaults.standard.set(newValue, forKey: "onlyByName")
            VoiceLog.write("only after his name: \(newValue)")
        }
    }
    private(set) var onlyMyVoice = UserDefaults.standard.bool(forKey: "onlyMyVoice")
    /// Told when it is really on: he may have to say three sentences first.
    var onMyVoiceChanged: ((Bool) -> Void)?
    private var lessons: [[Float]]?
    private var judging: Task<Void, Never>?
    private var mixed = false

    func setOnlyMyVoice(_ on: Bool) async {
        let checker = SpeakerVerifierController.shared
        lessons = nil
        checker.setEnabled(on)
        guard on else { return myVoice(false) }
        guard await checker.downloadModelIfNeeded() else {
            checker.setEnabled(false)
            myVoice(false)
            return await say("I could not download what I need to know your voice. Try again when you are online, sir.")
        }
        if checker.isEnrolled { return myVoice(true) }
        // The dictations he let me keep are his voice already.
        let clips = await Task.detached(priority: .userInitiated) {
            DictationMemory.shared.all().suffix(20).compactMap { FluidAudioSTT.samples(of: DictationMemory.shared.sound($0)) }
                .filter(OwnVoice.isLongEnoughToLearn).suffix(5).map { Array(OwnVoice.speech(in: $0).prefix(160_000)) }
        }.value
        if clips.count >= OwnVoice.needed, await checker.enroll(samplesPCM16k: clips.map(SpeakerVerifierController.floatToInt16)) {
            myVoice(true)
            return await say("I know your voice from your dictations, sir. I only listen to you now.")
        }
        lessons = []
        await say("Hold the dictation key and say three sentences, sir. Then I know your voice.")
    }

    private func myVoice(_ on: Bool) {
        onlyMyVoice = on
        UserDefaults.standard.set(on, forKey: "onlyMyVoice")
        VoiceLog.write("only his voice: \(on)")
        onMyVoiceChanged?(on)
    }

    private func learnVoice(_ sound: [Float]) {
        guard OwnVoice.isLongEnoughToLearn(sound) else { return blob.note("A bit longer, please") }
        lessons?.append(Array(OwnVoice.speech(in: sound).prefix(160_000)))
        guard let clips = lessons, clips.count >= OwnVoice.needed else { return blob.note("\(lessons?.count ?? 0) of \(OwnVoice.needed)") }
        lessons = nil
        Task {
            let known = await SpeakerVerifierController.shared.enroll(samplesPCM16k: clips.map(SpeakerVerifierController.floatToInt16), deviceID: SpeakerVerifierController.currentDefaultInputDeviceUID())
            myVoice(known)
            await say(known ? "I know your voice now, sir. I only listen to you." : "That did not work, sir. Please try again.")
        }
    }

    func setTalking(_ on: Bool) async {
        var cfg = await engine.store.loadConfig()
        cfg.speakReplies = on
        try? await engine.store.saveConfig(cfg)
        onTalkingChanged?(on)
        VoiceLog.write("talks back: \(on)")
        if on {
            await say("I can speak again, sir.")
        } else {
            speaker.stop()
            tell("Silent. I still listen and do what you ask.")
            if #available(macOS 15.0, *) { await LocalVoice.shared.unload() }
        }
    }

    /// Changes the subscription and model. Works from the next request on.
    func setBrain(_ spec: String) async {
        var cfg = await engine.store.loadConfig()
        cfg.provider = spec
        try? await engine.store.saveConfig(cfg)
        brain = spec
        WarmClaude.shared.stop()
        WarmClaude.dictation.stop()
        keepWarm()
        onBrainChanged?(spec)
        VoiceLog.write("thinks with: \(spec)")
        await say("I now use \(await brainName()), sir.")
    }

    private func brainName() async -> String {
        let spec = await engine.store.loadConfig().provider
        guard let (model, account) = Brain.claudeParts(spec) else {
            return Brain.chatGPT.first { $0.spec == spec }?.name ?? spec
        }
        let which = account.isEmpty ? "your first Claude account" : "Claude \(account.replacingOccurrences(of: "-", with: " "))"
        return "\(model.capitalized) on \(which)"
    }

    /// Speaks one text. Only when Pip is silent it shows the text instead.
    func say(_ text: String, shown: Bool = true) async {
        guard !text.isEmpty else { return }
        let cfg = await engine.store.loadConfig()
        let text = Courtesy.apply(text, calls: cfg.calls)
        guard cfg.speakReplies, mode != .dictation else {
            if shown { tell(text) }
            return
        }
        lastSpoken = SpeechAddressFilter.normalizedForComparison(text)
        await watchOwnVoice(text)
        speaker.speak(text, kokoroURL: cfg.kokoroLocalURL, voice: cfg.ttsVoice, speed: cfg.ttsRate)
    }

    /// Through loudspeakers the microphone hears Pip too. The listener has to know his words to tell them from an interruption.
    private func watchOwnVoice(_ text: String) async {
        guard mode == .pip, !AudioRoute.headphones else { return }
        let music = await Task.detached { AudioRoute.otherSound }.value
        listener.setOwnVoice(text, music: music)
    }

    private func approve(_ cmd: String) {
        pending = nil
        let turn = generation
        workingTurn = turn
        refresh()
        Task {
            let res = await engine.approveAndExecute(dslLine: cmd)
            VoiceLog.write("approved: \(res.ok ? "ok" : "failed")")
            // A job of more steps goes on by itself after the yes.
            if res.ok, turn == generation, let more = await engine.goOn() { await report(more, turn: turn) } else if turn == generation { await say(res.ok ? "Done, sir." : res.message) }
            if workingTurn == turn { workingTurn = nil }
            refresh()
        }
    }

    // MARK: - Tricks

    private(set) lazy var tricks = PipTricks(blob: blob, news: news, say: { [weak self] in await self?.say($0) }, sayNext: { [weak self] in await self?.tellNext($0) })
    private var trick: Task<Void, Never>?
    private lazy var news = makeNews()

    private func makeNews() -> Announcer {
        Announcer(
            say: { [weak self] in await self?.announce($0) },
            show: { [weak self] in self?.tell($0) },
            mayTalk: { [weak self] in self?.mode == .pip },
            provider: { [weak self] in await self?.cloudBrain() },
            excluded: { [weak self] in await self?.engine.store.loadConfig().excludedBundleIDs ?? PrivacyPolicy.defaultExcludedBundleIDs })
    }

    private func announce(_ text: String) async {
        await tellNext(text)
        await engine.announced(text)
    }

    private func cloudBrain() async -> String? {
        let cfg = await engine.store.loadConfig()
        return cfg.allowCloud ? cfg.provider : nil
    }

    private func perform(_ what: Trick) {
        if case .morning = what { return welcomeHome(morning: true) }
        trick?.cancel()
        trick = Task { await tricks.do(what) }
        spokenUntil = Date()
    }

    // MARK: - Daddy is home

    private var greeting: Task<Void, Never>?

    /// In the morning the same, without the music.
    private func welcomeHome(morning: Bool = false) {
        greeting?.cancel()
        VoiceLog.write(morning ? "good morning" : "daddy is home")
        let account = Brain.claudeParts(brain)?.account ?? ""
        // Fo is a service few people have: `defaults write io.github.vintaix.pip asksFo -bool true`. Without T3 Code that part is left out too.
        let asksFo = UserDefaults.standard.bool(forKey: "asksFo")
        let hasT3 = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.t3/userdata/statev2.sqlite")
        greeting = Task {
            // Everything starts at once; it is told in order.
            let begin = Date()
            async let music = morning ? true : SpotifyPlayer.start(song: Homecoming.song)
            async let tasks = Homecoming.tasks()
            async let fo = asksFo ? Homecoming.fo(account: account) : nil
            async let waiting = Task.detached { Homecoming.t3Waiting() }.value
            let opened = morning || !hasT3 ? true : await InputExecutor.execute(.openApp("T3 Code"), mode: .drive, snapshot: nil).ok
            VoiceLog.write("homecoming: T3 Code after \(Self.since(begin)) ms")
            if await !music { VoiceLog.write("homecoming: Spotify did not start") }
            VoiceLog.write("homecoming: music after \(Self.since(begin)) ms")
            if !opened { VoiceLog.write("homecoming: T3 Code did not open") }
            let approvals = await waiting?.spoken ?? (hasT3 ? "I could not read what is waiting in T3 Code." : "")
            VoiceLog.write("homecoming: approvals after \(Self.since(begin)) ms, busy \(isWorking) \(hearing) \(holding) \(finishing) \(speaker.isSpeaking)")
            let hello = morning ? "Good morning, sir. It is \(Date().formatted(.dateTime.weekday(.wide).hour().minute().locale(Locale(identifier: "en_GB"))))." : "Welcome home, sir."
            await tellNext("\(hello) \(approvals)\(asksFo ? " I have asked Fo for the latest update." : "")")
            if let today = await tasks ?? (asksFo ? "I could not reach TickTick, sir." : nil) { await tellNext(today) }
            if asksFo { await tellNext(await fo ?? "Fo has not answered yet, sir.") }
        }
    }

    private static func since(_ begin: Date) -> Int { Int(Date().timeIntervalSince(begin) * 1000) }

    /// Waits until nobody is talking.
    private func tellNext(_ text: String) async {
        while !Task.isCancelled, isWorking || hearing || holding || finishing > 0 || speaker.isSpeaking { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled else { return }
        await say(text)
        let begin = Date()
        while !speaker.isSpeaking, Date().timeIntervalSince(begin) < 1.5 { try? await Task.sleep(for: .milliseconds(50)) }
        while speaker.isSpeaking { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(400))
    }

    private func wireVoice() {
        listener.onVoice = { [weak self] in
            guard let self, self.mode == .pip, !self.holding, self.finishing == 0, !self.isWorking, !self.speaker.isSpeaking, self.pending == nil else { return }
            self.blob.perk()
        }
        listener.onSpeechStart = { [weak self] in
            guard let self, self.mode == .pip, !self.holding else { return }
            self.mixed = self.speaker.isSpeaking && !AudioRoute.headphones
            self.speaker.stop()
            self.hearing = true
            self.refresh()
            self.keepWarm()
        }
        listener.onNothing = { [weak self] in
            self?.hearing = false
            self?.refresh()
        }
        listener.onPause = { [weak self] text in
            guard let self, self.mode == .pip, !self.holding, !MacPowerMonitor.isLocked else { return }
            guard let text = text.map(CalledByName.tidy), !self.isWorking, self.pending == nil, case .request(let named) = self.sort(text) else {
                Task { await self.engine.forgetAhead() }
                return
            }
            let sound = self.listener.lastSound
            Task {
                guard await self.isHis(sound) else { return }  // what others say does not leave this Mac
                await self.engine.thinkAhead(text, openMic: !named)
            }
        }
        speaker.onWave = { [weak self] levels in self?.blob.heard(levels, own: true) }
        listener.onFinal = { [weak self] text, dictated in
            guard let self else { return }
            self.onHeard?(text)
            if dictated {
                self.dictated(text, sound: self.listener.lastSound)
            } else if self.mode == .pip {
                self.hearing = false
                self.judge(CalledByName.tidy(text), sound: self.listener.lastSound)
                self.refresh()
            }
        }
        listener.onDictationEnd = { [weak self] in
            guard let self else { return }
            self.finishing = max(0, self.finishing - 1)
            // He may already be speaking the next one.
            guard !self.holding, self.finishing == 0 else { return }
            if self.mode != .pip { self.closeMicrophone() }
            let last = self.typing
            Task {
                await last?.value
                if !self.holding, self.finishing == 0 { self.blob.done(); self.refresh() }
            }
        }
        listener.onWave = { [weak self] levels in
            guard let self, self.holding || self.hearing else { return }
            if self.holding, let pressed = self.pressedAt {
                // Real microphones always give some noise. Pure silence: it is not on yet.
                guard levels.contains(where: { $0 > 0 }) else { return }
                self.pressedAt = nil
                self.blob.listen()
                VoiceLog.write("dictation: first sound \(Int(Date().timeIntervalSince(pressed) * 1000)) ms after the key")
            }
            self.blob.heard(levels)
            self.onLevels?(levels)
        }
        speaker.onSpeaking = { [weak self] talking in
            guard let self else { return }
            self.refresh()
            if !talking {
                self.spokenUntil = Date()
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    if !self.speaker.isSpeaking { self.listener.setOwnVoice(nil) }
                }
            }
        }
        LocalWatcherManager.shared.onStatusChange = { [weak self] summary in
            if let summary { self?.tell(summary) }
        }
    }

    private static let stopWords: Set<String> = [
        "stop", "stop it", "stop that", "cancel", "cancel that", "abort", "never mind", "nevermind", "be quiet", "quiet", "shut up", "stil", "stop maar",
    ]
    private static let yesWords: Set<String> = [
        "yep", "yes sure", "yes ok", "yes okay", "yeah sure", "please do", "yes please do", "go for it", "ok doe maar",
        "yes", "yes please", "yes go ahead", "go ahead", "please go ahead", "do it", "yes do it", "confirm", "send it", "yes send it", "ja", "ja doe maar", "doe maar", "oui",
    ]
    /// "Yes, you can go ahead": a yes with only words of agreement around it. A loose "okay" or "sure" is not enough:
    /// people say that to each other all day, and videos too.
    static func isYes(_ command: String) -> Bool {
        if yesWords.contains(command) { return true }
        let words = command.split(separator: " ").map(String.init)
        let agree: Set<String> = ["yes", "yeah", "yep", "ok", "okay", "sure", "you", "can", "may", "go", "ahead", "please", "do", "it", "that", "send", "confirm", "absolutely", "of", "course", "now", "just", "for", "ja", "doe", "maar", "oui", "sir", "jarvis", "pip"]
        return words.count <= 8 && Set(words).isSubset(of: agree) && command.range(of: #"^(yes|yep|ja|oui|of course|absolutely)\b|\b(go ahead|do it|send it)\b"#, options: .regularExpression) != nil
    }
    private static let silentWords: Set<String> = [
        "stop talking", "don t talk", "don t talk back", "silent mode", "go silent", "be silent", "niet meer praten",
    ]
    private static let talkWords: Set<String> = [
        "talk back", "talk to me", "you can talk", "you can talk again", "start talking", "talk again", "speak again", "praat maar",
    ]
    private static let noWords: Set<String> = ["no", "no thanks", "no thank you", "don t", "do not", "nee", "non"]

    private enum Spoken { case ownVoice, called, stop, talking(Bool), whichBrain, brain(String), noOtherAccount, home, trick(Trick), yes(String), no, notForPip, request(named: Bool) }

    /// What a sentence is, decided on this Mac. Changes nothing, so it can also be asked while he is still pausing.
    private func sort(_ text: String) -> Spoken {
        let (words, named) = Self.words(text)
        let heard = SpeechAddressFilter.normalizedForComparison(text)
        // Its own voice, picked up by the microphone.
        if heard.split(separator: " ").count >= 3, speaker.isSpeaking || Date().timeIntervalSince(spokenUntil) < 3,
           lastSpoken.contains(heard) || (!AudioRoute.headphones && SelfVoice(lastSpoken).isEcho(text)) { return .ownVoice }
        let command = words.joined(separator: " ")

        // Only his name.
        if ["jarvis", "pip"].contains(command) { return .called }
        if Self.stopWords.contains(command) || StopWords.isMeant(text) { return .stop }
        if ["that s it", "that s all", "that is all", "that will be all", "that ll be all"].contains(command) { return .notForPip }
        // With "Only After Hey Pip" the rest is for him only when called, or in answer to what he just said.
        if onlyByName, !named, !speaker.isSpeaking, Date().timeIntervalSince(spokenUntil) > 8 {
            guard pending != nil, Date() < canConfirmByVoiceUntil, Self.isYes(command) || Self.noWords.contains(command) else { return .notForPip }
        }
        if Self.silentWords.contains(command) || Self.talkWords.contains(command) { return .talking(Self.talkWords.contains(command)) }
        if Homecoming.isMeant(command) { return .home }
        if let trick = Trick.parse(command), named || !trick.needsName || Date().timeIntervalSince(spokenUntil) < 30 { return .trick(trick) }
        if command.range(of: #"^(which|what) (model|subscription|account|claude account) (are you|do you|is|you)"#, options: .regularExpression) != nil { return .whichBrain }
        if command.count < 70, ["use", "switch", "change", "go", "can", "could", "please"].contains(words.first ?? "") {
            let accounts = ClaudeAccounts.extra()
            if let spec = Brain.fromSpeech(command, current: brain, accounts: accounts) { return .brain(spec) }
            if accounts.isEmpty, command.range(of: #"(other|second) (claude )?(account|subscription|claude)$"#, options: .regularExpression) != nil { return .noOtherAccount }
        }
        if let pending, Date() < canConfirmByVoiceUntil {
            // Not a yes that comes out of its own loudspeakers.
            let echo = !AudioRoute.headphones && (speaker.isSpeaking || Date().timeIntervalSince(spokenUntil) < 1) && lastSpoken.contains(command)
            if Self.isYes(command), !echo { return .yes(pending.command) }
            if Self.noWords.contains(command) { return .no }
        }
        // Long stories, filler and small talk never leave this Mac, unless Pip is called by name.
        // Within half a minute of an answer he is still in conversation with Pip.
        let talking = Date().timeIntervalSince(spokenUntil) < 30
        if !named, words.count > 90 || (!talking && !SpeechAddressFilter.isAddressed(text).addressed) { return .notForPip }
        // One loose word is mostly a scrap of something else. It must not stop what is running or cost a question back.
        if !named, words.count == 1, !(talking && lastAgentSummary.hasSuffix("?")), !LocalCommandRouter.instantChords.keys.contains(command) { return .notForPip }
        return .request(named: named)
    }

    private static func words(_ text: String) -> (words: [String], named: Bool) {
        var words = SpeechAddressFilter.normalizedForComparison(text).split(separator: " ").map(String.init)
        let named = CalledByName.isNamed(text)
        while let first = words.first, ["hey", "ok", "okay", "jarvis", "pip"].contains(first), words.count > 1 { words.removeFirst() }
        while let last = words.last, ["jarvis", "pip", "sir"].contains(last), words.count > 1 { words.removeLast() }
        return (words, named)
    }

    /// With "Only My Voice" a sentence is first checked for whose voice it is. "Stop" always counts.
    private func judge(_ text: String, sound: [Float]) {
        guard onlyMyVoice else { return handleSpoken(text, sound: sound) }
        let previous = judging, mixed = mixed
        self.mixed = false
        judging = Task {
            await previous?.value
            if case .stop = sort(text) { return handleSpoken(text, sound: sound) }
            // Mixed with his own voice from the loudspeakers it cannot be judged.
            guard mixed ? true : await isHis(sound) else {
                VoiceLog.write("someone else's voice")
                if pending != nil { blob.note("I did not recognise your voice") }
                return
            }
            handleSpoken(text, sound: sound)
            refresh()
        }
    }

    private func isHis(_ sound: [Float]) async -> Bool {
        guard onlyMyVoice else { return true }
        return await SpeakerVerifierController.shared.isOwner(sound) ?? true
    }

    private func handleSpoken(_ text: String, sound: [Float] = []) {
        let meant = sort(text)
        // A voice does not open a locked Mac: no mail read out, nothing sent, no yes.
        if MacPowerMonitor.isLocked {
            switch meant {
            case .stop: stopAll()
            case .ownVoice, .notForPip, .request(named: false): break
            default: Task { await say("The Mac is locked, sir.") }
            }
            return
        }
        switch meant {
        case .ownVoice: break
        case .called: if !isWorking { Task { await say("Yes, sir?") } }
        case .stop: stopAll()
        case .talking(let on): Task { await setTalking(on) }
        case .home: welcomeHome()
        case .trick(let what): perform(what)
        case .whichBrain: Task { await say("I am using \(await brainName()), sir.") }
        case .brain(let spec): Task { await setBrain(spec) }
        case .noOtherAccount: Task { await say("There is only one Claude account so far, sir. Add the other one in my menu, under Subscription and Model.") }
        case .yes(let command): approve(command)
        case .no:
            pending = nil
            Task { await say("Very well, sir. I left it.") }
        case .notForPip: VoiceLog.write("not for Pip (decided on this Mac)")
        case .request(let named):
            if named || SpeechAddressFilter.isAddressed(text).addressed { greeting?.cancel() }  // the rest of the welcome can wait
            // Talk that may be meant for someone else must not stop a task: it waits its turn and is then judged.
            let correction = ["no", "wait", "actually", "instead", "not", "nee", "wacht", "i"].contains(Self.words(text).words.first ?? "")
            submit(text, openMic: !named, correction: correction, sound: sound)
        }
    }

    /// One dictation after the other, in the order they were spoken.
    private func dictated(_ text: String, sound: [Float] = []) {
        if lessons != nil { return learnVoice(sound) }
        if onlyMyVoice { Task { await SpeakerVerifierController.shared.learnMore(sound, deviceID: SpeakerVerifierController.currentDefaultInputDeviceUID()) } }
        let previous = typing
        typing = Task {
            await previous?.value
            await type(text, sound: sound)
        }
    }

    /// Keeps the dictation for the nightly round, with what he changes in the text right after.
    private func remember(_ heard: String, typed: String, sound: [Float], place: DictationTone.Place, cfg: GlideConfig) {
        let app = NSRunningApplication(processIdentifier: place.pid)
        guard cfg.dictationLearns, !sound.isEmpty, let app, !cfg.excludedBundleIDs.contains(app.bundleIdentifier ?? ""),
              !PrivacyPolicy.isPrivacyProtected(appName: app.localizedName ?? "", bundleID: app.bundleIdentifier),
              !SecretScrubber.containsSecretRawOrDecoded(heard) else { return }
        let record = DictationRecord(style: place.tone.rawValue, seconds: Double(sound.count) / 16_000, heard: heard, typed: typed)
        Task.detached(priority: .utility) {
            do { try DictationMemory.shared.save(record, sound: sound) } catch { return VoiceLog.write("could not keep the dictation: \(error.localizedDescription)") }
            guard let edited = await EditWatch.follow(typed: typed, pid: place.pid) else { return }
            var record = record
            record.edited = edited
            try? DictationMemory.shared.save(record)
            VoiceLog.write("he corrected the text, kept for tonight")
        }
    }

    /// Types dictated text into the app in front, in the style of that app.
    @discardableResult
    private func type(_ spoken: String, sound: [Float]) async -> (text: String, pid: Int32)? {
        let stop = stops
        let place = DictationTone.current()
        if Date().timeIntervalSince(lastDictation) > 60 || place.pid != dictationPid { dictation.reset() }
        lastDictation = Date()
        dictationPid = place.pid
        let cfg = await engine.store.loadConfig()
        let text = DictationWords.fix(spoken, words: cfg.dictationWords)
        let begin = Date()
        var rewrite: (@Sendable (String) async -> String)?
        if cfg.allowCloud, cfg.dictationMatchesApp, cfg.dictationStyle != .verbatim, place.tone.rewrites {
            rewrite = { cleaned in
                let result = await place.tone.rewrite(cleaned, provider: cfg.provider, voice: cfg.dictationVoice)
                VoiceLog.write("dictation style: \(place.tone.rawValue), \(result.note), \(Int(Date().timeIntervalSince(begin) * 1000)) ms")
                return result.text
            }
        }
        let polish: (any ModelProvider)? = cfg.dictationStyle == .polish
            ? (try? ProviderFactory.make(spec: cfg.provider, allowCloud: cfg.allowCloud)) : nil
        switch await dictation.handle(text, style: cfg.dictationStyle, provider: polish, rewrite: rewrite) {
        case .type(let chunk):
            guard stop == stops else { return nil }  // Esc twice while it was being written out
            // He went to another app in the meantime: never type there.
            if rewrite != nil, NSWorkspace.shared.frontmostApplication?.processIdentifier != place.pid {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(chunk, forType: .string)
                blob.note("You switched apps. Text copied")
                VoiceLog.write("dictation: other app in front, text on the clipboard")
                return (chunk, place.pid)
            }
            lastWasPaste = rewrite != nil && chunk.contains("\n")
            if lastWasPaste, AXIsProcessTrusted() {
                let ok = await InputExecutor.paste(chunk)
                VoiceLog.write("pasted \(chunk.count) characters: \(ok ? "ok" : "failed")")
                if ok { remember(spoken, typed: chunk, sound: sound, place: place, cfg: cfg) }
                return ok ? (chunk, place.pid) : nil
            }
            let result = await InputExecutor.execute(.type(chunk), mode: .drive, snapshot: nil)
            VoiceLog.write("typed \(chunk.count) characters: \(result.ok ? "ok" : "failed")")
            if !result.ok || !AXIsProcessTrusted() {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(chunk, forType: .string)
                blob.note(AXIsProcessTrusted() ? "No text field here. Text copied" : "Text copied. Allow Pip under Accessibility")
            } else {
                remember(spoken, typed: chunk, sound: sound, place: place, cfg: cfg)
            }
            return (chunk, place.pid)  // when it did not work it is on the clipboard, and he is told
        case .erase where lastWasPaste:
            lastWasPaste = false
            _ = await InputExecutor.execute(.press("cmd+z"), mode: .drive, snapshot: nil)
        case .erase(let count):
            for _ in 0..<min(count, 4000) {
                _ = await InputExecutor.execute(.press("backspace"), mode: .drive, snapshot: nil)
            }
        case .undo:
            _ = await InputExecutor.execute(.press("cmd+z"), mode: .drive, snapshot: nil)
        case .insertLastAnswer:
            guard !lastAgentSummary.isEmpty else { return nil }
            _ = await InputExecutor.execute(.type(lastAgentSummary), mode: .drive, snapshot: nil)
        case .none:
            break
        }
        return nil
    }

    // MARK: - OverlaySink & DaemonUIHandler

    nonisolated func showAnnotations(_ annotations: [GuideAnnotation]) async {
        await MainActor.run {
            if self.canvasPanel == nil { self.setupPanels() }
            self.model.annotations = annotations
            self.canvasPanel?.orderFrontRegardless()
        }
    }

    nonisolated func showNumbers(_ elements: [ScreenElement]) async {
        await MainActor.run {
            if self.canvasPanel == nil { self.setupPanels() }
            self.model.numberedElements = elements
            self.canvasPanel?.orderFrontRegardless()
        }
    }

    nonisolated func hideNumbers() async {
        await MainActor.run {
            self.model.numberedElements = []
            if self.model.annotations.isEmpty {
                self.canvasPanel?.orderOut(nil)
            }
        }
    }

    nonisolated func setStatus(title: String, active: Bool) async {
        await MainActor.run {
            // Spoken requests keep their own count; this is for the ones that come from outside.
            self.workingForOthers = active && self.workingTurn == nil
            self.refresh()
        }
    }

    nonisolated func toggleOverlay(listen: Bool) async {
        await MainActor.run {
            self.onTogglePip?()
        }
    }

    nonisolated func hear(_ text: String, dictated: Bool) async {
        await MainActor.run {
            if dictated { self.dictated(text) } else if self.mode == .pip { self.handleSpoken(text) }
        }
    }

    nonisolated func clearAnnotations() async {
        await MainActor.run {
            self.model.annotations = []
            self.model.numberedElements = []
            self.canvasPanel?.orderOut(nil)
        }
    }
}

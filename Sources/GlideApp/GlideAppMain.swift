import AppKit
import AVFoundation
import GlideCore
import ServiceManagement

/// AppKit catches errors thrown on its main loop and goes on, but Swift's tasks do not survive that: the app dies a moment later,
/// somewhere else. This keeps the real reason in the log.
final class PipApplication: NSApplication {
    override func reportException(_ exception: NSException) {
        VoiceLog.write("hidden error: \(exception.name.rawValue), \((exception.reason ?? "").prefix(60)), \(exception.callStackSymbols.dropFirst(3).prefix(5).map { $0.split(separator: " ").dropFirst().prefix(3).joined(separator: " ") }.joined(separator: " < "))")
        super.reportException(exception)
    }
}

@main
@MainActor
final class GlideAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let store = StateStore()
    private var engine: EscalationEngine!
    private var overlay: OverlayController!
    private var daemon: DaemonServer?
    private var remoteServer: RemoteServer?
    private var remoteToggleItem: NSMenuItem?
    private var keepAwakeItem: NSMenuItem?
    private let inputMonitor = GlobalInputMonitor()
    private var pipMenu: NSMenu?
    private var pipItems: [NSMenuItem] = []
    private var askedPermissions = false
    private var talkItem: NSMenuItem?

    static func main() {
        let app = PipApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = GlideAppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        engine = EscalationEngine(store: store)
        overlay = OverlayController(engine: engine)
        overlay.onAgentWorkingChanged = { [weak self] working in
            guard let self else { return }
            Task {
                let cfg = await self.store.loadConfig()
                self.inputMonitor.setAgentWorking(working, mouseKillEnabled: cfg.mouseMoveKillSwitch)
            }
        }
        overlay.setupPanels()
        AXLiveCache.shared.startObserving()

        let dispatcher = DaemonDispatcher(engine: engine, uiHandler: overlay)
        let remote = RemoteServer(dispatcher: dispatcher)
        self.remoteServer = remote
        Task {
            await dispatcher.setRemoteServer(remote)
            await engine.setOverlaySink(overlay)
            await engine.setOnLookup { [weak overlay] in await overlay?.say("One moment, sir.", shown: false) }
            let cfg = await store.loadConfig()
            MacPowerMonitor.shared.setManualKeepAwake(cfg.remoteKeepAwake)
            self.keepAwakeItem?.state = cfg.remoteKeepAwake ? .on : .off
            let server = DaemonServer(socketPath: cfg.socketPath, dispatcher: dispatcher)
            do {
                try server.start()
                self.daemon = server
            } catch {
                overlay.tell("Daemon error: \(error.localizedDescription)")
            }
            if cfg.remoteEnabled {
                do {
                    try remote.start(bindHost: cfg.remoteBindHost, port: cfg.remotePort)
                    self.remoteToggleItem?.state = .on
                } catch {
                    overlay.tell("Remote error: \(error.localizedDescription)")
                }
            }
        }

        inputMonitor.onEmergencyStop = { [weak self] in
            Task { @MainActor in self?.overlay.stopAll() }
        }
        inputMonitor.onSecretCode = { [weak self] in
            Task { @MainActor in self?.overlay.tricks.secretCode() }
        }
        _ = overlay.tricks  // timers from before a restart go on
        inputMonitor.onHoldStart = { [weak self] in
            Task { @MainActor in self?.overlay.startDictation() }
        }
        inputMonitor.onHoldStop = { [weak self] cancelled in
            Task { @MainActor in self?.overlay.stopDictation(cancelled: cancelled) }
        }
        inputMonitor.mayUseFn = { Self.otherFnApp == nil }
        overlay.onTogglePip = { [weak self] in self?.togglePip() }
        buildMenuBar()
        Task {
            await firstRun()
            setPip(PipMode.saved)
            studyDaily()
        }
    }

    /// Once: what may leave this Mac, and whether the microphone stays open. Nothing listens before that.
    private func firstRun() async {
        var cfg = await store.loadConfig()
        guard !cfg.allowCloud, !UserDefaults.standard.bool(forKey: "askedFirst") else { return }
        NSApp.activate()
        let mind = NSAlert()
        let found = WarmClaude.executable() != nil
        mind.messageText = "May Pip use Claude?"
        mind.informativeText = "Speech becomes text on this Mac. What you ask or dictate, the text or picture of your screen it needs for that, and your notifications go to Claude, through your own Claude Code. If Claude is connected to your mail, calendar or tasks, Pip can look things up there."
            + (found ? "" : "\n\nClaude Code is not on this Mac yet. Install it, sign in, and choose Allow.")
        mind.addButton(withTitle: "Allow")
        mind.addButton(withTitle: "Not Now")
        if !found { mind.addButton(withTitle: "Get Claude Code") }
        var answer = mind.runModal()
        while answer == .alertThirdButtonReturn {
            if let page = URL(string: "https://claude.com/claude-code") { NSWorkspace.shared.open(page) }
            answer = mind.runModal()
        }
        cfg.allowCloud = answer == .alertFirstButtonReturn
        if cfg.allowCloud, !cfg.provider.contains("-cli:") { cfg.provider = "claude-cli:haiku" }
        try? await store.saveConfig(cfg)
        cloudItem?.state = cfg.allowCloud ? .on : .off
        overlay.brain = cfg.provider
        buildBrainMenu()

        let ears = NSAlert()
        ears.messageText = "Pip mode?"
        ears.informativeText = "Pip always listens and you just talk: \u{201C}Hey Pip, open my mail.\u{201D} Otherwise the microphone is only open while you hold Fn."
        ears.addButton(withTitle: "Pip Mode")
        ears.addButton(withTitle: "Only With Fn")
        PipMode.saved = ears.runModal() == .alertFirstButtonReturn ? .pip : .dictation

        let words = NSAlert()
        words.messageText = "Learn your words?"
        words.informativeText = "Pip keeps your dictations, sound too, on this Mac for 90 days. Every morning Claude reads the text and Pip learns the names it heard wrong. The sound never leaves this Mac."
        words.addButton(withTitle: "Learn")
        words.addButton(withTitle: "Not Now")
        cfg = await store.loadConfig()
        cfg.dictationLearns = words.runModal() == .alertFirstButtonReturn
        try? await store.saveConfig(cfg)
        UserDefaults.standard.set(true, forKey: "askedFirst")
    }

    /// Old dictations go, and once a day, while nobody is at the Mac, he learns from the new ones.
    private func studyDaily() {
        Task.detached(priority: .background) { [store] in
            while true {
                DictationMemory.shared.forgetOld()
                let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
                if DictationLearner.isDue(), idle > 600, await store.loadConfig().dictationLearns {
                    let names = UserDefaults.standard.string(forKey: "peopleFolder").map { People.names(root: $0) } ?? []
                    await DictationLearner.round(store: store, names: names.map { $0.replacingOccurrences(of: #"\s*\(his [^)]*\)"#, with: "", options: .regularExpression) })
                }
                try? await Task.sleep(for: .seconds(1_800))
            }
        }
    }

    private var cloudItem: NSMenuItem?

    @objc private func toggleCloud() {
        Task {
            var cfg = await store.loadConfig()
            cfg.allowCloud.toggle()
            try? await store.saveConfig(cfg)
            cloudItem?.state = cfg.allowCloud ? .on : .off
            if !cfg.allowCloud { WarmClaude.stopAll() }
        }
    }

    @objc private func chooseCalls(_ sender: NSMenuItem) {
        Task {
            var cfg = await store.loadConfig()
            cfg.calls = sender.representedObject as? String ?? "sir"
            try? await store.saveConfig(cfg)
            for item in sender.menu?.items ?? [] { item.state = item === sender ? .on : .off }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        inputMonitor.stop()
        remoteServer?.stop()
        daemon?.stop()
        AirPodsSound.shared.shutdown()
    }

    /// A dictation app that also answers to Fn. Two of them would type everything twice.
    private static var otherFnApp: String? {
        let known = ["com.seewillow.WillowMac", "com.electron.wispr-flow"]
        return NSWorkspace.shared.runningApplications.first { known.contains($0.bundleIdentifier ?? "") }?.localizedName
    }

    private let brainMenu = NSMenu()
    private var dictationItem: NSMenuItem?
    private var speechItems: [NSMenuItem] = []
    private var accountEmails: [String: String] = [:]

    private func buildMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(pipClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let menu = NSMenu()
        for mode in PipMode.allCases {
            let mi = NSMenuItem(title: mode.title, action: #selector(choosePip(_:)), keyEquivalent: "")
            mi.representedObject = mode.rawValue
            menu.addItem(mi)
            pipItems.append(mi)
        }
        menu.addItem(.separator())
        let talk = NSMenuItem(title: "Talks Back", action: #selector(toggleTalking), keyEquivalent: "")
        menu.addItem(talk)
        talkItem = talk
        overlay.onTalkingChanged = { [weak self] on in self?.talkItem?.state = on ? .on : .off }
        Task { talk.state = await store.loadConfig().speakReplies ? .on : .off }
        let cloud = NSMenuItem(title: "May Use Claude", action: #selector(toggleCloud), keyEquivalent: "")
        menu.addItem(cloud)
        cloudItem = cloud
        let callsMenu = NSMenu()
        for (title, word) in [("Sir", "sir"), ("Ma\u{2019}am", "ma'am"), ("No Title", "")] {
            let one = NSMenuItem(title: title, action: #selector(chooseCalls(_:)), keyEquivalent: "")
            (one.target, one.representedObject) = (self, word)
            callsMenu.addItem(one)
        }
        Task {
            let cfg = await store.loadConfig()
            cloud.state = cfg.allowCloud ? .on : .off
            for one in callsMenu.items { one.state = one.representedObject as? String == cfg.calls ? .on : .off }
        }
        let callsItem = NSMenuItem(title: "Calls You", action: nil, keyEquivalent: "")
        callsItem.submenu = callsMenu
        menu.addItem(callsItem)
        let speakers = NSMenuItem(title: "Sound from the Mac's Speakers", action: #selector(toggleMacSpeaker(_:)), keyEquivalent: "")
        speakers.state = MacSpeaker.shared.chosen ? .on : .off
        menu.addItem(speakers)
        let brainItem = NSMenuItem(title: "Subscription & Model", action: nil, keyEquivalent: "")
        brainItem.submenu = brainMenu
        menu.addItem(brainItem)
        overlay.onBrainChanged = { [weak self] _ in self?.buildBrainMenu() }
        Task {
            overlay.brain = await store.loadConfig().provider
            buildBrainMenu()
            await refreshAccounts()
        }
        dictationItem = menu.addItem(withTitle: "Dictate: hold Fn, or tap it twice", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Show Numbers", action: #selector(showNumbers), keyEquivalent: "n")
        menu.addItem(withTitle: "Clear Overlay", action: #selector(clearOverlay), keyEquivalent: "")
        menu.addItem(withTitle: "Stop Agent (Esc Esc)", action: #selector(stopAgent), keyEquivalent: ".")
        menu.addItem(.separator())

        let modeMenu = NSMenu()
        for mode in DelegationMode.allCases {
            let mi = NSMenuItem(title: "\(mode.displayName) — \(mode.shortDescription)", action: #selector(selectMode(_:)), keyEquivalent: "")
            mi.representedObject = mode.rawValue
            modeMenu.addItem(mi)
        }
        let modeItem = NSMenuItem(title: "Delegation Mode", action: nil, keyEquivalent: "")
        modeItem.submenu = modeMenu
        menu.addItem(modeItem)

        let voiceMenu = NSMenu()
        for vm in VoiceMode.allCases {
            let mi = NSMenuItem(title: "Mode: \(vm.displayName)", action: #selector(selectVoiceMode(_:)), keyEquivalent: "")
            mi.representedObject = vm.rawValue
            voiceMenu.addItem(mi)
        }
        voiceMenu.addItem(.separator())
        for ds in DictationStyle.allCases {
            let mi = NSMenuItem(title: "Dictation: \(ds.displayName)", action: #selector(selectDictationStyle(_:)), keyEquivalent: "")
            mi.representedObject = ds.rawValue
            voiceMenu.addItem(mi)
        }
        voiceMenu.addItem(.separator())
        let match = NSMenuItem(title: "Dictation: Match the App", action: #selector(toggleMatchApp(_:)), keyEquivalent: "")
        match.target = self
        Task { match.state = await store.loadConfig().dictationMatchesApp ? .on : .off }
        voiceMenu.addItem(match)
        voiceMenu.addItem(.sectionHeader(title: "Dictation Model"))
        for which in DictationModel.allCases {
            let mi = NSMenuItem(title: which.title, action: #selector(selectDictationModel(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = which.rawValue
            voiceMenu.addItem(mi)
            speechItems.append(mi)
        }
        voiceMenu.addItem(.separator())
        let words = NSMenuItem(title: "My Words…", action: #selector(editWords), keyEquivalent: "")
        words.target = self
        voiceMenu.addItem(words)
        let voice = NSMenuItem(title: "My Style…", action: #selector(editVoice), keyEquivalent: "")
        voice.target = self
        voiceMenu.addItem(voice)
        let learn = NSMenuItem(title: "Learn From My Dictations", action: #selector(toggleLearning(_:)), keyEquivalent: "")
        learn.target = self
        Task { learn.state = await store.loadConfig().dictationLearns ? .on : .off }
        voiceMenu.addItem(learn)
        let learned = NSMenuItem(title: "What Pip Learned", action: #selector(showLearned), keyEquivalent: "")
        learned.target = self
        voiceMenu.addItem(learned)
        Task { markDictationModel(await store.loadConfig().dictationModel) }
        let voiceItem = NSMenuItem(title: "Voice & Dictation", action: nil, keyEquivalent: "")
        voiceItem.submenu = voiceMenu
        menu.addItem(voiceItem)

        let remoteMenu = NSMenu()
        let toggleRemote = NSMenuItem(title: "Enable Remote Server (127.0.0.1)", action: #selector(toggleRemoteServer), keyEquivalent: "")
        self.remoteToggleItem = toggleRemote
        remoteMenu.addItem(toggleRemote)
        remoteMenu.addItem(withTitle: "Copy Pairing Token", action: #selector(copyPairingToken), keyEquivalent: "")
        remoteMenu.addItem(withTitle: "Rotate Pairing Token", action: #selector(rotatePairingToken), keyEquivalent: "")
        remoteMenu.addItem(withTitle: "Copy Remote URL", action: #selector(copyRemoteURL), keyEquivalent: "")
        remoteMenu.addItem(.separator())
        let awakeItem = NSMenuItem(title: "Keep Mac Awake", action: #selector(toggleKeepAwake), keyEquivalent: "")
        self.keepAwakeItem = awakeItem
        remoteMenu.addItem(awakeItem)
        let remoteItem = NSMenuItem(title: "Remote (iPhone / Tailscale)", action: nil, keyEquivalent: "")
        remoteItem.submenu = remoteMenu
        menu.addItem(remoteItem)

        menu.addItem(withTitle: "Start at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Pip", action: #selector(quit), keyEquivalent: "q")
        pipMenu = menu
        statusItem = item
    }

    /// Click: on or off. Right-click or Control-click: the menu.
    @objc private func pipClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            dictationItem?.title = Self.otherFnApp.map { "Dictate: hold right ⌘ (\($0) uses Fn)" } ?? "Dictate: hold Fn, or tap it twice"
            statusItem?.menu = pipMenu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            togglePip()
        }
    }

    private func togglePip() {
        setPip(PipMode.saved == .off ? PipMode.lastOn : .off)
    }

    /// macOS asks once per folder, the first time an app looks inside. Do that now, not in the middle of a task.
    private func askFolders() {
        DispatchQueue.global(qos: .utility).async {
            let results = ["Desktop", "Documents", "Downloads"].map { name in
                "\(name) \((try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/" + name)) != nil)"
            }
            VoiceLog.write("folders: " + results.joined(separator: ", "))
        }
    }

    /// Asks macOS for what is missing, and says out loud what still has to be done.
    private func askPermissions() {
        guard !askedPermissions else { return }
        askedPermissions = true
        Task {
            let microphone = await AVCaptureDevice.requestAccess(for: .audio)
            var now = PermissionManager.check()
            VoiceLog.write("permissions: microphone \(microphone), accessibility \(now.accessibility), keys \(now.inputMonitoring), screen \(now.screenRecording)")
            askFolders()
            var missing: [(name: String, key: String)] = []
            if !microphone { missing.append(("Microphone", "microphone")) }
            if !now.accessibility { missing.append(("Accessibility", "accessibility")) }
            if !now.inputMonitoring { missing.append(("Input Monitoring", "inputMonitoring")) }
            if !now.screenRecording { missing.append(("Screen Recording", "screenRecording")) }
            guard !missing.isEmpty else { return }
            await overlay.say("Sir, I still need your permission for \(missing.map(\.name).formatted(.list(type: .and))). Please switch on Pip in System Settings.")
            for item in missing {
                switch item.key {
                case "accessibility": _ = PermissionManager.check(promptAccessibility: true)
                case "inputMonitoring": PermissionManager.requestInputMonitoring()
                case "screenRecording": PermissionManager.requestScreenRecording()
                default:
                    if let link = PermissionManager.settingsURLs[item.key], let url = URL(string: link) { NSWorkspace.shared.open(url) }
                }
            }
            // Asking is what puts Pip in each list, so ask for everything at once and then wait.
            for _ in 0..<300 {
                try? await Task.sleep(for: .seconds(2))
                now = PermissionManager.check()
                if now.accessibility && now.inputMonitoring && now.screenRecording { break }
            }
            if PipMode.saved != .off { inputMonitor.start() }
            VoiceLog.write("permissions: microphone \(now.microphone), accessibility \(now.accessibility), keys \(now.inputMonitoring), screen \(now.screenRecording)")
        }
    }

    @objc private func choosePip(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = PipMode(rawValue: raw) else { return }
        setPip(mode)
    }

    private func setPip(_ mode: PipMode) {
        PipMode.saved = mode
        if mode != .off { PipMode.lastOn = mode }
        statusItem?.button?.image = mode.image
        statusItem?.button?.toolTip = "Pip: \(mode.title)"
        for item in pipItems { item.state = item.representedObject as? String == mode.rawValue ? .on : .off }
        inputMonitor.stop()
        if mode != .pip { overlay.sleep(mode) }
        if mode != .off {
            overlay.wake(mode)
            inputMonitor.start()
            askPermissions()
        }
    }

    /// One group per subscription, with its models. The one in use has a check mark.
    private func buildBrainMenu() {
        brainMenu.removeAllItems()
        func add(_ title: String, _ spec: String) {
            let item = NSMenuItem(title: title, action: #selector(chooseBrain(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = spec
            item.indentationLevel = 1
            item.state = spec == overlay.brain ? .on : .off
            brainMenu.addItem(item)
        }
        for id in [""] + ClaudeAccounts.extra() {
            let title = id.isEmpty ? "Claude (same as Claude Code)" : "Claude \(id.replacingOccurrences(of: "-", with: " "))"
            brainMenu.addItem(NSMenuItem.sectionHeader(title: accountEmails[id].map { "\(title): \($0)" } ?? title))
            for (name, model) in Brain.claudeModels { add(name, Brain.claude(model, account: id)) }
        }
        let login = NSMenuItem(title: "Add Claude Account…", action: #selector(addClaudeAccount), keyEquivalent: "")
        login.target = self
        brainMenu.addItem(login)
        brainMenu.addItem(NSMenuItem.sectionHeader(title: "ChatGPT"))
        for brain in Brain.chatGPT { add(brain.name.replacingOccurrences(of: "ChatGPT ", with: ""), brain.spec) }
    }

    private func refreshAccounts() async {
        for id in [""] + ClaudeAccounts.extra() {
            accountEmails[id] = await Task.detached { ClaudeAccounts.email(id) }.value ?? "not signed in"
        }
        buildBrainMenu()
    }

    @objc private func chooseBrain(_ sender: NSMenuItem) {
        guard let spec = sender.representedObject as? String else { return }
        Task { await overlay.setBrain(spec) }
    }

    @objc private func addClaudeAccount() {
        Task {
            await overlay.say("Sign in with your other Claude account in the browser, sir.")
            let id = await Task.detached { ClaudeAccounts.signIn() }.value
            await refreshAccounts()
            if let id {
                await overlay.setBrain(Brain.claude(Brain.claudeParts(overlay.brain)?.model ?? "haiku", account: id))
            } else {
                await overlay.say("That sign in was not finished, sir.")
            }
        }
    }

    @objc private func toggleMacSpeaker(_ sender: NSMenuItem) {
        MacSpeaker.shared.chosen.toggle()
        sender.state = MacSpeaker.shared.chosen ? .on : .off
    }

    @objc private func toggleTalking() {
        Task { await overlay.setTalking(talkItem?.state != .on) }
    }

    @objc private func showNumbers() {
        Task { _ = await engine.run(request: "show numbers", autoApprove: true) }
    }

    @objc private func clearOverlay() {
        Task { await overlay.clearAnnotations() }
    }

    @objc private func stopAgent() {
        overlay.stopAll()
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = DelegationMode(rawValue: raw) else { return }
        Task {
            var cfg = await store.loadConfig()
            cfg.delegationMode = mode
            try? await store.saveConfig(cfg)
        }
    }

    @objc private func selectVoiceMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let vm = VoiceMode(rawValue: raw) else { return }
        Task {
            var cfg = await store.loadConfig()
            cfg.voiceMode = vm
            try? await store.saveConfig(cfg)
            overlay.tell("Voice mode: \(vm.displayName)")
        }
    }

    /// Off: dictated text never leaves this Mac.
    @objc private func toggleMatchApp(_ sender: NSMenuItem) {
        let on = sender.state != .on
        sender.state = on ? .on : .off
        Task {
            var cfg = await store.loadConfig()
            cfg.dictationMatchesApp = on
            try? await store.saveConfig(cfg)
        }
    }

    @objc private func selectDictationModel(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let which = DictationModel(rawValue: raw) else { return }
        markDictationModel(which)
        Task { await overlay.setDictationModel(which) }
    }

    /// Names that dictation must spell right, one per line.
    @objc private func editWords() {
        Task {
            let now = await store.loadConfig().dictationWords.joined(separator: "\n")
            guard let new = edit("My words", "One name per line. Write “heard = written” when it sounds different.", now) else { return }
            var cfg = await store.loadConfig()
            cfg.dictationWords = new.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            try? await store.saveConfig(cfg)
        }
    }

    /// Off: nothing new is kept. What is there stays until its time is over.
    @objc private func toggleLearning(_ sender: NSMenuItem) {
        let on = sender.state != .on
        sender.state = on ? .on : .off
        Task {
            var cfg = await store.loadConfig()
            cfg.dictationLearns = on
            try? await store.saveConfig(cfg)
        }
    }

    @objc private func showLearned() {
        let file = VoiceLog.url.deletingLastPathComponent().appendingPathComponent("learning.md")
        if !FileManager.default.fileExists(atPath: file.path) { try? "Nothing yet. Pip studies your dictations every morning.\n".write(to: file, atomically: true, encoding: .utf8) }
        NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func editVoice() {
        Task {
            let now = await store.loadConfig().dictationVoice
            guard let new = edit("My style", "How you write. Used for dictated e-mails and chat messages.", now) else { return }
            var cfg = await store.loadConfig()
            cfg.dictationVoice = new.trimmingCharacters(in: .whitespacesAndNewlines)
            try? await store.saveConfig(cfg)
        }
    }

    private func edit(_ title: String, _ hint: String, _ text: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = hint
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 380, height: 240)
        let field = scroll.documentView as? NSTextView
        field?.isRichText = false
        field?.isAutomaticSpellingCorrectionEnabled = false
        field?.font = .systemFont(ofSize: 13)
        field?.string = text
        alert.accessoryView = scroll
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn ? field?.string : nil
    }

    private func markDictationModel(_ which: DictationModel) {
        for item in speechItems { item.state = item.representedObject as? String == which.rawValue ? .on : .off }
    }

    @objc private func selectDictationStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let ds = DictationStyle(rawValue: raw) else { return }
        Task {
            var cfg = await store.loadConfig()
            cfg.dictationStyle = ds
            try? await store.saveConfig(cfg)
            overlay.tell("Dictation style: \(ds.displayName)")
        }
    }

    @objc private func toggleLoginItem() {
        if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
        } else {
            try? SMAppService.mainApp.register()
        }
    }

    @objc private func toggleRemoteServer() {
        guard let remote = remoteServer else { return }
        let currentlyOn = remote.status().running
        Task {
            var cfg = await store.loadConfig()
            if currentlyOn {
                remote.stop()
                cfg.remoteEnabled = false
                try? await store.saveConfig(cfg)
                self.remoteToggleItem?.state = .off
            } else {
                do {
                    try remote.start(bindHost: cfg.remoteBindHost, port: cfg.remotePort)
                    cfg.remoteEnabled = true
                    try? await store.saveConfig(cfg)
                    self.remoteToggleItem?.state = .on
                } catch {
                    overlay.tell("Remote error: \(error.localizedDescription)")
                }
            }
        }
    }

    @objc private func copyPairingToken() {
        let token = RemoteAuth.getOrCreateToken()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(token, forType: .string)
    }

    @objc private func rotatePairingToken() {
        let token = remoteServer?.rotateTokenAndDisconnect() ?? RemoteAuth.rotateToken()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(token, forType: .string)
    }

    @objc private func copyRemoteURL() {
        Task {
            let cfg = await store.loadConfig()
            let ts = TailscaleHelper.status()
            let url = ts.httpsURL ?? "http://\(cfg.remoteBindHost):\(cfg.remotePort)"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url, forType: .string)
        }
    }

    @objc private func toggleKeepAwake() {
        let next = !MacPowerMonitor.shared.isKeepAwakeActive
        MacPowerMonitor.shared.setManualKeepAwake(next)
        keepAwakeItem?.state = next ? .on : .off
        Task {
            var cfg = await store.loadConfig()
            cfg.remoteKeepAwake = next
            try? await store.saveConfig(cfg)
        }
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }
}

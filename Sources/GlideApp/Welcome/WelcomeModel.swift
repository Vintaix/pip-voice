import AppKit
import GlideCore
import Observation

@MainActor
@Observable
final class WelcomeModel {
    let steps: [WelcomeStep]
    private(set) var step: WelcomeStep
    private(set) var hasClaude = WarmClaude.executable() != nil
    private(set) var granted = WelcomePermission.granted()
    private(set) var loading: Double?
    private(set) var loadFailed = false
    private(set) var heard = ""
    private(set) var mode: PipMode
    let face = BlobModel()

    @ObservationIgnored private var asked: Set<WelcomePermission> = []
    @ObservationIgnored var onAnswer: ((WelcomeStep, Bool) async -> Void)?
    @ObservationIgnored var onGranted: (() -> Void)?
    @ObservationIgnored var onRetry: (() -> Void)?
    @ObservationIgnored var onDone: (() -> Void)?

    init(steps: [WelcomeStep], mode: PipMode) {
        self.steps = steps
        self.mode = mode
        step = steps[0]
        face.pip = .reading
        face.dots.asleep = true
    }

    var missing: [WelcomePermission] { WelcomePermission.allCases.filter { !granted.contains($0) } }
    var isReady: Bool { loading == nil && !loadFailed }

    func answer(_ yes: Bool) async {
        let answered = step
        if answered == .ears { mode = yes ? .pip : .dictation }
        next()
        await onAnswer?(answered, yes)
    }

    func next() {
        guard let at = steps.firstIndex(of: step), at + 1 < steps.count else { onDone?(); return }
        step = steps[at + 1]
        face.pip = step == .tryOut && mode == .pip ? .rested : .reading
        face.dots.roll()
    }

    func allow(_ permission: WelcomePermission) async {
        let again = !asked.insert(permission).inserted
        await permission.ask(again: again)
        look()
    }

    func getClaude() {
        if let page = URL(string: "https://claude.com/claude-code") { NSWorkspace.shared.open(page) }
    }

    func heard(_ text: String) { if step == .tryOut { heard = text } }

    func heard(_ levels: [Float]) {
        guard step == .tryOut else { return }
        face.dots.add(levels, own: false)
    }

    /// Runs as long as the window is open: everything here changes outside it.
    func watch() async {
        try? await Task.sleep(for: .milliseconds(500))
        face.dots.asleep = false
        var round = 0
        while !Task.isCancelled {
            look()
            round += 1
            if round.isMultiple(of: 9) { face.dots.blink() }
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    private func look() {
        let now = WelcomePermission.granted()
        if now != granted {
            granted = now
            onGranted?()
        }
        if !hasClaude { hasClaude = WarmClaude.executable() != nil }
        loading = SpeechLoad.shared.fraction
        loadFailed = SpeechLoad.shared.failed
        face.phase = step == .tryOut && isReady ? .listening : .pip
    }
}

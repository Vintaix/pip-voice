import AppKit
import GlideCore

/// Watches for what pops up and tells him: aloud while Pip is always listening, otherwise as a short note at Pip.
@MainActor
final class Announcer {
    private let say: (String) async -> Void
    private let show: (String) -> Void
    private let mayTalk: () -> Bool
    private let provider: () async -> String?
    private let excluded: () async -> [String]
    private var watching: Task<Void, Never>?
    private var talking: Task<Void, Never>?
    private var waiting: [String] = []
    private var seen: [(text: String, at: Date)] = []
    /// What came by lately, for "what did I miss".
    private(set) var history: [(text: String, at: Date)] = []

    var on: Bool {
        get { UserDefaults.standard.object(forKey: "pipNotifies") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "pipNotifies") }
    }

    init(say: @escaping (String) async -> Void, show: @escaping (String) -> Void, mayTalk: @escaping () -> Bool, provider: @escaping () async -> String?, excluded: @escaping () async -> [String]) {
        (self.say, self.show, self.mayTalk, self.provider, self.excluded) = (say, show, mayTalk, provider, excluded)
    }

    func start() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            var t3 = T3Events(), round = 0, onScreen: [Popup] = []
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.on else { continue }
                let now = await Task.detached(priority: .utility) { PopupReader.banners() }.value
                var new = now.filter { !onScreen.contains($0) && !$0.app.hasPrefix("T3 Code") }
                if !new.isEmpty {
                    let hidden = await self.excluded()
                    new = new.filter { PrivacyPolicy.mayRead(notificationOf: $0.app, excluded: hidden) }
                }
                onScreen = now
                if !new.isEmpty { self.judge(new) }
                round += 1
                if round % 3 == 0 {
                    let (next, events) = await Task.detached(priority: .utility) { [t3] in
                        var t3 = t3
                        let events = t3.news()
                        return (t3, events)
                    }.value
                    t3 = next
                    if !events.isEmpty {
                        let front = await Task.detached { PopupReader.frontWindow() }.value
                        // He is looking at that thread already.
                        for event in events where !(front.app.hasPrefix("T3 Code") && front.title.contains(event.title) && Self.idle < 60) { self.tell(event.spoken, from: "T3 Code") }
                    }
                }
                if !self.waiting.isEmpty, Self.idle < 5, !MacPowerMonitor.isLocked { self.welcomeBack() }
            }
        }
    }

    func stop() {
        watching?.cancel()
        watching = nil
    }

    private static var idle: Double { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }

    private func judge(_ popups: [Popup]) {
        let fresh = popups.filter { one in !seen.contains { $0.text == one.app + one.title + one.body && Date().timeIntervalSince($0.at) < 600 } }
        seen = seen.suffix(60) + fresh.map { ($0.app + $0.title + $0.body, Date()) }
        guard !fresh.isEmpty else { return }
        VoiceLog.write("popped up: \(fresh.map(\.app).joined(separator: ", "))")
        Task {
            guard let provider = await provider() else { return }
            guard let lines = await PopupJudge.ask(fresh, provider: provider) else {
                // Claude is away: only the name of the app.
                return fresh.forEach { tell("Sir, something came in from \($0.app).", from: $0.app) }
            }
            VoiceLog.write("worth telling: \(lines.count) of \(fresh.count)")
            lines.forEach { tell($0, from: fresh.first?.app ?? "") }
        }
    }

    private func tell(_ text: String, from app: String) {
        history = history.suffix(30) + [(text, Date())]
        // Nobody there: keep it until he is back.
        guard Self.idle < 300, !MacPowerMonitor.isLocked else { return waiting.append(text) }
        speak(text)
    }

    /// One after the other. Never aloud in a call.
    private func speak(_ text: String) {
        let before = talking
        talking = Task {
            await before?.value
            if mayTalk(), AudioRoute.otherAppUsingMicrophone == nil { await say(text) } else { show(text) }
        }
    }

    private func welcomeBack() {
        let all = waiting
        waiting = []
        guard all.count > 1 else { return all.forEach(speak) }
        let short = all.suffix(3).map { $0.replacingOccurrences(of: #"^Sir, "#, with: "", options: .regularExpression) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        speak("Welcome back, sir. While you were away: \(short.joined(separator: " "))\(all.count > 3 ? " And \(all.count - 3) more." : "")")
    }

    func missed() -> String {
        let lately = history.filter { Date().timeIntervalSince($0.at) < 6 * 3600 }.suffix(4).map { $0.text.replacingOccurrences(of: #"^Sir, "#, with: "", options: .regularExpression) }
        return lately.isEmpty ? "Nothing important came in, sir." : lately.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

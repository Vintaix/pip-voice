import AppKit
import GlideCore

/// Timers, the clock and the surprises. All of it happens on this Mac, without Claude.
@MainActor
final class PipTricks {
    private let blob: DictationBlob
    private let say: (String) async -> Void
    /// Says it once nobody is talking any more.
    private let sayNext: (String) async -> Void
    private let news: Announcer

    init(blob: DictationBlob, news: Announcer, say: @escaping (String) async -> Void, sayNext: @escaping (String) async -> Void) {
        (self.blob, self.news, self.say, self.sayNext) = (blob, news, say, sayNext)
        timers = (UserDefaults.standard.array(forKey: Self.key) as? [[String: Any]] ?? []).compactMap {
            guard let end = $0["end"] as? Date, end > Date() else { return nil }
            return Countdown(end: end, name: ($0["name"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
        watchTimers()
        watchNewYear()
    }

    func `do`(_ trick: Trick) async {
        VoiceLog.write("trick: \(String(describing: trick).prefix { $0 != "(" })")
        switch trick {
        case .timer(let seconds, let name):
            let timer = Countdown(end: Date().addingTimeInterval(seconds + 0.4), name: name)
            timers.append(timer)
            watchTimers()
            blob.play(.countdown(end: timer.end))
            await say(name.map { "I will tell you in \(Trick.spoken(seconds)): \($0)." } ?? "\(Trick.spoken(seconds).capitalizedFirst), sir.")
        case .timerLeft:
            guard let next = timers.min(by: { $0.end < $1.end }) else { return await say("No timer is running, sir.") }
            blob.play(.countdown(end: next.end))
            await say("\(Trick.spoken(next.end.timeIntervalSinceNow).capitalizedFirst) left\(next.name.map { ", for \($0)" } ?? "").")
        case .timerOff:
            let count = timers.count
            timers = []
            watchTimers()
            blob.endShow()
            await say(count == 0 ? "No timer was running, sir." : count == 1 ? "The timer is off." : "All \(count) timers are off.")
        case .clock:
            let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
            let time = String(format: "%d:%02d", now.hour ?? 0, now.minute ?? 0)
            blob.play(.text(time))
            await say("It is \(time), sir.")
        case .song:
            guard let now = await Task.detached(operation: { SpotifyPlayer.nowPlaying() }).value else { return await say("Spotify is not playing, sir.") }
            blob.play(.ticker(PipShow.plain("\(now.title) - \(now.artist)")))
            await say("\(now.title), by \(now.artist).")
        case .readAloud:
            guard let text = await Self.selection() else { return await say("Select the text first, sir.") }
            await say(String(text.prefix(4_000)))
        case .night:
            _ = await Task.detached { SpotifyPlayer.set(playing: false) }.value
            await say("Good night, sir.")
            try? await Task.sleep(for: .seconds(2.5))
            blob.sleep()
        case .cleanSlate:
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let others = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isHidden && $0.processIdentifier != front }
            others.forEach { $0.hide() }
            let now = NSWorkspace.shared.frontmostApplication
            now?.hide()
            away = others + (now.map { [$0] } ?? [])
            await say("Clean slate, sir. Say bring it back when you want your windows.")
        case .bringBack:
            // After a restart the list is gone: then everything that is hidden.
            if away.isEmpty { away = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.isHidden } }
            guard !away.isEmpty else { return await say("Nothing is hidden, sir.") }
            away.forEach { $0.unhide() }
            _ = away.last?.activate()
            away = []
            await say("As you left it, sir.")
        case .party:
            blob.play(.dance, for: 25)
            async let music = SpotifyPlayer.play(kind: "playlist", query: "house party")
            await say("House party protocol, sir.")
            if await !music.ok, await !SpotifyPlayer.start(song: "spotify:track:0DiWol3AO6WpXZgp0goxAV") { VoiceLog.write("party: no music") }  // One More Time, Daft Punk
        case .dance: blob.play(.dance)
        case .dice:
            let face = Int.random(in: 1...6)
            blob.play(.dice(face))
            try? await Task.sleep(for: .seconds(1.4))
            await say("\(["One", "Two", "Three", "Four", "Five", "Six"][face - 1]), sir.")
        case .coin:
            let heads = Bool.random()
            blob.play(.coin(heads: heads))
            try? await Task.sleep(for: .seconds(1.6))
            await say(heads ? "Heads, sir." : "Tails, sir.")
        case .thanks:
            blob.play(.heart)
            await say(["Always, sir.", "A pleasure, sir.", "At your service, sir.", "You are too kind, sir."].randomElement()!)
        case .selfDestruct:
            blob.play(.selfDestruct)
            await say("Self destruct in five seconds, sir. It was an honour.")
            try? await Task.sleep(for: .seconds(4.4))
            guard blob.isShowing else { return }  // he said stop
            NSSound(named: "Submarine")?.play()
            try? await Task.sleep(for: .seconds(2.6))
            await say("Only joking, sir.")
        case .notify(let on):
            news.on = on
            await say(on ? "I will tell you what comes in, sir." : "I will keep quiet about it, sir. Say notify me again when you want it back.")
        case .waiting: await say(Homecoming.t3Waiting()?.spoken ?? "I could not look into T3 Code, sir.")
        case .oneEar: await say(await AirPodsSound.shared.evenOutNow() ? "Is that better, sir?" : "The sound does not go to your AirPods, sir.")
        case .missed: await say(news.missed())
        case .podBay:
            blob.play(.eye)
            await say("I'm sorry, sir. I'm afraid I can't do that.")
        case .barrelRoll:
            for _ in 0..<20 where blob.isBusy { try? await Task.sleep(for: .milliseconds(100)) }
            blob.roll()
        case .life:
            blob.play(.life(PipLife()))
        case .matrix:
            blob.play(.matrix)
            await say("Follow the white rabbit, sir.")
        case .ironMan:
            blob.play(.reactor)
            await say("Power at one hundred per cent, sir.")
        case .fireworks: blob.play(.fireworks)
        case .surprise:
            let all: [Trick] = [.dance, .selfDestruct, .podBay, .barrelRoll, .life, .matrix, .ironMan, .fireworks]
            await self.do(all.filter { $0 != lastSurprise }.randomElement()!)
        case .morning: break  // the controller knows what waits for him
        }
        if case .surprise = trick {} else { lastSurprise = trick }
    }
    private var lastSurprise: Trick?
    private var away: [NSRunningApplication] = []

    /// Up up down down left right left right B A, anywhere.
    func secretCode() {
        blob.rainbow.toggle()
        VoiceLog.write("secret code: rainbow \(blob.rainbow)")
        blob.play(.fireworks, for: 4)
        Task { await say(blob.rainbow ? "Thirty extra lives, sir." : "Back to normal, sir.") }
    }

    // MARK: - Timers

    private struct Countdown { let end: Date, name: String? }
    private static let key = "pipTimers"
    private var timers: [Countdown] = [] {
        didSet { UserDefaults.standard.set(timers.map { ["end": $0.end, "name": $0.name ?? ""] as [String: Any] }, forKey: Self.key) }
    }
    private var clock: Task<Void, Never>?

    /// Waits for the first timer. The last ten seconds are on Pip's dots.
    private func watchTimers() {
        clock?.cancel()
        guard let next = timers.min(by: { $0.end < $1.end }) else { return }
        clock = Task {
            let last = min(10, next.end.timeIntervalSinceNow)
            guard await Self.wait(until: next.end.addingTimeInterval(-last)) else { return }
            if last > 3 { blob.play(.countdown(end: next.end), for: last) }
            guard await Self.wait(until: next.end) else { return }
            VoiceLog.write("a timer is done")
            let words = next.name.map { "Sir, it is time: \($0)." } ?? "Time is up, sir."
            Task {
                blob.play(.fireworks, for: 4)
                NSSound(named: "Glass")?.play()
                try? await Task.sleep(for: .milliseconds(900))
                await sayNext(words)
            }
            timers.removeAll { $0.end == next.end }
            watchTimers()
        }
    }

    /// By the clock on the wall, so it also works after the Mac has slept.
    private static func wait(until date: Date) async -> Bool {
        while date.timeIntervalSinceNow > 0 {
            try? await Task.sleep(for: .seconds(min(20, date.timeIntervalSinceNow)))
            if Task.isCancelled { return false }
        }
        return !Task.isCancelled
    }

    /// Ten seconds before midnight on the last evening of the year.
    private func watchNewYear() {
        guard let midnight = Calendar.current.nextDate(after: Date(), matching: DateComponents(month: 1, day: 1, hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime) else { return }
        Task {
            while midnight.timeIntervalSinceNow > 10 { try? await Task.sleep(for: .seconds(min(600, midnight.timeIntervalSinceNow - 10))) }
            guard midnight.timeIntervalSinceNow > 0 else { return watchNewYear() }  // the Mac slept through it
            blob.play(.newYear(midnight), for: midnight.timeIntervalSinceNow + 20)
            _ = await Self.wait(until: midnight.addingTimeInterval(0.3))
            await sayNext("Happy New Year, sir.")
            try? await Task.sleep(for: .seconds(60))
            watchNewYear()
        }
    }

    // MARK: - Selected text

    private static func selection() async -> String? {
        if let text = await Task.detached(operation: { TextEditor.selection() }).value { return text }
        // Some apps only give it through the clipboard. What was on it goes back.
        let board = NSPasteboard.general, before = board.changeCount
        let kept = (board.pasteboardItems ?? []).map { old -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in old.types { if let data = old.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        _ = await InputExecutor.execute(.press("cmd+c"), mode: .drive, snapshot: nil)
        for _ in 0..<10 where board.changeCount == before { try? await Task.sleep(for: .milliseconds(40)) }
        guard board.changeCount != before else { return nil }
        let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        board.clearContents()
        board.writeObjects(kept)
        return text.flatMap { $0.isEmpty ? nil : $0 }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

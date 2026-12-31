import AppKit
import ApplicationServices
import Foundation
import os

/// Plays music by telling Spotify what to play. No clicking: its play button is also the pause button.
public enum SpotifyPlayer {
    static let kinds: Set<String> = ["song", "artist", "album", "playlist"]
    private static let bundleID = "com.spotify.client"

    static var running: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first }

    /// Finds the best result for `query` in Spotify's own search and starts it. Leaves the app you work in on top if it can.
    public static func play(kind: String, query: String) async -> (ok: Bool, message: String) {
        guard kinds.contains(kind), !query.isEmpty, query.count < 200 else { return (false, "Nothing to play.") }
        if let known = Self.known.withLock({ $0[kind + ":" + query.lowercased()] }) { return await start(known) }
        let found = await find(kind: kind, query: query)
        guard let uri = found.uri else { return (false, found.message) }
        let result = await start(uri)
        if result.ok { Self.known.withLock { $0[kind + ":" + query.lowercased()] = uri } }
        return result
    }

    /// Songs found since the app started: asking for one again plays it at once.
    private static let known = OSAllocatedUnfairLock(initialState: [String: String]())

    /// Looks something up without playing it.
    public static func find(kind: String, query: String) async -> (uri: String?, message: String) {
        stopped.withLock { $0 = false }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return (nil, "Spotify is not installed.") }
        guard let words = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let search = URL(string: "spotify:search:\(words)") else { return (nil, "Could not search for that.") }
        let part = kind == "song" ? "track" : kind
        let before = NSWorkspace.shared.frontmostApplication
        // Asked at the same time. Spotify's own page is quicker and knows every song, but is empty when Spotify is covered.
        let book = OSAllocatedUnfairLock<(id: String, title: String)?>(initialState: nil)
        let reading = Task {
            let hit = await SongBook.find(kind: kind, query: query)
            book.withLock { $0 = hit }
        }
        defer { reading.cancel() }
        for inFront in [false, true] {
            // Behind other windows Spotify stops drawing its page. A background app may not bring it forward itself, `open` may.
            if inFront {
                await reading.value
                if let hit = book.withLock({ $0 }) { return ("spotify:\(part):\(hit.id)", hit.title) }
                _ = MacOSBridge.runProcess("/usr/bin/open", args: ["-b", bundleID], timeout: 5)
            }
            defer {
                if inFront, let path = before?.bundleURL?.path, before?.bundleIdentifier != bundleID { _ = MacOSBridge.runProcess("/usr/bin/open", args: ["-a", path], timeout: 5) }
            }
            let setup = NSWorkspace.OpenConfiguration()
            setup.activates = inFront
            guard let spotify = try? await NSWorkspace.shared.open([search], withApplicationAt: app, configuration: setup) else { continue }
            let pid = spotify.processIdentifier
            _ = AccessibilityReader.askForContent(pid: pid, bundleID: bundleID)
            let begin = Date()
            var parts = 0, asked = false
            while Date().timeIntervalSince(begin) < (inFront ? 5 : 2.5) {
                if stopped.withLock({ $0 }) { return (nil, "Stopped.") }
                let waited = Date().timeIntervalSince(begin)
                if waited > 0.5, parts < 40, let hit = book.withLock({ $0 }) { return ("spotify:\(part):\(hit.id)", hit.title) }
                if waited > 0.35, parts > 0, parts < 40, !asked { asked = AccessibilityReader.askAgain(pid: pid) }
                if !inFront, waited > (asked ? 1.6 : 0.9), parts < 40 { break }  // an empty page: hidden
                try? await Task.sleep(for: .milliseconds(120))
                var page: String?
                let found = links(pid: pid, part: part, parts: &parts, page: &page)
                // The page of the search before this one can still be there.
                if let page, !isPage(page, of: query) { continue }
                guard let hit = best(found, for: query) ?? (waited > 1.2 ? found.first : nil) else { continue }
                return ("spotify:\(part):\(hit.id)", hit.title)
            }
        }
        return (nil, "No \(kind) found in Spotify for \(query).")
    }

    /// Starts one known song. Opens Spotify when needed.
    public static func start(song uri: String) async -> Bool { await start(uri).ok }

    /// Definite play or pause. Nil when Spotify is not the player, so the keyboard key has to do it.
    public static func set(playing: Bool) -> Bool? {
        guard running != nil else { return nil }
        let now = script("tell application id \"\(bundleID)\" to return player state as text")
        guard now.ok else { return nil }
        if (now.text == "playing") == playing { return playing ? true : nil }
        if !playing && now.text != "playing" { return nil }  // something else is making the sound
        return script("tell application id \"\(bundleID)\" to \(playing ? "play" : "pause")").ok
    }

    /// Title and artist of what plays now.
    public static func nowPlaying() -> (title: String, artist: String)? {
        guard running != nil else { return nil }
        let now = script("tell application id \"\(bundleID)\" to return (player state as text) & linefeed & (name of current track) & linefeed & (artist of current track)")
        let lines = now.text.components(separatedBy: "\n")
        guard now.ok, lines.count >= 3, lines[0] == "playing" else { return nil }
        return (lines[1].replacingOccurrences(of: #"\s+-\s+.*$|\s*\(.*?\)"#, with: "", options: .regularExpression), lines[2])
    }

    /// Set when he says stop: a search takes seconds.
    static let stopped = OSAllocatedUnfairLock(initialState: false)

    /// The result he means: a title that is in his words, as early in them as possible ("Billie Jean Michael Jackson" is not a song called Michael Jackson).
    public static func best(_ found: [(id: String, title: String)], for query: String) -> (id: String, title: String)? {
        let fit = found.filter { matches(title: $0.title, query: query) }
        let real = fit.filter { !isOtherVersion(title: $0.title, query: query) }
        let words = tokens(query)
        func place(_ title: String) -> Int { tokens(title).first.flatMap { words.firstIndex(of: $0) } ?? words.count }
        return (real.isEmpty ? fit : real).enumerated().min { (place($0.element.title), $0.offset) < (place($1.element.title), $1.offset) }?.element
    }

    /// The address of a results page belongs to this search.
    public static func isPage(_ address: String, of query: String) -> Bool {
        let shown = address.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? address
        return tokens(shown.replacingOccurrences(of: "+", with: " ")) == tokens(query)
    }

    /// All words of the title, without "- Remastered 2011" or "(feat. …)", are in the question.
    static func matches(title: String, query: String) -> Bool {
        let core = title.replacingOccurrences(of: #"\s+-\s+.*$|\(.*?\)|\[.*?\]"#, with: "", options: .regularExpression)
        let wanted = Set(tokens(query)), has = tokens(core)
        return !has.isEmpty && has.allSatisfy(wanted.contains)
    }

    /// A live recording, remix or karaoke track he did not ask for.
    static func isOtherVersion(title: String, query: String) -> Bool {
        let asked = Set(tokens(query)), has = tokens(title)
        return ["live", "karaoke", "remix", "instrumental", "cover", "tribute", "sped", "slowed", "acoustic", "demo"].contains { has.contains($0) && !asked.contains($0) }
    }

    private static func tokens(_ s: String) -> [String] {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "").split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func start(_ uri: String) async -> (ok: Bool, message: String) {
        let told = script("tell application id \"\(bundleID)\" to play track \"\(uri)\"", timeout: 60)  // the first time macOS asks permission
        guard told.ok else { return (false, "Spotify did not let me start it: \(told.text.prefix(120))") }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(150))
            let now = script("tell application id \"\(bundleID)\" to return (player state as text) & linefeed & (id of current track) & linefeed & (name of current track) & linefeed & (artist of current track)")
            let lines = now.text.components(separatedBy: "\n")
            guard lines.count >= 4, lines[0] == "playing", !uri.contains(":track:") || lines[1] == uri else { continue }
            let title = lines[2].replacingOccurrences(of: #"\s+-\s+.*$|\s*\(.*?\)"#, with: "", options: .regularExpression)
            return (true, "Playing \(title) by \(lines[3]), sir.")
        }
        return (false, "Spotify did not start playing.")
    }

    private static func script(_ source: String, timeout: TimeInterval = 5) -> (ok: Bool, text: String) {
        let r = MacOSBridge.runProcess("/usr/bin/osascript", args: ["-e", source], timeout: timeout)
        return (r.exitCode == 0, (r.exitCode == 0 ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Links to a song, artist, album or playlist on Spotify's page, from top to bottom.
    private static func links(pid: Int32, part: String, parts: inout Int, page: inout String?) -> [(id: String, title: String)] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window = AccessibilityReader.copyElement(app, attr: kAXMainWindowAttribute as CFString)
            ?? AccessibilityReader.copyChildren(app).first else { return [] }
        var out: [(id: String, title: String)] = []
        var search: String?
        var left = 3000
        let stop = Date().addingTimeInterval(0.8)
        var roles: [String: Int] = [:], odd: [String] = []
        func walk(_ el: AXUIElement, _ depth: Int) {
            left -= 1
            if VoiceLog.tracing {
                let role = AccessibilityReader.copyString(el, attr: kAXRoleAttribute as CFString) ?? "?"
                roles[role, default: 0] += 1
                var u: CFTypeRef?
                if odd.count < 12, AXUIElementCopyAttributeValue(el, kAXURLAttribute as CFString, &u) == .success, let url = u as? URL { odd.append("\(role) \(url.absoluteString.prefix(90))") }
            }
            guard left > 0, depth < 70, out.count < 12, Date() < stop else { return }
            var ref: CFTypeRef?
            if AccessibilityReader.copyString(el, attr: kAXRoleAttribute as CFString) == "AXLink",
               AXUIElementCopyAttributeValue(el, kAXURLAttribute as CFString, &ref) == .success, let url = ref as? URL {
                let path = url.pathComponents
                if search == nil, let at = path.firstIndex(of: "search"), at + 1 < path.count { search = path[at + 1] }
                if let at = path.firstIndex(of: part), at + 1 < path.count, path[at + 1].range(of: "^[A-Za-z0-9]{22}$", options: .regularExpression) != nil {
                    let title = [kAXTitleAttribute, kAXDescriptionAttribute].lazy.compactMap { AccessibilityReader.copyString(el, attr: $0 as CFString) }.first { !$0.isEmpty }
                        ?? text(in: el)
                    out.append((path[at + 1], title))
                }
            }
            for child in AccessibilityReader.copyChildren(el) { walk(child, depth + 1) }
        }
        walk(window, 0)
        parts = 3000 - left
        page = search
        VoiceLog.trace("spotify \(part) links: \(out.count), \(3000 - left) parts, first: \(out.first?.title ?? "-")")
        if VoiceLog.tracing { VoiceLog.trace("roles \(roles.sorted { $0.value > $1.value }.prefix(8)) urls \(odd)") }
        return out
    }

    private static func text(in el: AXUIElement) -> String {
        AccessibilityReader.copyChildren(el).compactMap { AccessibilityReader.copyString($0, attr: kAXValueAttribute as CFString) }.joined(separator: " ")
    }
}

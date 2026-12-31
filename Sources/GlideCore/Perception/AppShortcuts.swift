import AppKit
import ApplicationServices
import Foundation
import os

/// Every Mac app lists its keyboard shortcuts in its menus. Pip reads them once per version of an app, in the background,
/// so it can do most things in one go, also in an app that is not in front yet. It also tells the safety check what a shortcut does.
public enum AppShortcuts {
    struct Entry: Codable, Sendable { var name: String, version: String, keys: [String: String] }  // "cmd+n": "New Task"

    private static let file = VoiceLog.url.deletingLastPathComponent().appendingPathComponent("shortcuts.json")
    private static let known = OSAllocatedUnfairLock<[String: Entry]>(initialState:
        (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: file))) ?? [:])

    /// Ways into an app that its menus do not show. Quick switchers take a name and Return.
    private static let extra: [String: String] = [
        "notion.id": "cmd+p finds and opens any page by name",
        "md.obsidian": "cmd+o finds and opens any note by name, cmd+p runs any command by name, cmd+shift+f searches in all notes",
        "com.automattic.beeper.desktop": "cmd+k finds and opens any chat by name",
        "com.spotify.client": "cmd+k searches",
        "com.apple.finder": "cmd+shift+g goes to a folder by path",
    ]

    // MARK: - Reading

    /// Reads the menus of the running apps that are new or were updated. Slow and patient: never while something else is going on.
    public static func learnRunning() async {
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular { await learn(app) }
    }

    public static func learn(_ app: NSRunningApplication) async {
        guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier, app.isFinishedLaunching, AXIsProcessTrusted() else { return }
        let build = app.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleVersion"] as? String } ?? "?"
        let version = build + "/2"  // the number goes up when Pip reads them differently
        guard known.withLock({ $0[id]?.version != version }) else { return }
        let begin = Date()
        var keys: [String: String] = [:]
        for (chord, title) in read(pid: app.processIdentifier) {
            // On AZERTY the menus write cmd+2 as cmd+é.
            let key = chord.split(separator: "+").last.map(String.init) ?? ""
            if key.count == 1, let char = key.first, !char.isNumber, let digit = await InputExecutor.digit(on: char) {
                keys[chord.dropLast() + digit] = title
            } else if key.allSatisfy(\.isASCII) { keys[chord] = title }
        }
        guard keys.count >= 3 else { return }
        let entry = Entry(name: app.localizedName ?? id, version: version, keys: keys)
        let all = known.withLock { list in
            list[id] = entry
            return list
        }
        VoiceLog.write("learned \(keys.count) shortcuts of \(app.localizedName ?? id) in \(Int(Date().timeIntervalSince(begin) * 1000)) ms")
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Menus filled with his own things (pages he visited, windows, people) are left out.
    private static let personal = ["history", "bookmarks", "favorites", "favourites", "window", "services", "recent", "geschiedenis", "bladwijzers", "venster", "historique", "signets", "fenêtre"]
    /// The model knows these.
    private static let common: Set<String> = ["cmd+c", "cmd+v", "cmd+x", "cmd+z", "cmd+shift+z", "cmd+a", "cmd+h", "cmd+opt+h", "cmd+q", "cmd+m", "cmd+shift+opt+v"]

    private static func read(pid: Int32) -> [String: String] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let bar = AccessibilityReader.copyElement(app, attr: kAXMenuBarAttribute as CFString) else { return [:] }
        var out: [String: String] = [:]
        let stop = Date().addingTimeInterval(4)
        func walk(_ el: AXUIElement, _ depth: Int) {
            for child in AccessibilityReader.copyChildren(el) {
                guard Date() < stop, out.count < 90 else { return }
                let title = (AccessibilityReader.copyString(child, attr: kAXTitleAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let low = title.lowercased()
                if personal.contains(low) || low.hasPrefix("recent") || low.hasPrefix("open recent") { continue }
                if !title.isEmpty, title.count <= 48, let chord = chord(of: child), !common.contains(chord), out[chord] == nil {
                    out[chord] = title.replacingOccurrences(of: "…", with: "").components(separatedBy: .newlines).joined(separator: " ")
                }
                if depth < 4 { walk(child, depth + 1) }
            }
        }
        for menu in AccessibilityReader.copyChildren(bar).dropFirst() {  // the first one is the Apple menu
            let title = (AccessibilityReader.copyString(menu, attr: kAXTitleAttribute as CFString) ?? "").lowercased()
            if !personal.contains(where: title.contains) { walk(menu, 0) }
        }
        return out
    }

    private static func chord(of item: AXUIElement) -> String? {
        let char = AccessibilityReader.copyString(item, attr: "AXMenuItemCmdChar" as CFString)
        func number(_ name: String) -> Int? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, name as CFString, &ref) == .success else { return nil }
            return (ref as? NSNumber)?.intValue
        }
        return chord(char: char, glyph: number("AXMenuItemCmdGlyph"), modifiers: number("AXMenuItemCmdModifiers") ?? 0)
    }

    /// The way macOS describes a menu shortcut, turned into the way Pip presses it.
    public static func chord(char: String?, glyph: Int?, modifiers: Int) -> String? {
        let glyphs = [2: "tab", 11: "return", 13: "return", 23: "backspace", 27: "esc", 100: "left", 101: "right", 104: "up", 106: "down"]
        let odd = ["\u{F700}": "up", "\u{F701}": "down", "\u{F702}": "left", "\u{F703}": "right", "\r": "return", "\u{3}": "return", "\t": "tab", " ": "space",
                   "\u{8}": "backspace", "\u{7F}": "backspace", "\u{1B}": "esc", "←": "left", "→": "right", "↑": "up", "↓": "down"]
        var key: String
        if let glyph, let name = glyphs[glyph] { key = name } else if let char, let name = odd[char] { key = name } else {
            guard let char, char.count == 1, let c = char.unicodeScalars.first, c.value > 32, c.value < 0xE000, c != "+" else { return nil }
            key = char.lowercased()
        }
        if modifiers & 8 == 0 { key = "cmd" + (modifiers & 1 != 0 ? "+shift" : "") + (modifiers & 2 != 0 ? "+opt" : "") + (modifiers & 4 != 0 ? "+ctrl" : "") + "+" + key } else {
            let held = (modifiers & 1 != 0 ? "shift+" : "") + (modifiers & 2 != 0 ? "opt+" : "") + (modifiers & 4 != 0 ? "ctrl+" : "")
            guard !held.isEmpty else { return nil }
            key = held + key
        }
        return key
    }

    // MARK: - Using

    /// What a shortcut does in an app, if its menus say so.
    static func title(of chord: String, in bundleID: String?) -> String? {
        guard let bundleID, let keys = known.withLock({ $0[bundleID]?.keys }) else { return nil }
        let wanted = parts(chord)
        return keys.first { parts($0.key) == wanted }?.value
    }

    static func parts(_ chord: String) -> Set<String> {
        Set(chord.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map {
            switch $0 { case "command", "meta", "super": "cmd"; case "option", "alt": "opt"; case "control": "ctrl"; case "enter", "kp_enter", "linefeed": "return"; case "spacebar": "space"; case "delete": "backspace"; default: String($0) }
        })
    }

    /// For the model: the shortcuts of the app in front and of the apps he names.
    static func lines(goal: String, front: String?) -> String {
        let all = known.withLock { $0 }
        let said = compact(goal)
        var ids = all.filter { id, entry in
            let name = compact(entry.name.replacingOccurrences(of: #"\(.*?\)| Desktop"#, with: "", options: .regularExpression))
            return id != front && name.count >= 3 && said.contains(name)
        }.keys.sorted()
        if ids.count > 3 { ids = Array(ids.prefix(3)) }
        if let front { ids.insert(front, at: 0) }
        return ids.compactMap { id in
            let entry = all[id], tip = extra[id]
            guard entry != nil || tip != nil else { return nil }
            let name = entry?.name ?? NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName ?? id
            let keys = (entry?.keys ?? [:]).sorted { $0.key.count == $1.key.count ? $0.key < $1.key : $0.key.count < $1.key.count }.prefix(60).map { "\($0.key) \($0.value)" }
            return "SHORTCUTS \(name): " + ((tip.map { [$0] } ?? []) + keys).joined(separator: "; ")
        }.joined(separator: "\n")
    }

    private static func compact(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
}

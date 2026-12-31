import AppKit
import Foundation

/// Turns what a person says ("my browser", "the Notion app", "beeper") into an app that is installed here.
public enum AppFinder {
    private static let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                                  "/System/Library/CoreServices", NSHomeDirectory() + "/Applications"]
    private static let coreServices: Set<String> = ["Finder"]

    /// Name to path of every installed app. Read from disk each time (a few ms), so a new app counts at once.
    public static func installed() -> [String: String] {
        var found: [String: String] = [:]
        func list(_ folder: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] }
        // Some makers put their apps in a folder of their own.
        let own = ["/Applications", NSHomeDirectory() + "/Applications"].flatMap { root in
            list(root).filter { !$0.contains(".") && $0 != "Utilities" }.map { root + "/" + $0 }
        }
        for folder in folders + own {
            for file in list(folder) where file.hasSuffix(".app") {
                let name = String(file.dropLast(4))
                if folder.hasSuffix("CoreServices"), !coreServices.contains(name) { continue }
                if found[name] == nil { found[name] = folder + "/" + file }
            }
        }
        // And an app that runs from somewhere else.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let path = app.bundleURL?.path, path.hasSuffix(".app") {
                let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                if found[name] == nil { found[name] = path }
            }
        }
        return found
    }

    public static func defaultApp(_ link: String) -> String? {
        URL(string: link).flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }?.path
    }

    /// True when this app is in front. By its identifier: macOS runs Safari from another path than the one it is installed in.
    static func isInFront(_ path: String?) -> Bool {
        guard let path, let front = NSWorkspace.shared.frontmostApplication else { return false }
        return front.bundleURL?.path == path || (front.bundleIdentifier != nil && front.bundleIdentifier == Bundle(path: path)?.bundleIdentifier)
    }

    public static func path(for spoken: String) -> String? {
        if spoken.hasPrefix("/"), spoken.hasSuffix(".app") { return nil }  // a real path is handled as before
        let name = clean(spoken)
        guard !name.isEmpty else { return nil }
        switch name {
        case "browser", "webbrowser", "internet", "internetbrowser", "defaultbrowser": return defaultApp("https://example.com")
        case "mail", "email", "inbox", "mailapp", "emails", "mails": return defaultApp("mailto:a@example.com")
        case "settings", "systempreferences", "preferences": return installed()["System Settings"]
        default: break
        }
        let apps = installed().map { (key: compact($0.key), path: $0.value) }
        if let hit = apps.first(where: { $0.key == name }) { return hit.path }
        guard name.count >= 3 else { return nil }
        let partial = apps.filter { $0.key.hasPrefix(name) || (name.count >= 5 && $0.key.contains(name)) }
        if let hit = partial.min(by: { $0.key.count < $1.key.count }) { return hit.path }
        guard name.count >= 4 else { return nil }
        // One or two letters misheard.
        let close = apps.map { (path: $0.path, off: distance($0.key, name)) }.min { $0.off < $1.off }
        if let close, close.off <= (name.count >= 7 ? 2 : 1) { return close.path }
        return nil
    }

    static func clean(_ spoken: String) -> String {
        var words = spoken.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let before: Set<String> = ["up", "my", "the", "a", "an", "to", "de", "het", "mijn"]
        let after: Set<String> = ["app", "application", "please", "now", "window", "again", "sir"]
        while let w = words.first, before.contains(w), words.count > 1 { words.removeFirst() }
        while let w = words.last, after.contains(w), words.count > 1 { words.removeLast() }
        return words.joined()
    }

    private static func compact(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }

    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard abs(a.count - b.count) <= 2 else { return 9 }
        var row = Array(0...b.count)
        for i in 1...max(1, a.count) where !a.isEmpty {
            var corner = row[0]
            row[0] = i
            for j in 1...max(1, b.count) where !b.isEmpty {
                let next = min(row[j] + 1, row[j - 1] + 1, corner + (a[i - 1] == b[j - 1] ? 0 : 1))
                corner = row[j]
                row[j] = next
            }
        }
        return row[b.count]
    }

    /// One line for the model, so it uses names that exist.
    public static func summary() -> String {
        let browser = defaultApp("https://example.com").map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? "Safari"
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        return "OPEN APPS: \(running.joined(separator: ", "))\nINSTALLED APPS: \(installed().keys.sorted().joined(separator: ", "))\nDEFAULT BROWSER: \(browser)"
    }
}

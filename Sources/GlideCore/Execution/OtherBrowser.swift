import AppKit
import Foundation
import os

/// The open tabs of Safari, Chrome, Brave, Edge, Vivaldi and Arc, through AppleScript. macOS asks once per browser whether that is allowed.
/// Firefox does not offer this; there the screen is used.
enum OtherBrowser {
    enum Family { case safari, chromium, arc }
    static let known: [(id: String, family: Family)] = [
        ("com.apple.Safari", .safari), ("com.google.Chrome", .chromium), ("com.brave.Browser", .chromium), ("com.microsoft.edgemac", .chromium),
        ("com.vivaldi.Vivaldi", .chromium), ("org.chromium.Chromium", .chromium), ("company.thebrowser.Browser", .arc),
    ]
    /// After a no, or when a browser does not answer, it is left alone for a while.
    private static let resting = OSAllocatedUnfairLock(initialState: [String: Date]())

    /// The one in front, otherwise his usual one, otherwise one that is open. Nil when that is Cra or a browser that cannot be asked.
    static func current() -> (id: String, family: Family)? {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let one = known.first(where: { $0.id == front }) { return one }
        if front == CraPage.bundleID { return nil }
        let open = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if let usual = AppFinder.defaultApp("https://example.com").flatMap({ Bundle(path: $0)?.bundleIdentifier }) {
            if usual == CraPage.bundleID, CraBrowser.running { return nil }
            if open.contains(usual) { return known.first { $0.id == usual } }
        }
        return CraBrowser.running ? nil : known.first { open.contains($0.id) }
    }

    static func listing(_ one: (id: String, family: Family)) -> String {
        let (name, now) = switch one.family {
        case .safari: ("name", "index of current tab of w")
        case .chromium: ("title", "active tab index of w")
        case .arc: ("title", "0")
        }
        return """
            set t to character id 9
            set out to ""
            tell application id "\(one.id)"
                repeat with w in windows
                    try
                        set wid to id of w
                        set now to \(now)
                        set names to \(name) of tabs of w
                        set links to URL of tabs of w
                        repeat with i from 1 to count of names
                            set out to out & wid & t & i & t & (i = now) & t & (item i of links) & t & (item i of names) & linefeed
                        end repeat
                    end try
                end repeat
            end tell
            return out
            """
    }

    static func read(_ text: String, from id: String) -> [CraPage.Tab] {
        var front: Substring?
        return text.split(separator: "\n").compactMap { line in
            let part = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
            guard part.count == 5, Int(part[1]) != nil else { return nil }
            if front == nil { front = part[0] }  // the windows come from front to back
            return CraPage.Tab(id: "\(id)|\(part[0])|\(part[1])", title: String(part[4]), url: String(part[3]), active: part[2] == "true" && part[0] == front, loaded: true)
        }
    }

    static func tabs() -> [CraPage.Tab]? { current().flatMap(tabs(of:)) }
    static func tabs(of one: (id: String, family: Family)) -> [CraPage.Tab]? { ask(one.id, listing(one)).map { read($0, from: one.id) } }

    static func show(_ tab: CraPage.Tab) -> Bool {
        let part = tab.id.split(separator: "|").map(String.init)
        guard part.count == 3, let one = known.first(where: { $0.id == part[0] }), let place = Int(part[2]), part[1].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return false }
        let window = Int(part[1]) != nil ? part[1] : "\"\(part[1])\""
        let choose = switch one.family {
        case .safari: "set current tab of window id \(window) to tab \(place) of window id \(window)"
        case .chromium: "set active tab index of window id \(window) to \(place)"
        case .arc: "tell window id \(window) to tell tab \(place) to select"
        }
        return ask(one.id, "tell application id \"\(one.id)\"\n\(choose)\n\(one.family == .arc ? "" : "set index of window id \(window) to 1\n")activate\nend tell") != nil
    }

    /// The text of the page in front. Only Safari gives it without a setting for developers.
    static func text() -> String? {
        guard let one = current(), one.family == .safari else { return nil }
        return text(of: one)
    }

    static func text(of one: (id: String, family: Family)) -> String? { ask(one.id, "tell application id \"\(one.id)\" to return text of current tab of front window") }

    static func address() -> String? {
        guard let one = current() else { return nil }
        return ask(one.id, "tell application id \"\(one.id)\" to return URL of \(one.family == .safari ? "current tab" : "active tab") of front window")
    }

    /// macOS has already said yes for this browser, so a slow answer is the browser and not the question.
    private static func may(_ id: String) -> Bool {
        guard let target = NSAppleEventDescriptor(bundleIdentifier: id).aeDesc else { return false }
        return AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, false) == noErr
    }

    private static func ask(_ id: String, _ script: String) -> String? {
        guard resting.withLock({ $0[id] ?? .distantPast }) < Date(), NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == id }) else { return nil }
        let r = MacOSBridge.runProcess("/usr/bin/osascript", args: ["-e", script], timeout: may(id) ? 4 : 20)  // the first time macOS asks whether this is allowed
        guard r.exitCode == 0 else {
            resting.withLock { $0[id] = Date().addingTimeInterval(60) }
            VoiceLog.write("tabs of \(id): exit \(r.exitCode)")
            return nil
        }
        return r.stdout.trimmingCharacters(in: .newlines)
    }
}

/// The tabs of the browser he uses.
enum Tabs {
    static func all() -> [CraPage.Tab]? { OtherBrowser.current() != nil ? OtherBrowser.tabs() : CraPage.tabs() }
    static var possible: Bool { OtherBrowser.current() != nil || CraBrowser.running }

    static func lines() -> String? {
        guard OtherBrowser.current() != nil else { return CraBrowser.running ? CraPage.tabLines() : nil }
        return OtherBrowser.tabs().flatMap { $0.isEmpty ? nil : CraPage.lines($0) }
    }

    static func show(_ name: String) -> (ok: Bool, message: String) {
        guard OtherBrowser.current() != nil else { return CraPage.showTab(name) }
        guard let all = OtherBrowser.tabs() else { return (false, "I could not read the tabs.") }
        guard let hit = name.hasPrefix("#") ? all.first(where: { $0.id == name.dropFirst() }) : CraPage.best(name, in: all) else { return (false, "No open tab is called \(name).") }
        return OtherBrowser.show(hit) ? (true, "\(hit.title.prefix(50)) is in front.") : (false, "The tab could not be shown.")
    }
}

/// For `glide tabs`, and to check a browser from the command line.
public enum Browsing {
    /// `id`: the bundle of a browser, otherwise the one he uses.
    public static func tabs(of id: String? = nil) -> [String]? {
        if let id {
            guard let one = OtherBrowser.known.first(where: { $0.id == id }) else { return nil }
            return OtherBrowser.tabs(of: one)?.map { "\($0.active ? "*" : " ") \($0.title) (\($0.host)) #\($0.id)" }
        }
        return Tabs.lines().map { $0.components(separatedBy: "\n") }
    }

    public static func show(_ name: String, in id: String? = nil) -> Bool {
        guard let id, let one = OtherBrowser.known.first(where: { $0.id == id }) else { return Tabs.show(name).ok }
        return OtherBrowser.tabs(of: one).flatMap { CraPage.best(name, in: $0) }.map(OtherBrowser.show) ?? false
    }

    public static func safariText() -> String? { OtherBrowser.known.first.flatMap(OtherBrowser.text(of:)) }
    public static func windows() -> String { Surroundings.windowLines(excluded: PrivacyPolicy.defaultExcludedBundleIDs) }
    public static func pointer() -> String? { Surroundings.underPointer() }
}

/// The whole text of what is in front, also what is out of sight.
public enum PageText {
    static let most = 24_000

    /// Google Sheets draws its cells as a picture. The same sheet as text, for whoever is signed in there.
    public static func sheet(_ address: String, as kind: String) -> String? {
        guard let id = address.range(of: #"(?<=docs\.google\.com/spreadsheets/)(u/\d+/)?d/[A-Za-z0-9_-]{20,}"#, options: .regularExpression) else { return nil }
        let page = address.range(of: #"(?<=[#&?]gid=)\d+"#, options: .regularExpression).map { "&gid=" + address[$0] } ?? ""
        return "https://docs.google.com/spreadsheets/\(address[id])/gviz/tq?tqx=out:\(kind)\(page)"
    }

    /// Without the empty columns and rows at the end.
    public static func trimmed(_ csv: String) -> String {
        csv.split(separator: "\n").map { $0.replacingOccurrences(of: #"(,"")+$"#, with: "", options: .regularExpression) }.filter { $0 != "\"\"" && !$0.isEmpty }.enumerated().map { "\($0 + 1): \($1)" }.joined(separator: "\n")
    }

    public static func read(_ snapshot: ScreenSnapshot, most: Int = 24_000, excluded: [String] = PrivacyPolicy.defaultExcludedBundleIDs) -> String? {
        guard !PrivacyPolicy.isPrivacyProtected(appName: snapshot.appName, bundleID: snapshot.bundleIdentifier, excludedBundleIDs: excluded) else { return nil }
        if let tab = snapshot.pageTab {
            if let link = snapshot.pageURL.flatMap({ sheet($0, as: "csv") }), let cells = CraPage.fetch(link, tab: tab) { return "Cells of this sheet, row by row:\n" + String(trimmed(cells).prefix(most)) }
            return CraPage.text(tab: tab, most: most)
        }
        if OtherBrowser.known.contains(where: { $0.id == snapshot.bundleIdentifier }) {
            if let link = OtherBrowser.address().flatMap({ sheet($0, as: "html") }) { return "This sheet is drawn as a picture. open_url \(link) shows its cells as text; go back with tab afterwards." }
            if let text = OtherBrowser.text(), !text.isEmpty { return String(text.prefix(most)) }
        }
        return AccessibilityReader.windowText(pid: snapshot.pid, most: most)
    }
}

import AppKit
import ApplicationServices
import Foundation

/// More than the window in front: where the pointer is, which windows are open, and on which screen.
public enum Surroundings {
    struct Window: Sendable { let pid: Int32, app: String, title: String, frame: ScreenRect }

    /// From front to back, without the ones that must stay private.
    static func windows(excluded: [String] = PrivacyPolicy.defaultExcludedBundleIDs) -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { one in
            guard one[kCGWindowLayer as String] as? Int == 0, let pid = one[kCGWindowOwnerPID as String] as? Int32, let app = one[kCGWindowOwnerName as String] as? String,
                  let box = (one[kCGWindowBounds as String] as? [String: Any]).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }), box.width > 160, box.height > 120,
                  !PrivacyPolicy.isPrivacyProtected(appName: app, bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, excludedBundleIDs: excluded) else { return nil }
            return Window(pid: pid, app: app, title: one[kCGWindowName as String] as? String ?? "", frame: ScreenRect(x: box.minX, y: box.minY, width: box.width, height: box.height))
        }
    }

    /// All screens, counted from the top left of the main one, as windows and clicks are.
    static func screens() -> [(name: String, frame: ScreenRect)] {
        let high = NSScreen.screens.first?.frame.maxY ?? 0
        return NSScreen.screens.map { ($0.localizedName, topLeft($0.frame, mainHeight: high)) }
    }

    /// AppKit counts from the bottom of the main screen, everything else from the top.
    public static func topLeft(_ r: CGRect, mainHeight: Double) -> ScreenRect { ScreenRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height) }

    /// The screen that shows most of this window. Nil when it is on none of them.
    public static func screen(showing window: ScreenRect, of screens: [ScreenRect]) -> Int? {
        func shared(_ s: ScreenRect) -> Double {
            max(0, min(s.x + s.width, window.x + window.width) - max(s.x, window.x)) * max(0, min(s.y + s.height, window.y + window.height) - max(s.y, window.y))
        }
        return screens.indices.max { shared(screens[$0]) < shared(screens[$1]) }.flatMap { shared(screens[$0]) > 0 ? $0 : nil }
    }

    static func frontWindow(of pid: Int32) -> ScreenRect? { windows().first { $0.pid == pid }?.frame }

    static func windowLines(excluded: [String]) -> String {
        let all = screens()
        return windows(excluded: excluded).prefix(14).map { one in
            let at = screen(showing: one.frame, of: all.map(\.frame)).map { " (screen \($0 + 1))" } ?? ""
            return "\(one.app)\(one.title.isEmpty ? "" : " \"\(one.title.prefix(60))\"")\(all.count > 1 ? at : "")"
        }.joined(separator: "; ")
    }

    /// "What is this?", "the thing under my mouse".
    public static func pointsAt(_ request: String) -> Bool {
        request.lowercased().range(of: #"\b(this|that|here|these|those|it)\b(?!'s)|\b(mouse|pointer|cursor|pointing|hovering|underneath|behind)\b"#, options: .regularExpression) != nil
    }

    /// What the pointer is on, in whichever window, on whichever screen.
    static func underPointer(excluded: [String] = PrivacyPolicy.defaultExcludedBundleIDs) -> String? {
        guard let at = CGEvent(source: nil)?.location else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(at.x), Float(at.y), &hit) == .success, let hit else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        let app = NSRunningApplication(processIdentifier: pid)
        guard !PrivacyPolicy.isPrivacyProtected(appName: app?.localizedName ?? "", bundleID: app?.bundleIdentifier, excludedBundleIDs: excluded) else { return nil }
        // Up until something has a name: the text in a button, the picture in a link.
        var one: AXUIElement? = hit, parts: [String] = []
        for _ in 0 ..< 5 {
            guard let now = one, parts.count < 3, !AccessibilityReader.isSecure(now) else { break }
            let role = AccessibilityReader.copyString(now, attr: kAXRoleAttribute as CFString) ?? ""
            if ["AXWindow", "AXWebArea", "AXApplication"].contains(role) { break }
            let words = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { AccessibilityReader.copyString(now, attr: $0 as CFString) } + [AccessibilityReader.copyValueString(now) ?? ""]
            if let name = words.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }), !parts.contains(where: { $0.contains(name.prefix(200)) }) { parts.append("\(role.dropFirst(2)) \"\(name.prefix(200))\"") }
            one = AccessibilityReader.copyElement(now, attr: kAXParentAttribute as CFString)
        }
        if parts.isEmpty, let near = AccessibilityReader.text(under: hit, most: 400), !near.isEmpty { parts.append("\"\(near)\"") }
        let window = AccessibilityReader.copyElement(hit, attr: kAXWindowAttribute as CFString).flatMap { AccessibilityReader.copyString($0, attr: kAXTitleAttribute as CFString) } ?? ""
        return "\(parts.isEmpty ? "something without a name (need_vision shows it)" : parts.joined(separator: " in ")), in \(app?.localizedName ?? "an app")\(window.isEmpty ? "" : " \"\(window.prefix(60))\"") at \(Int(at.x)) \(Int(at.y))"
    }
}

extension AccessibilityReader {
    /// All text of the window in front, from top to bottom, also what is out of sight when the app tells it.
    static func frontTitle(pid: Int32) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        return copyElement(app, attr: kAXFocusedWindowAttribute as CFString).flatMap { copyString($0, attr: kAXTitleAttribute as CFString) }
    }

    static func windowText(pid: Int32, most: Int) -> String? {
        guard pid > 0, let owner = NSRunningApplication(processIdentifier: pid),
              !PrivacyPolicy.isPrivacyProtected(appName: owner.localizedName ?? "", bundleID: owner.bundleIdentifier) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        guard let window = copyElement(app, attr: kAXFocusedWindowAttribute as CFString) ?? copyElement(app, attr: kAXMainWindowAttribute as CFString) else { return nil }
        return text(under: window, most: most)
    }

    static func text(under root: AXUIElement, most: Int) -> String? {
        var out: [String] = [], size = 0, seen = 0
        let begin = CFAbsoluteTimeGetCurrent()
        func walk(_ el: AXUIElement, _ depth: Int) {
            guard depth < 60, size < most, seen < 9_000, CFAbsoluteTimeGetCurrent() - begin < 1.5 else { return }
            seen += 1
            let role = copyString(el, attr: kAXRoleAttribute as CFString) ?? ""
            if isSecure(el) || role == "AXMenuBar" { return }
            if ["AXStaticText", "AXTextArea", "AXTextField", "AXHeading"].contains(role) {
                let text = ((copyValueString(el) ?? "").isEmpty ? copyString(el, attr: kAXTitleAttribute as CFString) ?? "" : copyValueString(el) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, out.last != text { out.append(text); size += text.count + 1 }
                if role != "AXHeading" || !text.isEmpty { return }
            }
            copyChildren(el).forEach { walk($0, depth + 1) }
        }
        walk(root, 0)
        return out.isEmpty ? nil : String(out.joined(separator: "\n").prefix(most))
    }
}

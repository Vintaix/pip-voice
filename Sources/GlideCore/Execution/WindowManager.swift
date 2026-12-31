import AppKit
import ApplicationServices
import Foundation

/// Instant macOS Accessibility window manager (halves, quarters, thirds, center, maximize, next display).
public enum WindowManager {
    /// Opens the app when it is not there yet, brings it to the front and waits for its window, so one line is enough.
    public static func arrange(appName: String?, layout: WindowTile) async -> (ok: Bool, message: String) {
        guard let name = appName, !name.isEmpty, let path = AppFinder.path(for: name) else { return tile(appName: appName, layout: layout) }
        let opened = MacOSBridge.openApp(name)
        guard opened.ok else { return opened }
        let begin = Date()
        while Date().timeIntervalSince(begin) < 6 {
            if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == path || ($0.bundleIdentifier != nil && $0.bundleIdentifier == Bundle(path: path)?.bundleIdentifier) }), window(of: app) != nil {
                return tile(app, layout: layout)
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return (false, "\(name) has no window to move.")
    }

    private static func window(of app: NSRunningApplication) -> AXUIElement? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        return AccessibilityReader.copyElement(element, attr: kAXFocusedWindowAttribute as CFString)
            ?? AccessibilityReader.copyElement(element, attr: kAXMainWindowAttribute as CFString)
    }

    public static func tile(appName: String?, layout: WindowTile) -> (ok: Bool, message: String) {
        let app: NSRunningApplication?
        if let name = appName, !name.isEmpty {
            let lower = name.lowercased()
            let compact = lower.replacingOccurrences(of: " ", with: "")
            app = NSWorkspace.shared.runningApplications.first {
                let n = $0.localizedName?.lowercased() ?? ""
                return n == lower || n.replacingOccurrences(of: " ", with: "") == compact || n.contains(lower)
            }
        } else {
            app = NSWorkspace.shared.frontmostApplication
        }

        guard let targetApp = app else {
            return (false, "App '\(appName ?? "frontmost")' not found.")
        }
        return tile(targetApp, layout: layout)
    }

    private static func tile(_ targetApp: NSRunningApplication, layout: WindowTile) -> (ok: Bool, message: String) {
        guard let win = window(of: targetApp) else {
            return (false, "No resizable window found for \(targetApp.localizedName ?? "app").")
        }

        let screens = NSScreen.screens
        guard let mainScreen = screens.first else {
            return (false, "No display available.")
        }
        let mainHeight = mainScreen.frame.height
        let currentFrame = AccessibilityReader.copyFrame(win) ?? ScreenRect(x: 0, y: 0, width: 800, height: 600)

        var targetScreen = screens.first { s in
            let f = toAXFrame(s.frame, mainHeight: mainHeight)
            return f.contains(x: currentFrame.midX, y: currentFrame.midY)
        } ?? mainScreen

        if layout == .nextDisplay, screens.count > 1,
           let idx = screens.firstIndex(where: { $0 == targetScreen }) {
            targetScreen = screens[(idx + 1) % screens.count]
        }

        let vis = toAXFrame(targetScreen.visibleFrame, mainHeight: mainHeight)
        let dest = computeFrame(visible: vis, layout: layout, current: currentFrame)

        var pos = CGPoint(x: dest.x, y: dest.y)
        var size = CGSize(width: dest.width, height: dest.height)
        guard let posVal = AXValueCreate(.cgPoint, &pos),
              let sizeVal = AXValueCreate(.cgSize, &size) else {
            return (false, "Failed to encode AX frame.")
        }

        // Apply size -> position -> size so apps moving between differently sized displays clamp cleanly.
        _ = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sizeVal)
        let pErr = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posVal)
        let sErr = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sizeVal)

        if pErr == .success || sErr == .success {
            return (true, "Tiled \(targetApp.localizedName ?? "window") to \(layout.rawValue).")
        }
        return (false, "Could not resize \(targetApp.localizedName ?? "window") (check Accessibility permission).")
    }

    public static func computeFrame(visible v: ScreenRect, layout: WindowTile, current: ScreenRect) -> ScreenRect {
        switch layout {
        case .left:
            return ScreenRect(x: v.x, y: v.y, width: v.width / 2, height: v.height)
        case .right:
            return ScreenRect(x: v.x + v.width / 2, y: v.y, width: v.width / 2, height: v.height)
        case .top:
            return ScreenRect(x: v.x, y: v.y, width: v.width, height: v.height / 2)
        case .bottom:
            return ScreenRect(x: v.x, y: v.y + v.height / 2, width: v.width, height: v.height / 2)
        case .topLeft:
            return ScreenRect(x: v.x, y: v.y, width: v.width / 2, height: v.height / 2)
        case .topRight:
            return ScreenRect(x: v.x + v.width / 2, y: v.y, width: v.width / 2, height: v.height / 2)
        case .bottomLeft:
            return ScreenRect(x: v.x, y: v.y + v.height / 2, width: v.width / 2, height: v.height / 2)
        case .bottomRight:
            return ScreenRect(x: v.x + v.width / 2, y: v.y + v.height / 2, width: v.width / 2, height: v.height / 2)
        case .leftThird:
            return ScreenRect(x: v.x, y: v.y, width: v.width / 3, height: v.height)
        case .centerThird:
            return ScreenRect(x: v.x + v.width / 3, y: v.y, width: v.width / 3, height: v.height)
        case .rightThird:
            return ScreenRect(x: v.x + v.width * 2 / 3, y: v.y, width: v.width / 3, height: v.height)
        case .leftTwoThirds:
            return ScreenRect(x: v.x, y: v.y, width: v.width * 2 / 3, height: v.height)
        case .rightTwoThirds:
            return ScreenRect(x: v.x + v.width / 3, y: v.y, width: v.width * 2 / 3, height: v.height)
        case .center:
            let w = min(current.width, v.width * 0.85)
            let h = min(current.height, v.height * 0.85)
            return ScreenRect(x: v.x + (v.width - w) / 2, y: v.y + (v.height - h) / 2, width: w, height: h)
        case .maximize:
            return v
        case .almostMaximize:
            let padX = v.width * 0.05
            let padY = v.height * 0.05
            return ScreenRect(x: v.x + padX, y: v.y + padY, width: v.width - padX * 2, height: v.height - padY * 2)
        case .nextDisplay:
            let w = min(current.width, v.width)
            let h = min(current.height, v.height)
            return ScreenRect(x: v.x + (v.width - w) / 2, y: v.y + (v.height - h) / 2, width: w, height: h)
        }
    }

    private static func toAXFrame(_ r: CGRect, mainHeight: CGFloat) -> ScreenRect {
        ScreenRect(x: r.origin.x, y: mainHeight - r.origin.y - r.height, width: r.width, height: r.height)
    }
}

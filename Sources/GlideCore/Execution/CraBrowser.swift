import AppKit
import Foundation

/// Cra shows links from other apps in a small separate window. Its own command line opens a real tab in the main window.
enum CraBrowser {
    private static let path = "/Applications/Cra.app"

    static var running: Bool { NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == path } }
    static var isDefault: Bool { AppFinder.defaultApp("https://example.com") == path }

    static func openTab(_ url: URL) -> Bool {
        call("tab_open", ["url": url.absoluteString, "select": true, "activate": true]) != nil
    }

    /// Brings the main window to the front with the tab that was last used there.
    static func showMainWindow() -> Bool {
        guard let tabs = call("tabs_list", [:]) as? [[String: Any]],
              let tab = tabs.first(where: { $0["active"] as? Bool == true }) ?? tabs.first(where: { $0["selected"] as? Bool == true }),
              let id = tab["id"] as? String else { return false }
        return call("tab_show", ["tabId": id, "activate": true]) != nil
    }

    static func call(_ tool: String, _ arguments: [String: Any], timeout: TimeInterval = 25) -> Any? {
        guard running,
              let json = try? JSONSerialization.data(withJSONObject: arguments), let text = String(data: json, encoding: .utf8) else { return nil }
        // Cra may ask once whether Pip is allowed to do this.
        let r = MacOSBridge.runProcess(path + "/Contents/MacOS/Cra", args: ["--cli", "--json", tool, "-"], timeout: timeout, input: text)
        guard let answer = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any], answer["ok"] as? Bool == true else {
            VoiceLog.write("Cra \(tool): exit \(r.exitCode)\(((try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8))) as? [String: Any])?["code"].map { " \($0)" } ?? "")")
            return nil
        }
        return answer["result"] ?? true
    }
}

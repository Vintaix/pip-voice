import AppKit
import Foundation

/// Tier-2 macOS semantic bridge: apps, URLs, Raycast deeplinks, Apple Shortcuts, Spotlight, and AppleScript.
/// Always runs subprocesses with `SecretScrubber.sanitizedEnvironment()`.
public enum MacOSBridge {
    public static func openApp(_ name: String) -> (ok: Bool, message: String) {
        guard !name.contains("\0") else { return (false, "Refused unsafe app name.") }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (false, "Empty app name.") }
        if trimmed.unicodeScalars.contains(where: { $0.value <= 0x1F || $0.value == 0x7F }) {
            return (false, "Refused unsafe app name.")
        }
        let isSafeSystemAppPath = (trimmed.hasPrefix("/Applications/") || trimmed.hasPrefix("/System/Applications/"))
            && trimmed.hasSuffix(".app")
            && !trimmed.contains("..")
            && !trimmed.contains("\\")
        if !isSafeSystemAppPath && (trimmed.hasPrefix("-") || trimmed.contains("/") || trimmed.contains("\\") || trimmed.contains("..")) {
            return (false, "Refused unsafe app path or flag '\(trimmed)'.")
        }
        let appBase = URL(fileURLWithPath: trimmed.lowercased()).deletingPathExtension().lastPathComponent
        if PrivacyPolicy.isPrivacyProtected(appName: trimmed, bundleID: trimmed)
            || PrivacyPolicy.isPrivacyProtected(appName: appBase, bundleID: appBase) {
            return (false, "Refused opening protected app '\(trimmed)'.")
        }

        if let path = AppFinder.path(for: trimmed), !["downloads", "desktop", "documents", "applications"].contains(AppFinder.clean(trimmed)) {
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            guard !PrivacyPolicy.isPrivacyProtected(appName: name, bundleID: Bundle(path: path)?.bundleIdentifier),
                  !PrivacyPolicy.isSystemSecurityOrSelf(appName: name, bundleID: Bundle(path: path)?.bundleIdentifier) else {
                return (false, "Refused opening protected app '\(name)'.")
            }
            // `open` also brings a running app to the front; activating it ourselves is not allowed from the background.
            let res = runProcess("/usr/bin/open", args: ["-a", path])
            if name == "Cra" { _ = CraBrowser.showMainWindow() }  // not one of its small link windows
            return res.exitCode == 0 ? (true, "\(name) is open, sir.") : (false, "Could not open \(name).")
        }

        // Handle special macOS folder aliases locally (like "downloads", "desktop", "documents").
        let folderAliases: [String: FileManager.SearchPathDirectory] = [
            "downloads": .downloadsDirectory,
            "desktop": .desktopDirectory,
            "documents": .documentDirectory,
            "applications": .applicationDirectory,
        ]
        if let dir = folderAliases[trimmed.lowercased()],
           let url = FileManager.default.urls(for: dir, in: .userDomainMask).first {
            NSWorkspace.shared.open(url)
            return (true, "Opened \(trimmed).")
        }

        // Fast path: if already running, activate immediately without spawning `open`.
        let compactTarget = trimmed.lowercased().replacingOccurrences(of: " ", with: "")
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            let n = ($0.localizedName?.lowercased() ?? "")
            return n == trimmed.lowercased() || n.replacingOccurrences(of: " ", with: "") == compactTarget
        }) {
            running.activate(options: [.activateAllWindows])
            return (true, "Focused \(running.localizedName ?? trimmed).")
        }

        // Common spoken two-word app aliases (e.g. "text edit" -> "TextEdit").
        let appAliases: [String: String] = [
            "textedit": "TextEdit",
            "systemsettings": "System Settings",
            "activitymonitor": "Activity Monitor",
            "appstore": "App Store",
            "voicememos": "Voice Memos",
            "quicktimeplayer": "QuickTime Player",
            "visualstudiocode": "Visual Studio Code",
            "vscode": "Visual Studio Code",
        ]
        let resolvedName = appAliases[compactTarget] ?? trimmed

        let res = runProcess("/usr/bin/open", args: ["-a", resolvedName])
        if res.exitCode == 0 {
            return (true, "Opened \(resolvedName).")
        }
        return (false, "Could not open app '\(trimmed)': \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    public static func focusApp(_ name: String) -> (ok: Bool, message: String) {
        if AppFinder.path(for: name) != nil { return openApp(name) }
        let lower = name.lowercased()
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName?.lowercased() ?? "") == lower ||
            ($0.localizedName?.lowercased().contains(lower) ?? false)
        }) {
            running.activate(options: [.activateAllWindows])
            return (true, "Focused \(running.localizedName ?? name).")
        }
        return openApp(name)
    }

    /// Links that only open something inside an app. No calls or text messages.
    static let appLinks: Set<String> = ["spotify", "music", "mailto", "notion", "maps"]

    private static let otherBrowsers: Set<String> = ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.brave.Browser", "company.thebrowser.Browser", "com.microsoft.edgemac"]

    static func withScheme(_ raw: String) -> String {
        if raw.contains("://") || raw.hasPrefix("x-apple.systempreferences:") { return raw }
        if let scheme = raw.split(separator: ":", maxSplits: 1).first, raw.contains(":"), appLinks.contains(scheme.lowercased()) { return raw }
        return "https://" + raw
    }

    public static func openURL(_ raw: String) -> (ok: Bool, message: String) {
        var str = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if str.unicodeScalars.contains(where: { $0.value <= 0x1F || $0.value == 0x7F }) {
            return (false, "Refused URL with control characters.")
        }
        if SecretScrubber.containsSecretRawOrDecoded(str) {
            return (false, "Refused opening URL containing a detected secret.")
        }
        let lowCompact = str.lowercased()
        let blockedBare = ["javascript:", "vbscript:", "data:", "blob:", "view-source:", "file:", "chrome://", "edge://", "brave://", "about:", "shell:"]
        if blockedBare.contains(where: { lowCompact.hasPrefix($0) }) {
            return (false, "Refused disallowed URL scheme.")
        }
        str = withScheme(str)
        guard let url = URL(string: str),
              let scheme = url.scheme?.lowercased(),
              appLinks.contains(scheme) || ["http", "https", "raycast", "x-apple.systempreferences", "shortcuts"].contains(scheme) else {
            return (false, "Refused invalid or disallowed URL scheme: \(raw)")
        }
        if (scheme == "http" || scheme == "https") && (url.user != nil || url.password != nil || (url.host ?? "").isEmpty) {
            return (false, "Refused HTTP(S) URL with empty host or embedded credentials.")
        }
        // He is in another browser: stay there.
        if (scheme == "http" || scheme == "https"), let front = NSWorkspace.shared.frontmostApplication, let app = front.bundleURL, otherBrowsers.contains(front.bundleIdentifier ?? ""),
           app.path != AppFinder.defaultApp("https://example.com") {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            return (true, "Opened \(str) in \(front.localizedName ?? "this browser").")
        }
        if (scheme == "http" || scheme == "https"), CraBrowser.isDefault, CraBrowser.openTab(url) { return (true, "Opened \(str) in a new tab.") }
        let ok = NSWorkspace.shared.open(url)
        return (ok, ok ? "Opened \(str)." : "Failed to open \(str).")
    }

    public static func openRaycast(_ raw: String) -> (ok: Bool, message: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlStr: String
        if trimmed.hasPrefix("raycast://") {
            urlStr = trimmed
        } else {
            urlStr = "raycast://extensions/" + trimmed
        }
        return openURL(urlStr)
    }

    public static func runShortcut(name: String, input: String? = nil) -> (ok: Bool, message: String) {
        var args = ["run", name]
        var tempFile: URL?
        if let input, !input.isEmpty {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glide-sc-\(UUID().uuidString).txt")
            try? input.write(to: tmp, atomically: true, encoding: .utf8)
            args.append(contentsOf: ["--input-path", tmp.path])
            tempFile = tmp
        }
        defer { if let tempFile { try? FileManager.default.removeItem(at: tempFile) } }
        let res = runProcess("/usr/bin/shortcuts", args: args)
        if res.exitCode == 0 {
            let out = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return (true, out.isEmpty ? "Ran shortcut '\(name)'." : out)
        }
        return (false, "Shortcut '\(name)' failed: \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    public static func listShortcuts() -> [String] {
        let res = runProcess("/usr/bin/shortcuts", args: ["list"])
        guard res.exitCode == 0 else { return [] }
        return res.stdout.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public static func spotlightSearch(query: String, limit: Int = 8) -> [String] {
        let safe = query.replacingOccurrences(of: "\"", with: "")
        let res = runProcess("/usr/bin/mdfind", args: ["-name", safe])
        guard res.exitCode == 0 else { return [] }
        return Array(res.stdout.split(separator: "\n").prefix(limit).map(String.init))
    }

    public static func runProcess(_ launchPath: String, args: [String], timeout: TimeInterval = 10, input: String? = nil, inputDelay: TimeInterval = 0, environment: [String: String]? = nil) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = args
        proc.environment = environment ?? SecretScrubber.sanitizedEnvironment()
        let inPipe = Pipe()
        proc.standardInput = input == nil ? FileHandle.nullDevice : inPipe

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return (-1, "", error.localizedDescription)
        }
        if let input {
            let handle = inPipe.fileHandleForWriting
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global().asyncAfter(deadline: .now() + inputDelay) { try? handle.write(contentsOf: Data(input.utf8)); try? handle.close() }
        }

        // Read while it runs: a long answer would otherwise fill the pipe and hang both sides.
        final class Box: @unchecked Sendable { var data = Data() }
        let (outBox, errBox, readers) = (Box(), Box(), DispatchGroup())
        for (pipe, box) in [(outPipe, outBox), (errPipe, errBox)] {
            let handle = pipe.fileHandleForReading
            DispatchQueue.global(qos: .userInitiated).async(group: readers) { box.data = handle.readDataToEndOfFile() }
        }

        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if proc.isRunning {
            proc.terminate()
            return (-2, "", "Timed out after \(Int(timeout))s")
        }

        _ = readers.wait(timeout: .now() + 2)
        let (outData, errData) = (outBox.data, errBox.data)
        return (
            proc.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }
}

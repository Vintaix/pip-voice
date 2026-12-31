import Foundation

/// Which subscription and model does the thinking. Stored in the config as `provider`:
/// `claude-cli:haiku` (the login of Claude Code), `claude-cli:haiku@account-2` (a login of its own), `codex-cli:gpt-6-luna`.
public struct Brain: Sendable, Equatable {
    public let name: String
    public let spec: String

    public static let claudeModels = [("Haiku", "haiku"), ("Sonnet", "sonnet"), ("Opus", "opus")]
    public static let chatGPT = [Brain(name: "ChatGPT Luna", spec: "codex-cli:gpt-6-luna"), Brain(name: "ChatGPT Terra", spec: "codex-cli:gpt-6.1-terra")]

    public static func claude(_ model: String, account: String) -> String {
        "claude-cli:\(model)" + (account.isEmpty ? "" : "@\(account)")
    }

    /// The Claude model and account in a spec, or nil when it is not Claude.
    public static func claudeParts(_ spec: String) -> (model: String, account: String)? {
        guard spec.hasPrefix("claude-cli") else { return nil }
        let (model, account) = split(String(spec.drop { $0 != ":" }.dropFirst()))
        return (model.isEmpty ? "haiku" : model, account)
    }

    public static func split(_ model: String) -> (model: String, account: String) {
        guard let at = model.firstIndex(of: "@") else { return (model, "") }
        return (String(model[..<at]), String(model[model.index(after: at)...]))
    }

    /// "use sonnet", "switch to my other Claude account", "use ChatGPT". Nil when it is about something else.
    public static func fromSpeech(_ command: String, current: String, accounts: [String]) -> String? {
        let pattern = #"^(?:please )?(?:can you |could you )?(?:use|switch|change|go back)(?: over)?(?: to)? (?:my |the |your )?(.+?)(?: please| for jarvis| from now on)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)),
              let range = Range(match.range(at: 1), in: command) else { return nil }
        // What the speech recogniser makes of "Claude" with an accent.
        let wanted = command[range].replacingOccurrences(of: #"\b(clot|cloth|cloud|claud|clod|clawed|klaut|kloot)\b"#, with: "claude", options: .regularExpression)
        let now = claudeParts(current)
        let model = now?.model ?? "haiku", account = now?.account ?? ""
        let all = [""] + accounts
        switch wanted {
        case "haiku", "claude haiku", "haiku model": return claude("haiku", account: account)
        case "sonnet", "claude sonnet", "sonnet model": return claude("sonnet", account: account)
        case "opus", "claude opus", "opus model": return claude("opus", account: account)
        case "chatgpt model", "chat gpt model", "chatgpt subscription", "chat gpt subscription", "codex model", "codex subscription": return chatGPT[0].spec
        case "claude model", "claude subscription": return claude(model, account: account)
        case "first claude account", "first claude subscription", "first account", "first subscription", "normal claude account": return claude(model, account: "")
        case "second claude account", "second claude subscription", "second account", "second subscription": return accounts.first.map { claude(model, account: $0) }
        case "other claude account", "other claude subscription", "other claude", "other account", "other subscription":
            guard all.count > 1 else { return nil }
            return claude(model, account: all[((all.firstIndex(of: account) ?? 0) + 1) % all.count])
        default: return nil
        }
    }
}

/// Extra Claude logins next to the one of Claude Code. Each has its own folder, and Claude Code keeps the login itself in the keychain.
public enum ClaudeAccounts {
    private static var root: URL {
        AppFolder.url.appendingPathComponent("ClaudeAccounts")
    }

    public static func isValid(_ id: String) -> Bool { id.range(of: #"^account-[0-9]{1,2}$"#, options: .regularExpression) != nil }

    public static func extra() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter(isValid).sorted()
    }

    /// The environment for one account; "" is the login Claude Code itself uses.
    static func environment(_ id: String) -> [String: String] {
        var env = SecretScrubber.sanitizedEnvironment()
        if isValid(id) { env["CLAUDE_CONFIG_DIR"] = root.appendingPathComponent(id).path } else { env["CLAUDE_CONFIG_DIR"] = nil }
        return env
    }

    /// The address that is signed in, or nil. Takes about a second, so call it off the main thread.
    public static func email(_ id: String) -> String? {
        guard let exe = WarmClaude.executable() else { return nil }
        let result = MacOSBridge.runProcess(exe, args: ["auth", "status"], environment: environment(id))
        guard let status = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
              status["loggedIn"] as? Bool == true else { return nil }
        return status["email"] as? String ?? "signed in"
    }

    /// Opens Claude's own sign-in page in the browser and waits until it is done. Returns the new account, or nil.
    public static func signIn() -> String? {
        guard let exe = WarmClaude.executable() else { return nil }
        // Use a folder again when an earlier sign-in was not finished.
        let id = extra().first { email($0) == nil } ?? "account-\((extra().compactMap { Int($0.dropFirst(8)) }.max() ?? 1) + 1)"
        try? FileManager.default.createDirectory(at: root.appendingPathComponent(id), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = MacOSBridge.runProcess(exe, args: ["auth", "login", "--claudeai"], timeout: 300, environment: environment(id))
        return email(id) == nil ? nil : id
    }
}

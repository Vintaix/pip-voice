import Foundation

/// Starts the Claude CLI while the person is still talking, so the answer does not wait for its start-up (about 1 s).
/// Each process answers one request and then exits, so no screen text carries over. An unused one stops after a while.
public final class WarmClaude: @unchecked Sendable {
    /// Two spares: a task of several steps never waits for a start.
    public static let shared = WarmClaude(effort: "low", spares: 2, keep: 900)
    /// Rewrites dictated text, next to a task that may be running.
    public static let dictation = WarmClaude(effort: "low", spares: 1, keep: 300)  // he may talk for minutes
    /// The later steps of a task, see `followUpModel`. Started when a task begins.
    public static let steps = WarmClaude(effort: "low", spares: 1, keep: 180)
    /// Haiku is quickest for the first look. On later steps it thinks up to 3 s in silence, where Sonnet needs about 1.3 s and chooses better (measured 30 December 2026).
    static func followUpModel(_ model: String) -> String? {
        guard model.hasPrefix("haiku") else { return nil }
        return "sonnet" + model.dropFirst("haiku".count)
    }
    /// Changing text he already wrote.
    public static let edit = WarmClaude(effort: "low", spares: 1, keep: 900)
    /// Which notifications matter. Seldom, so nothing is kept ready.
    static let news = WarmClaude(effort: "low", spares: 0, keep: 60)
    /// The nightly study of his dictations: thinking longer is fine there.
    static let study = WarmClaude(effort: "medium", spares: 0, keep: 60)

    /// Looks things up in his accounts. Those are connected about 5 s after the start.
    static let lookup = WarmClaude(effort: "low", spares: 1, keep: 3_600, tools: Lookup.tools, settle: 6)

    /// He switched Claude off: nothing waits and nothing is finished.
    public static func stopAll() { [shared, dictation, steps, edit, news, study, lookup].forEach { $0.stop() } }

    private let tools: [String]
    private let settle: TimeInterval
    private let effort: String
    private let spares: Int
    private let keep: TimeInterval
    private init(effort: String, spares: Int, keep: TimeInterval, tools: [String] = [], settle: TimeInterval = 0) {
        (self.effort, self.spares, self.keep, self.tools, self.settle) = (effort, spares, keep, tools, settle)
    }

    private struct Ready { let process: Process, input: FileHandle, output: FileHandle, key: String, born: Date }
    private let lock = NSLock()
    private var ready: [Ready] = []
    private var active: [Process] = []
    private var generation = 0

    /// Apps opened from Finder or at login get a minimal PATH, so look in the usual install folders.
    public static func executable() -> String? {
        [NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            .map { $0 + "/claude" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Clean start: no personal hooks, plugins, CLAUDE.md or MCP servers. Faster, and nothing extra gets spoken.
    static func arguments(system: String, model: String, effort: String, tools: [String] = []) -> [String] {
        ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
         "--system-prompt", system, "--no-session-persistence", "--setting-sources", "",
         // Without this Haiku thinks for seconds before a simple click.
         "--effort", effort]
            // With tools: only the ones named, everything else is refused.
            + (tools.isEmpty ? ["--tools", "", "--strict-mcp-config"] : ["--tools", "ToolSearch", "--allowedTools", (tools + ["ToolSearch"]).joined(separator: ",")]) + (model.isEmpty ? [] : ["--model", model])
    }

    /// Fills the row of waiting processes. Does nothing when they are there, so it can be called often.
    public func prepare(system: String, model: String) {
        lock.lock(); defer { lock.unlock() }
        fill(system: system, model: model)
    }

    private func fill(system: String, model: String) {
        let key = model + "\n" + system
        ready.removeAll {
            guard $0.key != key || !$0.process.isRunning || Date().timeIntervalSince($0.born) > keep else { return false }
            $0.process.terminate()
            return true
        }
        while ready.count < spares, let new = launch(system: system, model: model, key: key) { ready.append(new) }
        generation += 1
        let mine = generation
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + keep) { [weak self] in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            if self.generation == mine { self.clear() }
        }
    }

    private func clear() {
        ready.forEach { $0.process.terminate() }
        ready = []
    }

    public func stop() {
        lock.lock(); defer { lock.unlock() }
        clear()
        active.forEach { $0.terminate() }
        active = []
    }

    /// Breaks off the answer being written; the waiting processes stay ready.
    func abort() {
        lock.lock(); defer { lock.unlock() }
        active.forEach { $0.terminate() }
        active = []
    }

    private func launch(system: String, model: String, key: String) -> Ready? {
        guard Consent.given, let exe = Self.executable() else { return nil }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        let (name, account) = Brain.split(model)
        p.arguments = Self.arguments(system: system, model: name, effort: effort, tools: tools)
        p.environment = ClaudeAccounts.environment(account)
        p.currentDirectoryURL = FileManager.default.temporaryDirectory
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try p.run() } catch { return nil }
        return Ready(process: p, input: i.fileHandleForWriting, output: o.fileHandleForReading, key: key, born: Date())
    }

    static func content(_ prompt: String, _ jpeg: Data?) -> [[String: Any]] {
        let text: [String: Any] = ["type": "text", "text": prompt]
        guard let jpeg else { return [text] }
        return [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]], text]
    }

    /// Blocks until the answer is complete. Call off the main thread.
    public func ask(system: String, prompt: String, jpeg: Data? = nil, model: String, timeout: TimeInterval = 60) throws -> String {
        try run(system: system, prompt: prompt, jpeg: jpeg, model: model, timeout: timeout, started: { _ in }, line: { _ in })
    }

    /// Every line of the answer the moment it is complete, so the first action starts while Claude writes the second.
    func lines(system: String, prompt: String, jpeg: Data?, model: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { out in
            let mine = Running()
            out.onTermination = { _ in mine.stop() }  // nobody listens any more: do not let it finish for nothing
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    _ = try self.run(system: system, prompt: prompt, jpeg: jpeg, model: model, timeout: 60, started: mine.set) { out.yield($0) }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
        }
    }

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var stopped = false
        func set(_ new: Process) { lock.withLock { process = new; if stopped { new.terminate() } } }
        func stop() { lock.withLock { stopped = true; if process?.isRunning == true { process?.terminate() } } }
    }

    private func run(system: String, prompt: String, jpeg: Data?, model: String, timeout: TimeInterval,
                     started: (Process) -> Void, line: (String) -> Void) throws -> String {
        let key = model + "\n" + system
        lock.lock()
        let at = ready.firstIndex { $0.key == key && $0.process.isRunning }  // the one that has waited longest
        let mine = at.map { ready.remove(at: $0) } ?? launch(system: system, model: model, key: key)
        if let mine { active.append(mine.process) }
        lock.unlock()
        guard let mine else { throw ProviderError.unavailable("Claude Code was not found on this Mac") }
        let process = mine.process
        started(process)
        let watchdog = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer {
            watchdog.cancel()
            process.terminate()
            lock.lock(); active.removeAll { $0 === process }; lock.unlock()
        }
        let early = settle - Date().timeIntervalSince(mine.born)
        if early > 0 { Thread.sleep(forTimeInterval: early) }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": Self.content(prompt, jpeg)]]
        try mine.input.write(contentsOf: JSONSerialization.data(withJSONObject: message) + Data([10]))
        if spares > 0 { prepare(system: system, model: model) }  // the next step of the same task starts at once
        var buffer = Data(), answer = ClaudeAnswer()
        while true {
            let chunk = mine.output.availableData
            if chunk.isEmpty { throw ProviderError.unavailable("Claude stopped before answering") }
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 10) {
                let raw = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[(end + 1)...])
                let new = answer.take(raw)
                if answer.failed { throw ProviderError.unavailable("Claude: " + SecretScrubber.scrub(String(answer.text.prefix(200)))) }
                new.forEach(line)
                if answer.finished { return tools.isEmpty ? answer.text : answer.result }
            }
        }
    }
}

/// Puts the pieces of a streamed answer together and gives back the lines that are complete.
public struct ClaudeAnswer {
    public private(set) var text = ""
    /// The last message only, without what was said between looking things up.
    public private(set) var result = ""
    public private(set) var finished = false
    public private(set) var failed = false
    private var open = ""

    public init() {}

    public mutating func take(_ json: Data) -> [String] {
        guard let d = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let type = d["type"] as? String else { return [] }
        if type == "result" {
            finished = true
            failed = d["is_error"] as? Bool == true
            let whole = d["result"] as? String ?? ""
            result = whole
            // Without pieces (an older Claude) everything comes at the end.
            let rest = text.isEmpty ? whole : open
            if failed || text.isEmpty { text = whole }
            open = ""
            return failed ? [] : rest.split(whereSeparator: \.isNewline).map(String.init)
        }
        guard type == "stream_event", let event = d["event"] as? [String: Any], event["type"] as? String == "content_block_delta",
              let piece = (event["delta"] as? [String: Any])?["text"] as? String else { return [] }
        text += piece
        open += piece
        guard let end = open.lastIndex(where: \.isNewline) else { return [] }
        let done = open[..<end].split(whereSeparator: \.isNewline).map(String.init)
        open = String(open[open.index(after: end)...])
        return done
    }
}

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Coding-agent CLI subscription provider (Claude Code CLI / Codex CLI, inspired by Altitude).
/// Runs with CLI tools and MCP servers disabled so it acts strictly as a text model and never touches files.
public struct CLIProvider: ModelProvider {
    public enum Tool: String, Sendable {
        case claude
        case codex
    }

    public let tool: Tool
    public let model: String
    public let isCloud = true
    public var identifier: String { "\(tool.rawValue)-cli:\(model)" }

    public init(tool: Tool, model: String) {
        self.tool = tool
        self.model = model
    }

    public func streamLines(_ request: ModelRequest) -> AsyncThrowingStream<String, Error> {
        if tool == .claude {
            if request.followUp, let next = WarmClaude.followUpModel(model) {
                return WarmClaude.steps.lines(system: request.systemPrompt, prompt: request.userPrompt, jpeg: request.jpegImage, model: next)
            }
            return WarmClaude.shared.lines(system: request.systemPrompt, prompt: request.userPrompt, jpeg: request.jpegImage, model: model)
        }
        return AsyncThrowingStream { out in
            Task {
                do {
                    for line in try await complete(request).text.split(whereSeparator: \.isNewline) { out.yield(String(line)) }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
        }
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        let start = CFAbsoluteTimeGetCurrent()
        let combined = request.systemPrompt + "\n\n" + request.userPrompt
        let res: (exitCode: Int32, stdout: String, stderr: String)

        switch tool {
        case .claude:
            let (system, prompt, jpeg, name) = (request.systemPrompt, request.userPrompt, request.jpegImage, model)
            let text = try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    c.resume(with: Result { try WarmClaude.shared.ask(system: system, prompt: prompt, jpeg: jpeg, model: name) })
                }
            }
            res = (0, text, "")
        case .codex:
            // Text only: no shell, no apps, no plugins, no personal settings, nothing kept.
            var args = ["exec", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules", "-s", "read-only", "--effort", "low"]
            for feature in ["shell_tool", "unified_exec", "apps", "plugins", "browser_use", "image_generation", "multi_agent"] { args += ["--disable", feature] }
            if !model.isEmpty { args += ["--model", model] }
            var picture: URL?
            if let jpeg = request.jpegImage {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("pip-\(UUID().uuidString).jpg")
                try jpeg.write(to: file, options: .atomic)
                picture = file
                args += ["--image", file.path]
            }
            defer { if let picture { try? FileManager.default.removeItem(at: picture) } }
            args += ["-C", FileManager.default.temporaryDirectory.path, "-"]
            let exe = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", NSHomeDirectory() + "/.local/bin/codex"].first { FileManager.default.isExecutableFile(atPath: $0) }
            guard let exe else { throw ProviderError.unavailable("Codex was not found on this Mac") }
            let arguments = args
            res = await withCheckedContinuation { c in
                DispatchQueue.global(qos: .userInitiated).async {
                    c.resume(returning: MacOSBridge.runProcess(exe, args: arguments, timeout: 60, input: combined))
                }
            }
        }

        guard res.exitCode == 0 else {
            throw ProviderError.unavailable("\(tool.rawValue) CLI failed: \(SecretScrubber.scrub(res.stderr.prefix(200).description))")
        }
        return ModelResponse(
            text: res.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
            inferMs: (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        )
    }
}

/// Conditional Apple Intelligence (`FoundationModels`) provider for macOS 26+.
/// Compiles cleanly on macOS 14/15 and checks live model availability on macOS 26+.
public struct AppleIntelligenceProvider: ModelProvider {
    public let isCloud = false
    public var identifier: String { "apple:foundation" }

    public init() {}

    /// True only when compiled with the macOS 26+ SDK, running on macOS 26+, and Apple Intelligence is ready.
    public static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            guard SystemLanguageModel.default.isAvailable else {
                throw ProviderError.unavailable("Apple Intelligence is unavailable on this Mac. Enable it in System Settings or switch provider (e.g. ollama:*).")
            }
            let start = CFAbsoluteTimeGetCurrent()
            let session = LanguageModelSession(instructions: request.systemPrompt)
            let response = try await session.respond(to: request.userPrompt)
            let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return ModelResponse(
                text: text,
                inputTokens: max(0, (request.systemPrompt.count + request.userPrompt.count) / 4),
                outputTokens: max(0, text.count / 4),
                inferMs: (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            )
        }
        #endif
        throw ProviderError.unavailable("Apple Intelligence requires macOS 26 or later. Switch provider to ollama:*, claude-cli:haiku, or a cloud key.")
    }
}

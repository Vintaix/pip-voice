import Foundation

/// How far the speech models are. The first time they are downloaded, which takes minutes.
public final class SpeechLoad: @unchecked Sendable {
    public static let shared = SpeechLoad()
    private struct Part { var fraction = 0.0, began = Date() }
    private let lock = NSLock()
    private var parts: [String: Part] = [:]
    private var broken = false

    public init() {}

    public func begin(_ name: String) { lock.withLock { parts[name] = Part(); broken = false } }
    public func move(_ name: String, to fraction: Double) {
        lock.withLock {
            let before = parts[name]?.fraction ?? 0
            parts[name]?.fraction = max(before, min(1, fraction))
        }
    }
    public func end(_ name: String, failed: Bool = false) { lock.withLock { parts[name] = nil; broken = failed } }

    /// The part that is furthest behind. Nil when nothing is loading.
    public var fraction: Double? { lock.withLock { parts.values.map(\.fraction).min() } }
    public var failed: Bool { lock.withLock { broken && parts.isEmpty } }

    /// From the disk it takes a few seconds. Longer means a download: what he says now would be carried out minutes later.
    public func isSlow(at now: Date = Date()) -> Bool { lock.withLock { parts.values.contains { now.timeIntervalSince($0.began) > 10 } } }
}

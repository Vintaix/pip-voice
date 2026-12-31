import Foundation

/// What the Fn key means: hold to talk, tap twice for hands-free until the next press.
public struct FnKey: Sendable {
    public enum Action: Sendable, Equatable { case none, start, finish, cancel }

    static let tap: TimeInterval = 0.25
    static let pause: TimeInterval = 0.45
    private var downAt: TimeInterval?
    private var lastTap: TimeInterval = -1
    public private(set) var handsFree = false
    /// The key itself is down and he is talking.
    public var held: Bool { downAt != nil }

    public init() {}

    /// Starts at once: waiting to see whether it is a tap would cost his first word.
    public mutating func down(at now: TimeInterval, busy: Bool) -> Action {
        if handsFree {
            handsFree = false
            return .finish
        }
        guard !busy else { return .none }
        downAt = now
        return .start
    }

    public mutating func up(at now: TimeInterval) -> Action {
        guard let since = downAt else { return .none }
        downAt = nil
        if now - since >= Self.tap { return .finish }
        if lastTap >= 0, now - lastTap <= Self.pause {
            lastTap = -1
            handsFree = true
            return .none
        }
        lastTap = now
        return .cancel
    }

    public mutating func reset() {
        downAt = nil
        handsFree = false
    }
}

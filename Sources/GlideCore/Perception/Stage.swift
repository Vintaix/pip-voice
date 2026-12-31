import Foundation

/// A made-up Mac for tests: the engine, the safety check and the model are the real ones, only the screen and the clicks are not.
/// Nothing outside it is read or touched. See `Bench/GlideBench/Gauntlet.swift`.
public protocol Stage: Sendable {
    func snapshot() async -> ScreenSnapshot
    func apply(_ command: ActionCommand) async -> (ok: Bool, message: String)
    /// What reading the page itself gives, as `CraPage.text` or `OtherBrowser.text` would.
    func pageText() async -> String?
    func tabLines() async -> String?
}

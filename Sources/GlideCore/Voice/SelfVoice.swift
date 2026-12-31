import Foundation

/// Tells his voice from Pip's own voice coming back out of the loudspeakers, by comparing what is heard with what is being said.
public struct SelfVoice: Sendable {
    /// Music plays from the same speakers. Lyrics are words too, so then only his name or a clear "stop" counts.
    public var strict = false
    private var own: [String] = []

    public init(_ text: String = "", strict: Bool = false) {
        own = Self.words(text)
        self.strict = strict
    }

    public var isEmpty: Bool { own.isEmpty }

    /// He goes on with another text while the echo of the last one is still in the microphone.
    public mutating func add(_ text: String) { own = Array((own + Self.words(text)).suffix(400)) }

    /// True when somebody else than Pip is talking. `loud`: clearly louder than the echo has been so far, so one strange word is enough.
    public func isSomeoneElse(_ heard: String, loud: Bool = false) -> Bool {
        let words = Self.words(heard)
        guard !words.isEmpty else { return false }
        if words.contains(where: { Self.names.contains($0) && !own.contains($0) }) { return true }
        let foreign = words.map { Self.halts.contains($0) ? !own.contains($0) : !isOwn($0) }
        // "Stop" or "wait" by itself, or with a few of Pip's own words around it.
        let rest = zip(words, foreign).filter(\.1).map(\.0)
        if rest.count <= 3, let last = rest.last, Self.halts.contains(last) || Self.halts.contains(rest[0]), !own.contains(last) { return true }
        if strict { return false }
        if loud, zip(words, foreign).suffix(3).contains(where: { $1 && $0.count >= 3 }) { return true }
        // The end counts most: he starts talking in the middle of a sentence of Pip. The very last word is often cut off.
        let tail = foreign.dropLast().suffix(4)
        if tail.count == 4, tail.filter({ $0 }).count >= 3 { return true }
        let count = foreign.filter { $0 }.count
        return count >= 3 && Double(count) / Double(words.count) >= 0.6
    }

    /// A whole sentence that is mostly made of what Pip just said. Short answers such as "no, a bit shorter" are not.
    public func isEcho(_ heard: String) -> Bool {
        let words = Self.words(heard).filter { $0.count > 2 }
        return !own.isEmpty && !words.isEmpty && !isSomeoneElse(heard) && words.filter(isOwn).count * 2 > words.count
    }

    /// Without the words of Pip at the start: "...waiting in T3 Code. Open my mail" -> "Open my mail".
    public func withoutOwn(_ heard: String) -> String {
        let parts = heard.split(separator: " ").map(String.init)
        var end = 0  // how many words from the start are Pip
        for start in own.indices {
            var i = 0
            while i < parts.count, start + i < own.count, let word = Self.words(parts[i]).first, Self.same(word, own[start + i]) { i += 1 }
            end = max(end, i)
        }
        guard end >= 2 else { return heard }
        let left = parts.dropFirst(end).joined(separator: " ")
        return left.prefix(1).uppercased() + left.dropFirst()
    }

    private func isOwn(_ word: String) -> Bool { word.count <= 2 || own.contains { Self.same(word, $0) } }

    private static let names: Set<String> = ["pip", "jarvis"]
    private static let halts: Set<String> = ["stop", "wait", "cancel", "enough", "quiet", "wacht", "genoeg"]

    /// The same word, also when the echo was heard a little wrong.
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard min(a.count, b.count) >= 4 else { return false }
        if a.prefix(4) == b.prefix(4) { return true }
        return distance(Array(a), Array(b)) <= max(a.count, b.count) / 4
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 1...a.count {
            var corner = row[0]
            row[0] = i
            for j in 1...b.count {
                let next = min(row[j] + 1, row[j - 1] + 1, corner + (a[i - 1] == b[j - 1] ? 0 : 1))
                corner = row[j]
                row[j] = next
            }
        }
        return row[b.count]
    }

    private static let numbers = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }
            .map { word in Int(word).flatMap { numbers.indices.contains($0) ? numbers[$0] : nil } ?? String(word) }
    }
}

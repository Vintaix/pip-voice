import Foundation

/// His own names, written right: "tic tic" becomes "TickTick". An entry is a word, or "heard = written" for what sounds different.
public enum DictationWords {
    public static let standard = [
        "TickTick", "Pip", "Claude", "Codex", "Convex", "Notion", "Obsidian",
        "Granola", "Beeper", "Tailscale", "GitHub",
    ]

    public static func fix(_ text: String, words: [String]) -> String {
        var bySound: [String: String] = [:], exact: [String: String] = [:]
        for entry in words {
            let parts = entry.components(separatedBy: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty { exact[parts[0].lowercased()] = parts[1] }
            else if parts.count == 1, sound(entry).count >= 4 { bySound[sound(entry)] = parts[0] }
        }
        guard !(bySound.isEmpty && exact.isEmpty) else { return text }
        return text.components(separatedBy: "\n").map { line in
            var out: [String] = []
            let tokens = line.components(separatedBy: " ")
            var i = 0
            next: while i < tokens.count {
                for size in stride(from: min(3, tokens.count - i), through: 1, by: -1) {
                    let part = tokens[i..<(i + size)].joined(separator: " ")
                    let core = part.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                    // A name never runs across a comma or a full stop.
                    guard !core.isEmpty, size == 1 || core.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }),
                          let name = exact[core.lowercased()] ?? bySound[sound(core)], let range = part.range(of: core) else { continue }
                    out.append(part.replacingCharacters(in: range, with: name))
                    i += size
                    continue next
                }
                out.append(tokens[i])
                i += 1
            }
            return out.joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// Spelling reduced to sound: no spaces, one letter for c, k, ck and q, no doubled letters.
    static func sound(_ word: String) -> String {
        let plain = word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        var out = ""
        for letter in plain where letter.isLetter || letter.isNumber {
            let same: Character = letter == "c" || letter == "q" ? "k" : letter
            if out.last != same { out.append(same) }
        }
        return out
    }
}

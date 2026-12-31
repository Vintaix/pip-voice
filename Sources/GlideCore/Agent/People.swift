import Foundation

/// The people he knows, so "my brother" and a misheard name are understood. From folders with one Markdown note per person, its title the name:
/// `defaults write io.github.vintaix.pip peopleFolder /Users/me/Notes/People` (several with a colon between them). Without it nothing is read.
public enum People {

    /// Only when a message, a call or someone close comes up.
    static func line(for request: String, root: String? = UserDefaults.standard.string(forKey: "peopleFolder")) -> String? {
        guard let root else { return nil }
        guard request.range(of: #"\b(message|messages|imessage|text|whatsapp|call|facetime|mail|email|reply|tell|ask|send|write|brother|sister|mother|father|mum|mom|dad|girlfriend|cousin|aunt|uncle|grandmother|friend)\b"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        let names = names(root: root)
        return names.isEmpty ? nil : "PEOPLE he knows (a name in GOAL that sounds like one of these is that person; use this spelling): \(names.joined(separator: ", "))"
    }

    public static func names(root: String) -> [String] {
        let folders = root.split(separator: ":").map(String.init).flatMap { [$0, $0 + "/Family", $0 + "/Friends"] }
        // "- [[…/tom-jones|Tom]] — brother."
        let family = folders.lazy.compactMap { try? String(contentsOfFile: $0 + "/family.md", encoding: .utf8) }.first ?? ""
        var out: [String] = []
        for folder in folders {
            for file in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() where file.hasSuffix(".md") && !["People.md", "family.md"].contains(file) && !file.contains("moments") {
                guard let text = try? String(contentsOfFile: "\(folder)/\(file)", encoding: .utf8),
                      let title = text.split(separator: "\n").first(where: { $0.hasPrefix("# ") })?.dropFirst(2) else { continue }
                let name = title.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
                let slug = file.dropLast(3)
                let role = family.split(separator: "\n").first { let line = $0.lowercased().replacingOccurrences(of: " ", with: "-"); return line.contains("/\(slug)|") || line.contains("/\(slug)]]") }.flatMap { line in line.range(of: "]] — ").map { String(line[$0.upperBound...].prefix { $0.isLetter || $0 == " " || $0 == "'" }) } }
                let full = role.map { $0.count > 1 && $0.count < 30 ? "\(name) (his \($0.trimmingCharacters(in: .whitespaces)))" : name } ?? name
                if !out.contains(where: { $0.hasPrefix(name) }) { out.append(full) }
            }
        }
        return Array(out.prefix(60))
    }
}

import Foundation

/// "In that box in T3 Code, can you type that I want …": words he wants on the screen exactly as he said them.
/// Nothing to think about, so nobody is asked.
public struct TypeRequest: Equatable, Sendable {
    public var text: String
    /// The app he names, if any.
    public var app: String?

    public init(text: String, app: String?) { (self.text, self.app) = (text, app) }

    private static let box = #"(?:that|the|this|my|your)?\s*(?:\w+\s+)?(?:box|field|text ?box|text ?field|chat|input|composer|message box|prompt)"#

    /// Nil when it is not that, or when he wants something written for him ("write John an email").
    public static func parse(_ raw: String) -> TypeRequest? {
        var said = DictationEngine.clean(raw)
        var app: String?
        func take(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^" + pattern, options: [.caseInsensitive]),
                  let hit = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)), let whole = Range(hit.range, in: said) else { return nil }
            let groups = (1..<max(1, hit.numberOfRanges)).map { Range(hit.range(at: $0), in: said).map { String(said[$0]) } ?? "" }
            said = String(said[whole.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,:"))
            return groups
        }
        let place = "(?:in|into|on|inside)\\s+(?:" + box + #"(?:\s+(?:in|of|on|inside)\s+([\w .]{2,24}?))?|([\w .]{2,24}?))"#
        _ = take(#"(?:(?:hey|hi|ok|okay)[, ]+)?(?:jarvis|pip)[,.! ]+"#)
        if let where_ = take(place + #"(?=,|\s+(?:can|could|would|will|please|type|paste)\b)"#) { app = where_.first { !$0.isEmpty } }
        _ = take(#"(?:can|could|would|will) you\b"#)
        _ = take(#"(?:please|just|quickly)\b"#)
        var literal = false, verbs = 0
        // "paste the following or type the following that …"
        while let found = take(#"(?:or |and )?(type|write|paste|enter|dictate|put)(?: (?:in(?= the following| following|,|:)|down|out|this down))?\b"#) {
            verbs += 1
            if ["type", "dictate"].contains(found[0].lowercased()) { literal = true }
            if take(#"(?:the following|following|these words|this text|the text|this)\b(?: (?:text|words|sentence|message))?"#) != nil { literal = true }
        }
        guard verbs > 0, literal else { return nil }
        if let where_ = take(place + #"(?=,|:|\s+(?:that|the following)\b)"#), app == nil { app = where_.first { !$0.isEmpty } }
        _ = take(#"(?:the following\b)?[,: ]*(?:that|saying|which says)\b"#)
        // At the end: "… in that box".
        if let tail = said.range(of: #"\s+(?:in|into)\s+(?:that|the|this)\s+(?:box|field|text ?box|text ?field|chat)[.!?]*$"#, options: [.regularExpression, .caseInsensitive]) { said = String(said[..<tail.lowerBound]) }
        said = said.trimmingCharacters(in: CharacterSet(charactersIn: " ,:"))
        guard said.count > 1 else { return nil }
        let low = said.lowercased()
        // He wants it made up for him, or means the clipboard.
        if low.range(of: #"^(?:an?|the|some|something|your|my|me|him|her|them)\b(?:\s+\w+){0,2}\s*(?:reply|answer|e-?mail|mail|message|text|response|summary|poem|list|story|note|letter|post)?\b"#, options: .regularExpression) != nil,
           low.range(of: #"\b(?:reply|answer|e-?mail|mail|message|response|summary|poem|list|story|letter|post|something|clipboard|password)\b"#, options: .regularExpression) != nil { return nil }
        if ["it", "that", "here", "there", "again"].contains(low.trimmingCharacters(in: .punctuationCharacters)) { return nil }
        // One order in it at the end is still an order: "type hello and send it".
        if low.range(of: #"\b(?:and|then) (?:press|send|hit|submit|click|search)\b.{0,20}$"#, options: .regularExpression) != nil { return nil }
        // A question that asked Pip, "can you type …?", is no question in the text.
        if said.hasSuffix("?"), low.range(of: #"\b(?:what|who|where|when|why|how|which|is|are|do|does|can|could|will|would|should)\b"#, options: .regularExpression) == nil { said = said.dropLast() + "." }
        return TypeRequest(text: said.prefix(1).uppercased() + said.dropFirst(), app: app?.trimmingCharacters(in: .whitespaces))
    }

    /// "Send that", "press enter".
    public static func isSend(_ raw: String) -> Bool {
        let words = raw.lowercased().split { !$0.isLetter }.map(String.init).filter { !["hey", "ok", "okay", "jarvis", "pip", "please", "now", "and", "can", "could", "you", "just", "sir"].contains($0) }
        return ["send", "send it", "send that", "send this", "send the message", "send this message", "send that message", "press enter", "hit enter", "press return", "hit return", "submit", "submit it", "submit that"].contains(words.joined(separator: " "))
    }
}

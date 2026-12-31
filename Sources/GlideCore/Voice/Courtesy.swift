import Foundation

/// Pip says "sir" like the butler it is called after. Not everybody is one.
public enum Courtesy {
    public static func apply(_ text: String, calls: String) -> String {
        let name = calls.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.lowercased() != "sir" else { return text }
        guard name.isEmpty else {
            return text.replacing(#/\bSir\b/#, with: name.prefix(1).uppercased() + name.dropFirst()).replacing(#/\bsir\b/#, with: name)
        }
        // "Sir, I still need…" -> "I still need…", "Done, sir." -> "Done."
        let left = text.replacing(#/\b[Ss]ir, */#, with: "").replacing(#/,? *\b[Ss]ir\b/#, with: "")
        return left.prefix(1).uppercased() + left.dropFirst()
    }
}

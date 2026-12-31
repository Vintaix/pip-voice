import Foundation

/// Whether he says Pip's name, however the speech model writes it.
public enum CalledByName {
    private static let names: Set<String> = ["jarvis", "pip"]

    /// "Hey Pep" is how a short "Hey Pip" is sometimes written. Only right after a greeting, at the start.
    public static func tidy(_ text: String) -> String {
        text.replacingOccurrences(of: #"^\s*((?:hey|hi|ok|okay|hello)[, ]+)(?:pep|peep|pipit|pipe|pib|bip|pipp|pips)\b"#, with: "$1Pip", options: [.regularExpression, .caseInsensitive])
    }

    public static func isNamed(_ text: String) -> Bool {
        SpeechAddressFilter.normalizedForComparison(tidy(text)).split(separator: " ").contains { names.contains(String($0)) }
    }
}

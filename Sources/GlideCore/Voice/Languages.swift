import Foundation

/// The languages someone speaks next to English. Told by the Mac, or by hand:
/// `defaults write io.github.vintaix.pip languages -array nl fr`.
public enum Languages {
    static let byHand = UserDefaults.standard.stringArray(forKey: "languages")
    static let codes: [String] = (byHand ?? Locale.preferredLanguages).compactMap { Locale(identifier: $0).language.languageCode?.identifier }.reduce(into: []) { if $1 != "en", !$0.contains($1) { $0.append($1) } }

    static func names(_ codes: [String]) -> String {
        codes.compactMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) }.formatted(.list(type: .and).locale(Locale(identifier: "en")))
    }

    /// For misheard words.
    static func spoken() -> String { spoken(codes) }
    public static func spoken(_ codes: [String]) -> String {
        codes.isEmpty ? "" : " The user also speaks \(names(codes)), so a small word can be meant in that language."
    }

    /// Only when set by hand: then talk in those languages is for the people around him.
    static func toOthers() -> String { toOthers(byHand == nil ? nil : codes) }
    public static func toOthers(_ codes: [String]?) -> String {
        guard let codes, !codes.isEmpty else { return "" }
        return " He speaks English with you: \(names(codes)) with MIC: open is nearly always to someone else, also when it is about you or about bugs."
    }
}

import Foundation

/// Work of many steps: a list in a sheet, every newsletter in an inbox, all pages of a shop.
public enum LongJob {
    /// Far more than such a job needs. He can always stop it; a model that is stuck is stopped by the check for repeats.
    static let steps = 200, tokens = 3_000_000

    public static func isMeant(_ request: String) -> Bool {
        let low = request.lowercased()
        guard low.split(separator: " ").count >= 4 else { return false }
        return low.range(of: #"\b(each|every (?!time|day|week|morning|evening|month|hour)\w+|one by one|(go|going|work|run) (through|down)|all (of )?(the|my|these|those|open|unread)|everything (on|in|from)|(work|to ?do|task) ?list|unsubscribe|for all|until (it|they|everything|all)|fill (in|out))\b"#, options: .regularExpression) != nil
    }

    static let rules = """
    LONG JOB: this takes many steps, and that is fine. Get the whole list first: read gives the text of a sheet, page or document. Then finish one item after the other, with all the lines you can already know in one go. \
    After every finished item write a line note "item 3 done", and put in notes whatever you need later from another tab or window: you forget everything else. When the answer is spread over several pages: look at one page per step, and note what matters on it (\"page 3: best so far Kite 39\") on the line before you go to the next one. Skip what the list says is done already. \
    Do not ask or report in between. Only write done when every item is finished, or failed twice; then say in one sentence how many are done and name what did not work.
    """

    /// More follows after the thing he just said yes to.
    static func goesOn(_ request: String) -> Bool {
        isMeant(request) || request.lowercased().range(of: #"\b(and|then|after that|afterwards)\b"#, options: .regularExpression) != nil
    }
}

/// What he is asked before something is sent, deleted or paid: what exactly, and to whom.
enum Approval {
    static func question(_ command: ActionCommand, on snapshot: ScreenSnapshot?, typed: String, opened: String, reason: String, repeats: Bool, window: String? = nil) -> String {
        let name: String
        switch command {
        case .clickIndex(let i, _): name = snapshot?.element(atIndex: i)?.label ?? ""
        case .clickLabel(let label): name = label
        case .press(let chord) where chord.contains("return") || chord.contains("enter"): name = "Send"
        default: return reason
        }
        guard !name.isEmpty, let word = SafetyGate.matchedRiskyWord(name) else { return reason }
        // The person or page he can check: what was opened last, otherwise the title of the window.
        let place = !opened.isEmpty ? opened : snapshot.map { let title = window ?? $0.windowTitle; return title.isEmpty ? $0.appName : title } ?? ""
        let at = place.isEmpty ? "" : " \"\(SecretScrubber.scrub(String(place.prefix(60))))\""
        if repeats { return "This clicks \"\(name.prefix(40))\" for\(at.isEmpty ? " this one" : at). I will then do the same for the others." }
        if word.category == "send", !typed.isEmpty { return "This sends \"\(SecretScrubber.scrub(String(typed.prefix(140))))\"\(at.isEmpty ? "" : " to" + at)." }
        return "This clicks \"\(name.prefix(40))\"\(at.isEmpty ? "" : " in" + at)."
    }
}

/// "Stop", also when it is packed in other words: "wait, stop!", "no, stop", "open the mail… no, never mind".
public enum StopWords {
    private static let core: Set<String> = ["stop", "stop it", "stop that", "stop this", "stop now", "stop everything", "stop there", "stop doing that", "stop talking to me", "cancel", "cancel that", "cancel it", "cancel this", "abort", "never mind", "nevermind",
                                            "forget it", "forget that", "forget about it", "be quiet", "quiet", "shut up", "enough", "that s enough", "that's enough", "thats enough", "leave it", "hold on", "wait", "stil", "stop maar", "hou op", "laat maar", "arrete", "stopp", "abbrechen", "para", "basta"]
    private static let around: Set<String> = ["wait", "no", "oh", "ah", "hey", "ok", "okay", "please", "just", "jarvis", "pip", "sir", "now", "actually", "sorry", "right", "nee", "wacht", "non", "nein", "stop", "for", "god", "s", "sake"]

    /// `said`: the sentence as it was heard, with its punctuation.
    public static func isMeant(_ said: String) -> Bool {
        let words = SpeechAddressFilter.normalizedForComparison(said).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return false }
        if core.contains(words.joined(separator: " ")) { return words != ["wait"] }
        for from in words.indices where words[..<from].allSatisfy(around.contains) {
            for to in (from + 1 ... words.count).reversed() where words[to...].allSatisfy(around.contains) {
                let middle = words[from ..< to].joined(separator: " ")
                if core.contains(middle), middle != "wait" || words.contains("stop") { return true }
            }
        }
        // At the end of a longer sentence, after a pause.
        return said.lowercased().range(of: #"[,.!?;…–—-]\s*((no|wait|oh|please|okay|ok|actually|sorry)[,. ]+)*(stop|stop (it|that)|cancel (that|it)|never ?mind|forget it|laat maar)( (please|now|jarvis|pip|sir))*[.!… ]*$"#, options: .regularExpression) != nil
    }
}

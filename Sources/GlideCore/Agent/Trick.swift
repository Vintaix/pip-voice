import Foundation

/// Things Pip does by itself at once, without Claude: timers, a clock, and a few surprises.
public enum Trick: Equatable, Sendable {
    case timer(seconds: Double, name: String?), timerLeft, timerOff
    case clock, song, readAloud, morning, night
    case cleanSlate, bringBack, party, dance
    case dice, coin, thanks, notify(Bool), missed, waiting, oneEar, selfDestruct, podBay, barrelRoll, life, matrix, ironMan, fireworks, surprise

    /// What people also say to each other: only when he calls Pip or is talking with it.
    public var needsName: Bool {
        switch self {
        case .thanks, .night, .morning, .clock, .song, .dance, .surprise, .coin, .dice, .readAloud, .bringBack, .ironMan, .missed, .waiting, .notify: true
        default: false
        }
    }

    /// `command` in lower case without punctuation and without "hey Pip". The whole sentence has to fit.
    public static func parse(_ command: String) -> Trick? {
        let said = command.replacingOccurrences(of: #"^(please |can you |could you |would you |will you |now )+|( please| for me| now)+$"#, with: "", options: .regularExpression)
        func fits(_ pattern: String) -> Bool { said.range(of: "^(\(pattern))$", options: .regularExpression) != nil }
        if let timer = timer(said) { return timer }
        if fits(#"(what s|what is|tell me) the time( now| is it)?|what time is it|what time it is"#) { return .clock }
        if fits(#"(what|which) (song|track|music) (is this|is playing|is that|s this|am i (listening|hearing)( to)?)|(what s|what is) (this song|playing|the song|this track)( called)?|name (this|that) (song|tune)"#) { return .song }
        if fits(#"read (this|that|it|the selection|the selected text|this text|what i selected)( out)?( loud| aloud)?( to me| out loud| aloud)?"#) { return .readAloud }
        if fits(#"(stop|no more|turn off|mute|pause)( the| my| all)? (notifying me|notifications|announcements)|(don t|do not) (notify|disturb) me( any ?more)?|do not disturb"#) { return .notify(false) }
        if fits(#"(notify me|tell me what comes in)( again)?|(turn on|unmute|resume)( the| my)? (notifications|announcements)|turn( the| my)? notifications( back)? on"#) { return .notify(true) }
        if fits(#"(what s|what is|is anything|is there anything|anything|who is|who s) (still )?waiting( for me)?( (in|on|at) (t3|t 3|tea three)( code)?)?|(what|which)( threads?| tasks?)? needs? me( (in|on) (t3|t 3|tea three)( code)?)?|(are there |do i have )?(any )?(open |pending )?approvals( waiting)?( for me)?( (in|on) (t3|t 3|tea three)( code)?)?"#) { return .waiting }
        if fits(#"(one of )?my (left |right |other )?(air ?pods?|ear ?pods?|ear|earbuds?)( is| are| s)? (gone|silent|quiet|dead|softer|louder|out|cut out|off|not working)( again)?|i (only |can )?(only )?hear( it| you| music| sound)? (only )?(in|on|with|from|through) (one|my left|my right) (ear|side|air ?pod)( only)?|fix (the |my )?(air ?pods?|sound|audio)( balance)?|(the )?(sound|audio) (is )?only (comes |coming )?(in|on|from|out of) one (ear|side|air ?pod)"#) { return .oneEar }
        if fits(#"what did i miss|(did i miss|have i missed) (anything|something)|(any|what are my) notifications"#) { return .missed }
        if fits(#"good morning|morning|goedemorgen|bonjour"#) { return .morning }
        if fits(#"good night|goodnight|night night|slaapwel|goedenacht|bonne nuit|go to sleep"#) { return .night }
        if fits(#"((start|run|initiate|activate|launch) )?(the )?clean slate( protocol)?"#) { return .cleanSlate }
        if fits(#"bring (it|them|everything|my windows|all my windows|the windows)( all)? back|undo (the )?clean slate( protocol)?"#) { return .bringBack }
        if fits(#"((start|run|initiate|activate|launch) )?(the )?house party( protocol)?|(it s )?party time|let s party"#) { return .party }
        if fits(#"(dance|do a dance|dance with me|show me your moves|bust a move)"#) { return .dance }
        if fits(#"(roll|throw) (a|the|one) (dice|die)"#) { return .dice }
        if fits(#"(flip|toss|throw) (a|the) coin|heads or tails"#) { return .coin }
        if fits(#"(thanks?|thank you)( so much| very much| a lot)?|good (job|work|boy)|well done|nice (job|work|one)|i love you|you re (the best|amazing|awesome)|bedankt|merci"#) { return .thanks }
        if fits(#"((start|run|initiate|activate|begin) )?(the )?self destruct(ion)?( sequence| yourself)?|destroy yourself|blow yourself up"#) { return .selfDestruct }
        if fits(#"open( up)?( the)? (po[dtp]|pulp|part|paul|pot|bot) ?(bay|b|bed|by|pay) doors?( please)?( hal)?"#) { return .podBay }
        if fits(#"do a (barrel|barrow|bearer) ?roll|barrel roll"#) { return .barrelRoll }
        if fits(#"(play|start|show me|run) (the )?(conway s )?game of life"#) { return .life }
        if fits(#"(enter|show me|start|welcome to) the matrix|follow the white rabbit|there is no spoon|i know kung fu"#) { return .matrix }
        if fits(#"i am iron ?man|i m iron ?man|suit up"#) { return .ironMan }
        if fits(#"(show me|start|give me|launch|let off) (some |the )?fireworks"#) { return .fireworks }
        if fits(#"surprise me|show me (a|some) (trick|tricks|magic)|do a trick"#) { return .surprise }
        return nil
    }

    private static func timer(_ heard: String) -> Trick? {
        let said = heard.replacingOccurrences(of: "a second timer", with: "another timer")
            .replacingOccurrences(of: #"^(.*\b)(an?|the|my) (?!new |another |minutes? |seconds? |hours? |half )([a-z]+) timer (for|of) (.+)$"#, with: "$1$2 timer for $5 for $3", options: .regularExpression)
        func fits(_ pattern: String) -> Bool { said.range(of: "^(\(pattern))$", options: .regularExpression) != nil }
        if fits(#"(how (much|long)( time)?( is| s)?( left| to go| still)?( on| for| in)?( the| my)?( timer)?|how s my timer)"#), said.contains("left") || said.contains("timer") { return .timerLeft }
        if fits(#"(stop|cancel|kill|delete|turn off|end) (the|my|all|that)?( my| the)? ?timers?"#) { return .timerOff }
        guard said.contains("timer") || said.range(of: #"^(remind|wake|tell|warn|alert|call) me "#, options: .regularExpression) != nil,
              let (seconds, place) = duration(said), seconds >= 1, seconds <= 86_400 else { return nil }
        var rest = said
        rest.removeSubrange(place)
        rest = rest.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        func after(_ pattern: String) -> String? {
            guard let head = rest.range(of: pattern, options: .regularExpression) else { return nil }
            return rest[head.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        var name = after(#"^((set|start|put|make|give me|begin|i need|i want)( me| up| on)? )?(a |an |the |another )?(new )?timer\b( (for|of|in|on))?( (for|to|called|named))?( the| my)?\b"#)
            ?? after(#"^(remind|wake|tell|warn|alert|call) me( up)?( in)?\b( (to|about|that|when))?( in)?\b"#)
        guard name != nil else { return nil }
        // "Remind me to call home in ten minutes" leaves a loose "in" at the end.
        name = name?.replacingOccurrences(of: #"( in| for| after)$|^(in|for|after)$"#, with: "", options: .regularExpression)
        // A second task in the same sentence is for Claude, and so is a clock time or a day.
        if let name, name.split(separator: " ").count > 9 || name.range(of: #"\b(and (then )?(play|open|send|type|start|close|turn)|tomorrow|every|at \d)"#, options: .regularExpression) != nil { return nil }
        return .timer(seconds: seconds, name: name.flatMap { $0.isEmpty ? nil : $0 })
    }

    private static let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen",
                                "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["twenty": 20.0, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "ninety": 90]

    /// "five minutes", "1 hour and 20 minutes", "half an hour", "two and a half minutes".
    static func duration(_ said: String) -> (Double, Range<String.Index>)? {
        let one = "(?:\\d+|an?|half an?|(?:\(tens.keys.sorted().joined(separator: "|")))(?: (?:\(small[1...9].joined(separator: "|"))))?|\(small.sorted { $0.count > $1.count }.joined(separator: "|")))"
        let part = "\(one)(?: and a half)?(?: |-)?(?:seconds?|secs?|minutes?|mins?|hours?)(?: and a half)?"
        guard let place = said.range(of: "\\b\(part)(?:(?: and)? \(part))*\\b", options: .regularExpression) else { return nil }
        var total = 0.0, amount = 0.0, unit = 0.0
        let words = said[place].replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: #"(\d)([a-z])"#, with: "$1 $2", options: .regularExpression).split(separator: " ").map(String.init)
        for (i, word) in words.enumerated() {
            if let number = Double(word) { amount += number }
            else if let ten = tens[word] { amount += ten }
            else if let number = small.firstIndex(of: word) { amount += Double(number) }
            else if word == "half" {
                // "an hour and a half" adds half of the unit before it, "two and a half minutes" half of the one still to come.
                if i == words.count - 1, unit > 0 { total += unit / 2 } else { amount += 0.5 }
            }
            else if word == "a" || word == "an" { if i == 0 || (words[i - 1] == "and" && words[min(i + 1, words.count - 1)] != "half") { amount += 1 } }
            else if word != "and" {
                unit = word.hasPrefix("h") ? 3600 : word.hasPrefix("m") ? 60 : 1
                total += amount * unit
                amount = 0
            }
        }
        return (total, place)
    }

    /// "4 minutes and 10 seconds", to say out loud.
    public static func spoken(_ seconds: Double) -> String {
        let all = Int(seconds.rounded()), parts = [(all / 3600, "hour"), (all / 60 % 60, "minute"), (all % 60, "second")]
        let named = parts.filter { $0.0 > 0 }.prefix(2).map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return named.isEmpty ? "no time" : named.joined(separator: " and ")
    }
}

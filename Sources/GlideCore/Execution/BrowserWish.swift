import Foundation

/// Wishes about open tabs and the video in the browser that need no thinking: "go back to the YouTube tab, put it in full screen and play it".
public enum BrowserWish {
    public enum Video: String, Sendable { case play, pause, full, small }

    public enum Part: Equatable, Sendable {
        /// `named`: he said tab, page or video. Without it an app with that name goes first. `video`: it has to be a tab with a video.
        case tab(String, named: Bool, video: Bool)
        /// 1 is the first; 0 the last.
        case place(Int)
        /// `sure`: he said that it is about a video. Without it the video has to be on the screen.
        case video(Video, sure: Bool)
    }

    private static let places = ["first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3, "3rd": 3, "fourth": 4, "4th": 4, "fifth": 5, "5th": 5, "sixth": 6, "6th": 6, "seventh": 7, "7th": 7, "eighth": 8, "8th": 8, "last": 0]

    /// Nil unless every part of the sentence is understood.
    public static func parse(_ said: String) -> [Part]? {
        guard said.count < 140 else { return nil }
        let clean = said.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: #"\b(uh|um|uhm|er)\b"#, with: " ", options: .regularExpression)
        let pieces = clean.replacingOccurrences(of: #"[,.;!?]+|\band then\b|\bthen\b|\band\b"#, with: "|", options: .regularExpression).split(separator: "|")
        var parts: [Part] = [], list = false
        for (i, piece) in pieces.enumerated() {
            var one = piece.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            for trim in [#"^((hey|hi|ok|okay|yeah|yes|no|so|well|jarvis|pip|please|just|actually|also) )+"#, #"^((can|could|would|will) (you|we)|you (can|may|could)) (please |just )*"#, #"^i (want|need) (you )?to "#, #"( (please|again|now|for me|jarvis|pip|sir|there|over there|i meant|i mean|instead|though))+$"#] {
                one = one.replacingOccurrences(of: trim, with: "", options: .regularExpression)
            }
            if ["", "hey", "ok", "okay", "yeah", "yes", "no", "please", "jarvis", "pip", "again", "sir", "wait"].contains(one) { continue }
            // "You see the tabs, the river journey one."
            if one.range(of: #"^((do )?you see|look at|in|from|among)( all)? (the|my) (open )?tabs$"#, options: .regularExpression) != nil { list = true; continue }
            if one.range(of: #"^((the|that) (one|video) )?(that )?(i|we) (was|were|had) (watching|open|on|looking at)( before| earlier| just)?$"#, options: .regularExpression) != nil, !parts.isEmpty { continue }
            if list, let name = one.range(of: #"^(go to |open )?(the|that) .+ one$"#, options: .regularExpression).map({ one[$0].replacingOccurrences(of: #"^(go to |open )?(the|that) | one$"#, with: "", options: .regularExpression) }) {
                parts.append(places[name].map { .place($0) } ?? .tab(name, named: true, video: false))
                continue
            }
            guard let part = part(one) else {
                // "Garfus, can you …": his name misheard. Not "don't, …".
                if i == 0, pieces.count > 1, !one.contains(" "), one.count > 3, !["don't", "dont", "stop", "never", "cancel", "niet", "wacht"].contains(one) { continue }
                return nil
            }
            parts.append(part)
        }
        return parts.isEmpty || parts.count > 4 ? nil : parts
    }

    private static func part(_ said: String) -> Part? {
        func fits(_ pattern: String) -> Bool { said.range(of: "^(\(pattern))$", options: .regularExpression) != nil }
        let video = #"(the |that |this |my )?(youtube )?(video|movie|film|player|episode|youtube)( player)?( on youtube| in the browser)?"#
        let full = #"(the )?(full|big|whole) ?screen( mode)?"#
        if fits(#"(put|make|show|play|watch|set|get|open) \#(video) (in |on |to |into )?\#(full)( on youtube)?"#) || fits(#"(full ?screen) \#(video)"#) { return .video(.full, sure: true) }
        if fits(#"(put|make|show|play|watch|set|get) (it|that|this) (in |on |to |into )?\#(full)( on youtube)?|(go )?(to |into )?full ?screen( mode)?"#) { return .video(.full, sure: said.hasSuffix("on youtube")) }
        if fits(#"(exit|leave|close|stop|get out of|go out of|quit)( the)? full ?screen( mode)?|(make|put) (it|\#(video)) small( again)?"#) { return .video(.small, sure: false) }
        if fits(#"(pause|stop|hold) \#(video)|\#(video) (pause|stop)"#) { return .video(.pause, sure: true) }
        if fits(#"(play|resume|start|continue|unpause) \#(video)|(continue|keep) (playing )?\#(video)"#) { return .video(.play, sure: true) }
        if fits("(press|hit|click|push) pause|pause|pause it|pause that|pause this") { return .video(.pause, sure: false) }
        if fits("(press|hit|click|push) play|play|play it|play that|resume|resume it|unpause|unpause it|continue it") { return .video(.play, sure: false) }

        let order = places.keys.sorted().joined(separator: "|")
        if fits(#"((go|switch|jump)( back| over)? to|open( up)?|show( me)?|take|it s (open )?(on|in)|it's (open )?(on|in)|it is (open )?(on|in)) (the |my )?(\#(order)) tab"#),
           let word = said.split(separator: " ").map(String.init).first(where: { places[$0] != nil }) { return .place(places[word] ?? 1) }

        let verb = #"^((go|switch|jump|get|move|take me)( back| over)? to|open( up)?|show( me)?|bring( up| back)|pull up|find) (the |my |that )?"#
        guard let head = said.range(of: verb, options: .regularExpression) else { return nil }
        var name = String(said[head.upperBound...]), named = false, about = false
        if let tail = name.range(of: #"( |^)(tab|page|site|website|video|player|movie)( (tab|player|page))?( (in|on) (the browser|cra))?$"#, options: .regularExpression) {
            named = true
            about = name[tail].range(of: "video|player|movie", options: .regularExpression) != nil
            name.removeSubrange(tail)
        }
        let words = name.split(separator: " ").map(String.init)
        let vague: Set<String> = ["next", "previous", "prev", "new", "other", "a", "an", "another", "this", "that", "it", "one", "latest", "newest", "best", "some", "any", "from", "about", "with", "of", "by", "right", "same", "current", "home", "top", "bottom"]
        guard words.count <= 5, vague.isDisjoint(with: words), !words.isEmpty || about else { return nil }
        // "Open the calendar" is hardly ever about a tab. "Go to YouTube" can be.
        guard named || (words.count <= 2 && !words.isEmpty) else { return nil }
        return .tab(name, named: named, video: about)
    }

    /// What to do, when the browser can do all of it right now. Nil: it needs thinking.
    static func commands(_ said: String) -> [ActionCommand]? {
        guard let parts = parse(said), Tabs.possible else { return nil }
        var tabs: [CraPage.Tab]?
        var out: [ActionCommand] = [], went = false
        for part in parts {
            switch part {
            case .tab(let name, let named, let video):
                if !named, AppFinder.path(for: name) != nil { return nil }
                if tabs == nil { tabs = Tabs.all() }
                guard let hit = CraPage.best(name, in: tabs ?? [], video: video, exact: !named) else { return nil }
                out.append(.tab("#" + hit.id))
                went = true
            case .place(let n):
                if tabs == nil { tabs = Tabs.all() }
                guard let hit = CraPage.at(n, in: tabs ?? []) else { return nil }
                out.append(.tab("#" + hit.id))
                went = true
            case .video(let what, let sure):
                // "Pause it" is about the music, unless he is looking at a video that can be paused.
                if !went {
                    // "Put it in big screen", right after something about a video.
                    let same = CraPage.justFilmed && (what == .full || what == .small)
                    guard sure || same || CraPage.inFront, let now = CraPage.video(nil, anywhere: sure || same) else { return nil }
                    if !sure, what == .pause && now.paused || what == .play && !now.paused || what == .small && !now.full { return nil }
                }
                out.append(.video(what.rawValue))
            }
        }
        return out
    }
}

import Foundation

/// Tier-0 zero-token, sub-millisecond deterministic local command router.
/// Handles multilingual scroll/nav, relative repeats ("again", "a little more"),
/// window tiling, Raycast deeplinks, saved workflows, and polite-phrase stripping.
public actor LocalCommandRouter {
    private var lastScrollDirection: ScrollDirection = .down
    private var lastScrollAmount: Int = 6
    private var lastCommand: ActionCommand?

    public init() {}

    public func route(_ rawInput: String, workflows: [SavedWorkflow] = []) -> [ActionCommand]? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Strip wake-word (including common STT slips like "glidewell"), fillers, politeness, and trailing punctuation.
        let cleaned = stripPoliteness(trimmed)
        guard !cleaned.isEmpty else { return nil }
        let noPunct = cleaned
        let lower = cleaned.lowercased()
        for wf in workflows {
            let trig = wf.trigger.lowercased().trimmingCharacters(in: .whitespaces)
            guard !trig.isEmpty else { continue }
            if lower == trig {
                let cmds = wf.render(argument: nil)
                if !cmds.isEmpty { return remember(cmds) }
            } else if lower.hasPrefix(trig + " ") {
                let arg = String(noPunct.dropFirst(trig.count + 1)).trimmingCharacters(in: .whitespaces)
                let cmds = wf.render(argument: arg)
                if !cmds.isEmpty { return remember(cmds) }
            }
        }

        // 2. Relative / repeat commands.
        let repeatPhrases: Set<String> = ["again", "repeat", "do that again", "one more time", "more"]
        if repeatPhrases.contains(lower), let last = lastCommand {
            return [last]
        }
        if ["a little more", "bit more", "slightly more"].contains(lower) {
            let amt = max(2, lastScrollAmount / 2)
            return remember([.scroll(direction: lastScrollDirection, amount: amt)])
        }

        // 3. Direct numbered click / overlay toggle.
        if ["show numbers", "numbers", "show hints", "hints", "label controls"].contains(lower) {
            return [.showNumbers]
        }
        if ["hide numbers", "clear numbers", "numbers off", "hide hints"].contains(lower) {
            return [.hideNumbers]
        }

        // 4. Multilingual scroll shortcuts (0 tokens, 0 screenshots).
        if matchesAny(lower, ["scroll down", "desplázate hacia abajo", "向下滚动", "下にスクロール", "아래로 스크롤", "مرر للأسفل", "sogeza chini", "fais défiler vers le bas", "nach unten scrollen"]) {
            lastScrollDirection = .down
            lastScrollAmount = lower.contains("lot") || lower.contains("far") ? 14 : 6
            return remember([.scroll(direction: .down, amount: lastScrollAmount)])
        }
        if matchesAny(lower, ["scroll up", "desplázate hacia arriba", "向上滚动", "上にスクロール", "위로 스크롤", "مرر للأعلى", "fais défiler vers le haut", "nach oben scrollen"]) {
            lastScrollDirection = .up
            lastScrollAmount = lower.contains("lot") || lower.contains("far") ? 14 : 6
            return remember([.scroll(direction: .up, amount: lastScrollAmount)])
        }
        if lower == "scroll left" { lastScrollDirection = .left; return remember([.scroll(direction: .left, amount: 6)]) }
        if lower == "scroll right" { lastScrollDirection = .right; return remember([.scroll(direction: .right, amount: 6)]) }

        let plain = lower.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if let match = plain.wholeMatch(of: /(?:bring|get|put) (?:me )?(.{2,30}?) (?:to the front|up front|in front|to the foreground)/)
            ?? plain.wholeMatch(of: /(?:bring|get|put) to the front (.{2,30}?)/) {
            return remember([.focusApp(String(match.1))])
        }
        if let match = plain.wholeMatch(of: /(?:pull up|bring up|open up|go back to|switch back to|switch to|switch over to|take me (?:back )?to|bring back) (.{2,30}?)(?: (?:app|again|to the front|please))*/),
           AppFinder.path(for: String(match.1)) != nil {
            return remember([.focusApp(String(match.1))])
        }
        if let match = plain.wholeMatch(of: /(?:close|hide|put away) (?:the |my )?(.{2,30}?)(?: (?:app|please))*/) {
            let name = String(match.1), browser = ["browser", "web browser", "internet"].contains(name)
            if let app = browser ? AppFinder.defaultApp("https://example.com").map({ (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }) : name, AppFinder.path(for: app) != nil { return remember([.hideApp(app)]) }
        }
        if let layout = Self.layoutRequest(lower) { return remember(layout) }
        if let song = Self.songRequest(lower) { return remember([.play(kind: "song", query: song)]) }
        if let device = Self.soundOutput(plain) { return remember([.sound(device)]) }
        if let level = Self.volumeLevel(lower) { return remember([.press("volume-\(level)")]) }

        // 5. Common instant navigation / browser shortcuts.
        let instantChords = Self.instantChords
        if let chord = instantChords[lower] {
            return remember([.press(chord)])
        }

        // 6. Raycast shortcuts.
        if lower == "open raycast" || lower == "raycast" {
            return remember([.openApp("Raycast")])
        }
        if lower.hasPrefix("raycast://") {
            return remember([.raycast(trimmed)])
        }
        if lower == "confetti" || lower == "raycast confetti" {
            return remember([.raycast("raycast://confetti")])
        }
        if lower == "clipboard history" || lower == "open clipboard" {
            return remember([.raycast("raycast://extensions/raycast/clipboard-history/clipboard-history")])
        }

        // 7. Natural window tiling ("put Safari on the left half", "tile right", "maximize").
        if let tileCmd = parseNaturalTile(lower, original: trimmed) {
            return remember([tileCmd])
        }

        // 8. Chained simple commands joined by " then " or ", then ".
        if lower.contains(" then ") {
            let parts = noPunct.replacingOccurrences(of: #"(?:,|,?\s+and)\s+then\s+"#, with: " then ", options: [.regularExpression, .caseInsensitive])
                .components(separatedBy: " then ")
            var collected: [ActionCommand] = []
            for p in parts {
                let piece = stripPoliteness(p).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ",")))
                if let sub = instantChords[piece.lowercased()] {
                    collected.append(.press(sub))
                } else if piece.lowercased().hasPrefix("click ") {
                    let t = cleanTargetNoun(String(piece.dropFirst(6)))
                    collected.append(Int(t).map { .clickLabel(String($0)) } ?? .clickLabel(t))
                } else if let parsed = ActionCommand.parse(line: piece), !(piece.lowercased().hasPrefix("press ") && piece.split(separator: " ").count > 5) {  // "press command w to close it" is a sentence
                    collected.append(parsed)
                } else {
                    return nil
                }
            }
            if !collected.isEmpty { return remember(collected) }
        }

        // 9. Natural "where is X" / "show me X" / "point to X" -> guide overlay.
        let stripped = stripPoliteness(noPunct)
        let guidePrefixes = ["where is ", "where's ", "point to ", "point at ", "show me ", "circle ", "highlight "]
        for p in guidePrefixes {
            if stripped.lowercased().hasPrefix(p) {
                let target = cleanTargetNoun(String(stripped.dropFirst(p.count)))
                if !target.isEmpty && target.split(separator: " ").count <= 4 {
                    let shape: GuideShape = p == "circle " ? .ring : .arrow
                    return remember([.guide(shape: shape, target: target, note: nil)])
                }
            }
        }

        // 10. Natural "click the X button" / "run shortcut X".
        if stripped.lowercased().hasPrefix("click ") {
            let rawTarget = String(stripped.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            let parts = rawTarget.split(separator: " ")
            if rawTarget.hasPrefix("#"), let num = Int(rawTarget.dropFirst()) {
                return remember([.clickIndex(num)])
            }
            if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]), x.isFinite, y.isFinite, abs(x) <= 65_536, abs(y) <= 65_536 {
                return remember([.clickPoint(x: x, y: y)])
            }
            let target = cleanTargetNoun(rawTarget)
            if !target.isEmpty { return remember([.clickLabel(target)]) }
        }
        if stripped.lowercased().hasPrefix("run shortcut ") {
            let name = String(stripped.dropFirst(13)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return remember([.shortcut(name, input: nil)]) }
        }

        // 11. Direct DSL grammar after politeness stripping.
        // Guard against natural-language conversational directives like "reply to <name> saying ..."
        // colliding with the DSL `say`/`reply` synonym; only accept explicitly quoted `say`/`speak` at T0.
        if let direct = ActionCommand.parse(line: stripped) {
            if case .say = direct {
                let low = stripped.lowercased()
                let isExplicitQuoted = low.hasPrefix("say \"") || low.hasPrefix("speak \"")
                if !isExplicitQuoted {
                    return nil
                }
            }
            return remember([direct])
        }

        return nil
    }

    public static let instantChords: [String: String] = [
        "pause": "media-pause", "pause the music": "media-pause", "stop the music": "media-pause", "resume the music": "media-play",
        "pause it": "media-pause", "pause the song": "media-pause", "pause spotify": "media-pause", "pause music": "media-pause", "stop the song": "media-pause",
        "play": "media-play", "play it": "media-play", "resume": "media-play", "play the song": "media-play", "play the music": "media-play",
        "play music": "media-play", "play spotify": "media-play", "continue the music": "media-play", "unpause": "media-play",
        "next song": "media-next", "next track": "media-next", "skip this song": "media-next", "previous song": "media-previous",
        "volume up": "volume-up", "louder": "volume-up", "volume down": "volume-down", "quieter": "volume-down", "mute": "volume-mute", "unmute": "volume-mute",
        "next tab": "ctrl+tab",
        "previous tab": "ctrl+shift+tab",
        "prev tab": "ctrl+shift+tab",
        "new tab": "cmd+t",
        "reopen tab": "cmd+shift+t",
        "reload": "cmd+r",
        "reload the page": "cmd+r",
        "refresh": "cmd+r",
        "refresh the page": "cmd+r",
        "go back": "cmd+[",
        "go forward": "cmd+]",
        "zoom in": "cmd+=",
        "zoom out": "cmd+-",
        "reset zoom": "cmd+0",
        "copy": "cmd+c",
        "paste": "cmd+v",
        "cut": "cmd+x",
        "undo": "cmd+z",
        "redo": "cmd+shift+z",
        "select all": "cmd+a",
        "bold": "cmd+b",
        "make it bold": "cmd+b",
        "italic": "cmd+i",
        "underline": "cmd+u",
        "bigger": "cmd+=",
        "make it bigger": "cmd+=",
        "smaller": "cmd+-",
        "save": "cmd+s",
        "minimize": "cmd+m",
        "hide": "cmd+h",
        "switch app": "cmd+tab",
        "spotlight": "cmd+space",
        "screenshot": "cmd+shift+4",
        "top of page": "cmd+up",
        "bottom of page": "cmd+down",
    ]

    /// Speech takes the instant path only when there is no doubt. "Open up my browser" used to look for an app
    /// called "up my browser", and "write John an email" would have typed those words. Everything else goes to the model.
    public func routeSpoken(_ raw: String, workflows: [SavedWorkflow] = []) -> [ActionCommand]? {
        guard let commands = route(raw, workflows: workflows) else { return nil }
        let words = stripPoliteness(raw).split(separator: " ").count
        for command in commands {
            switch command {
            case .tile(let name?, _):
                guard AppFinder.path(for: name) != nil else { return nil }
            case .scroll, .tile, .showNumbers, .hideNumbers, .clickLabel, .clickIndex, .play, .sound: continue
            case .press(let chord) where words <= 4 || chord.hasPrefix("volume-"): continue
            case .openApp(let name), .focusApp(let name), .hideApp(let name):
                guard words <= 8, AppFinder.path(for: name) != nil else { return nil }
            default: return nil
            }
        }
        return commands
    }

    /// "play Back in Black by AC/DC on Spotify" -> "back in black ac/dc". Anything less exact goes to Claude.
    static func songRequest(_ lower: String) -> String? {
        let pattern = #"^(?:play|put on)\s+(?:me\s+)?(?:the\s+(?:song|track)\s+)?(.+?)\s+by\s+(.+?)(?:\s+(?:on|in|with)\s+(?:my\s*)?spotify)?$"#
        guard lower.count < 90, let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
              let song = Range(match.range(at: 1), in: lower), let artist = Range(match.range(at: 2), in: lower) else { return nil }
        let vague: Set<String> = ["something", "some", "anything", "music", "song", "songs", "album", "playlist", "hits", "latest", "newest", "video", "movie", "film", "youtube"]
        let said = Set("\(lower[song]) \(lower[artist])".split { !$0.isLetter }.map(String.init))
        guard said.isDisjoint(with: vague), !["a ", "the best", "the first", "the last"].contains(where: lower[song].hasPrefix), !lower.contains(" and then ") else { return nil }
        return "\(lower[song]) \(lower[artist])"
    }

    /// "open Notion and TickTick side by side", "put my calendar on the left and T3 Code on the right".
    static func layoutRequest(_ lower: String) -> [ActionCommand]? {
        func parts(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) else { return nil }
            return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: lower).map { String(lower[$0]) } }
        }
        let start = #"^(?:open|put|show|place|bring|get|set)\s+(?:up\s+|me\s+)?"#, app = #"([a-z0-9][a-z0-9 '-]{1,28}?)"#
        let side = { (which: String) in #"\s+(?:on|to|at)\s+(?:the\s+|my\s+)?"# + which + #"(?:\s+(?:half|side))?"# }
        if let two = parts(start + app + #"\s+and\s+"# + app + #"\s+(?:side by side|next to each other)$"#), two.count == 2 {
            return [.tile(app: two[0], layout: .left), .tile(app: two[1], layout: .right)]
        }
        for (first, second, one, other) in [("left", "right", WindowTile.left, WindowTile.right), ("right", "left", .right, .left)] {
            if let two = parts(start + app + side(first) + #",?\s+and\s+(?:put\s+)?"# + app + side(second) + "$"), two.count == 2 {
                return [.tile(app: two[0], layout: one), .tile(app: two[1], layout: other)]
            }
        }
        return nil
    }

    /// "change the output of the speakers from my AirPods to the Mac mini" -> "the mac mini"
    static func soundOutput(_ plain: String) -> String? {
        let device = #"((?:the |my )?(?:mac(?: ?mini)?(?:'?s)?|computer|air ?pods|headphones|monitor|screen|display)(?: pro)?(?: (?:speakers?|output))?)"#
        for pattern in [#"^(?:change|switch|set|move|put|send|route|turn) (?:the |my )?(?:sound|audio|speakers?|music|output)(?: (?:output|device|of (?:the |my )?(?:sound|audio|speakers?|mac)))?(?: (?:back|over))?(?: from .+?)? (?:to|on|through|into) "# + device + "$",
                        #"^(?:play|use) (?:the |my )?(?:sound|audio|music) (?:on|from|through|over) "# + device + "$", #"^use "# + device + #" (?:for|as) (?:the |my )?(?:sound|audio|music|output|speakers?)$"#] {
            if let regex = try? NSRegularExpression(pattern: pattern), let hit = regex.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)),
               let range = Range(hit.range(at: 1), in: plain) { return String(plain[range]) }
        }
        return nil
    }

    /// "set the volume to thirty percent" -> 30
    static func volumeLevel(_ lower: String) -> Int? {
        let pattern = #"^(?:(?:set|put|turn|change)\s+)?(?:the\s+|my\s+)?(?:sound\s+|music\s+)?volume\s+(?:(?:up|down)\s+)?(?:to|at|on)?\s*([a-z0-9 -]+?)\s*(?:%|percent)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
              let range = Range(match.range(at: 1), in: lower) else { return nil }
        let words = lower[range].split(whereSeparator: { " -".contains($0) }).map(String.init)
        if words.count == 1, let number = Int(words[0]) { return (0...100).contains(number) ? number : nil }
        switch words.joined(separator: " ") {
        case "half": return 50
        case "max", "maximum", "full", "hundred", "one hundred", "a hundred": return 100
        case "zero": return 0
        default: break
        }
        let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
        let small = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
                     "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        if words.count == 1 { return tens[words[0]] ?? small.firstIndex(of: words[0]).map { $0 + 1 } }
        if words.count == 2, let ten = tens[words[0]], let one = small.firstIndex(of: words[1]), one < 9 { return ten + one + 1 }
        return nil
    }

    public func stripPoliteness(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = [
            #"^(?:good\s+(?:morning|afternoon|evening)|hello|hey|hay|hi|yo|ok|okay)[,\s]+(?:jarvis|pip)[,.!\s]+"#,
            #"^(?:jarvis|pip)[,.!\s]+"#,
            #"^(?:hey|hay|hi|ok|okay)[,\s]+(?:jarvis|pip|glide(?:\s*well|w\w{0,3})?)[,.\s]+"#,
            #"^(?:um|uh|er|ah|like|so|well|actually)[,\s]+"#,
            #"^you\s+know\s+what[?,.!\s]+"#,
            #"^(?:can|could|would|will)\s+you\s+(?:uh|um)?[,\s]*(?:please\s+)?"#,
            #"^please\s+"#,
            #"^go\s+ahead\s+and\s+"#,
            #"^just\s+"#,
            #"^i\s+want\s+you\s+to\s+"#,
            #"^(?:um|uh|er|ah)[,\s]+"#,
        ]
        for pattern in prefixes {
            out = out.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        out = out.replacingOccurrences(of: #"[?!.。！？]+$"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"[,\s]+please$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func cleanTargetNoun(_ s: String) -> String {
        var out = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "\"'")))
        out = out.replacingOccurrences(of: #"^(?:the|a|an)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: #"\s+(?:button|icon|link|tab|field|menu|item|checkbox|toggle)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func parseNaturalTile(_ lower: String, original: String) -> ActionCommand? {
        let layoutAliases: [(String, WindowTile)] = [
            ("top left", .topLeft), ("upper left", .topLeft),
            ("top right", .topRight), ("upper right", .topRight),
            ("bottom left", .bottomLeft), ("lower left", .bottomLeft),
            ("bottom right", .bottomRight), ("lower right", .bottomRight),
            ("left two thirds", .leftTwoThirds), ("right two thirds", .rightTwoThirds),
            ("left third", .leftThird), ("center third", .centerThird), ("right third", .rightThird),
            ("left half", .left), ("right half", .right), ("top half", .top), ("bottom half", .bottom),
            ("almost maximize", .almostMaximize), ("maximize", .maximize), ("full screen", .maximize),
            ("next display", .nextDisplay), ("other monitor", .nextDisplay), ("other screen", .nextDisplay),
            ("center window", .center), ("center", .center),
            ("tile left", .left), ("tile right", .right), ("snap left", .left), ("snap right", .right),
            ("move left", .left), ("move right", .right),
        ]

        for (phrase, layout) in layoutAliases {
            if lower == phrase {
                return .tile(app: nil, layout: layout)
            }
            if lower.contains(" on the \(phrase)") || lower.contains(" in the \(phrase)") || lower.contains(" to the \(phrase)") {
                let prefix = original.replacingOccurrences(of: #"(?i)^(?:put|move|snap|tile)\s+"#, with: "", options: .regularExpression)
                if let range = prefix.range(of: #"(?i)\s+(?:on|in|to)\s+the\s+"# + NSRegularExpression.escapedPattern(for: phrase), options: .regularExpression) {
                    let app = String(prefix[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    return .tile(app: app.isEmpty || app.lowercased() == "this" || app.lowercased() == "it" || app.lowercased() == "window" ? nil : app, layout: layout)
                }
            }
        }
        return nil
    }

    private func matchesAny(_ s: String, _ phrases: [String]) -> Bool {
        phrases.contains { s == $0 || s.hasPrefix($0 + " ") }
    }

    private func remember(_ cmds: [ActionCommand]) -> [ActionCommand] {
        if let last = cmds.last { lastCommand = last }
        return cmds
    }
}

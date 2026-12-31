import AppKit
import Foundation
import os

/// The page he sees in Cra, read and used through Cra itself instead of through the screen: quicker, with everything on it by name,
/// and clicks that also reach what is further down.
enum CraPage {
    static let bundleID = "dk.kildahl.cra"
    struct Page: Sendable { let tab: String, title: String, url: String, elements: [ScreenElement] }

    /// After Cra refused or did not answer, the screen is used for a while.
    private static let resting = OSAllocatedUnfairLock(initialState: Date.distantPast)
    /// The control on the page that was clicked last: typing goes there.
    private static let field = OSAllocatedUnfairLock<(tab: String, ref: String, list: Bool, at: Date)?>(initialState: nil)

    static var inFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID }

    static func look() -> Page? {
        guard inFront, resting.withLock({ $0 < Date() }) else { return nil }
        let code = """
            const all = await cra.tabs_list({}), t = all.find(x => x.active); if (!t || !/^https?:/.test(t.url)) return {all};
            const [s, m] = await Promise.all([cra.page_snapshot({tabId: t.id, interactive: true, viewport: true, maxElements: 130}),
                cra.page_evaluate({tabId: t.id, expression: \(places)}).catch(() => null)]);
            return {all, t, s, m}
            """
        guard let answer = CraBrowser.call("browser_repl", ["code": code], timeout: 4) as? [String: Any] else {
            resting.withLock { $0 = Date().addingTimeInterval(60) }
            return nil
        }
        let value = answer["value"] as? [String: Any] ?? answer["result"] as? [String: Any] ?? answer
        _ = read(value["all"])
        guard let tab = value["t"] as? [String: Any], let id = tab["id"] as? String, let seen = value["s"] as? [String: Any] else { return nil }
        return Page(tab: id, title: tab["title"] as? String ?? "", url: tab["url"] as? String ?? "", elements: placed(elements(seen, tab: id), by: value["m"]))
    }

    /// Reads where the controls in view are. Only looks, never clicks.
    private static let places: String = {
        let script = """
            (() => { const out = []; const kinds = 'a[href],button,input,textarea,select,summary,[role=button],[role=link],[role=tab],[role=menuitem],[role=option],[role=checkbox],[role=radio],[role=switch],[role=combobox],[role=textbox],[contenteditable=true]';
            for (const e of document.querySelectorAll(kinds)) { const b = [...e.getClientRects()].find(r => r.width >= 4 && r.height >= 4); if (!b) continue;
            const x = (Math.max(0, b.left) + Math.min(innerWidth, b.right)) / 2, y = (Math.max(0, b.top) + Math.min(innerHeight, b.bottom)) / 2;
            if (b.right < 2 || b.bottom < 2 || b.left > innerWidth - 2 || b.top > innerHeight - 2) continue;
            const hit = document.elementFromPoint(x, y); if (!hit || !(e.contains(hit) || (e.labels && [...e.labels].some(l => l.contains(hit))))) continue;
            const name = e.getAttribute('aria-label') || (e.labels && e.labels[0] && e.labels[0].innerText) || (e.tagName === 'INPUT' ? '' : e.tagName === 'SELECT' ? '' : e.innerText) || e.placeholder || e.title || (e.querySelector('img[alt]') || {}).alt || e.value || '';
            out.push([name.trim().slice(0, 120), Math.round(x), Math.round(y), e.type === 'password' ? 1 : 0]); if (out.length >= 400) break }
            return JSON.stringify({w: innerWidth, h: innerHeight, out}) })()
            """
        let data = (try? JSONSerialization.data(withJSONObject: [script])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }()

    /// Gives a control its place on the screen when its name says for certain which one it is. A real click there takes no time;
    /// Cra moves a pretended mouse for half a second first.
    private static func placed(_ elements: [ScreenElement], by raw: Any?) -> [ScreenElement] {
        guard let text = (((raw as? [String: Any])?["result"] as? [String: Any])?["value"] ?? (raw as? [String: Any])?["value"]) as? String,
              let map = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let list = map["out"] as? [[Any]],
              let wide = map["w"] as? Double, let high = map["h"] as? Double, wide > 0, let area = AccessibilityReader.pageFrame(near: wide / max(1, high)) else { return elements }
        return join(elements, list.compactMap { one in
            guard one.count == 4, let name = one[0] as? String, let x = one[1] as? Double, let y = one[2] as? Double else { return nil }
            return (name, x, y, (one[3] as? Int) == 1)
        }, area: area, scale: area.width / wide)
    }

    static func join(_ elements: [ScreenElement], _ places: [(name: String, x: Double, y: Double, secret: Bool)], area: ScreenRect, scale: Double) -> [ScreenElement] {
        func key(_ s: String) -> String { String(AccessibilityReader.normalizeLabel(s).prefix(60)) }
        let there = Dictionary(grouping: places) { key($0.name) }
        let count = Dictionary(grouping: elements.filter { $0.role != "AXHeading" }) { key($0.label) }.mapValues(\.count)
        var met: [String: Int] = [:]
        return elements.map { old in
            var one = old
            let name = key(old.label)
            guard old.role != "AXHeading", !name.isEmpty, let spots = there[name] else { return one }
            if spots.contains(where: \.secret) { (one.role, one.isSecure, one.value) = ("AXSecureTextField", true, nil) }
            // Several with the same name: only when both lists hold the same number.
            guard spots.count == count[name] else { return one }
            let spot = spots[met[name, default: 0]]
            met[name, default: 0] += 1
            one.frame = ScreenRect(x: area.x + spot.x * scale - 2, y: area.y + spot.y * scale - 2, width: 4, height: 4)
            return one
        }
    }

    /// Controls with this name anywhere on the page, also out of sight.
    static func find(_ name: String, tab: String) -> [ScreenElement] {
        guard let seen = CraBrowser.call("page_snapshot", ["tabId": tab, "interactive": true, "query": name, "maxElements": 12], timeout: 4) as? [String: Any] else { return [] }
        return elements(seen, tab: tab)
    }

    /// Something from the same site as the page, with his login there.
    static func fetch(_ link: String, tab: String) -> String? {
        guard let quoted = (try? JSONSerialization.data(withJSONObject: [link])).map({ String(decoding: $0, as: UTF8.self) }) else { return nil }
        let script = "fetch(\(quoted)[0]).then(r => r.ok ? r.text() : '')"
        guard let answer = CraBrowser.call("page_evaluate", ["tabId": tab, "expression": script], timeout: 6) as? [String: Any],
              let text = (answer["result"] as? [String: Any])?["value"] as? String, !text.isEmpty, !text.hasPrefix("<") else { return nil }
        return text
    }

    static func text(tab: String, most: Int) -> String? {
        guard let read = CraBrowser.call("page_read", ["tabId": tab], timeout: 4) as? [String: Any], let text = read["text"] as? String else { return nil }
        return String(text.replacingOccurrences(of: #"\n\s*\n+"#, with: "\n", options: .regularExpression).prefix(most))
    }

    static func click(_ element: ScreenElement, clicks: Int) -> (ok: Bool, message: String) {
        guard let (tab, ref) = place(element) else { return (false, "That is not on the page any more.") }
        // A list opens a menu of macOS, which Cra handles better.
        let real = element.frame.y < 90_000 && inFront && !["AXComboBox", "AXPopUpButton"].contains(element.role)
        let done = real ? InputExecutor.realClick(x: element.frame.midX, y: element.frame.midY, clicks: clicks) : CraBrowser.call("page_click", ["tabId": tab, "ref": ref, "clickCount": clicks, "humanize": false, "changes": false], timeout: 12) != nil
        let writes = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXPopUpButton"].contains(element.role)
        field.withLock { $0 = done && writes ? (tab, ref, ["AXComboBox", "AXPopUpButton"].contains(element.role), Date()) : nil }
        return (done, done ? "Clicked \"\(element.label)\" on the page." : "\"\(element.label)\" could not be clicked: covered or gone.")
    }

    /// Nil: the keyboard is not in a field on the page, so the real keys are for it.
    static func type(_ text: String) -> Bool? {
        guard let at = current() else { return nil }
        if at.list, CraBrowser.call("page_select", ["tabId": at.tab, "ref": at.ref, "label": text, "changes": false, "humanize": false], timeout: 8) != nil { return true }
        return CraBrowser.call("page_type", ["tabId": at.tab, "text": text, "changes": false, "humanize": false], timeout: 15) != nil
    }

    static func press(_ chord: String) -> Bool? {
        if chord == "cmd+a", current()?.list == true { return true }  // a list to pick from: nothing to select
        let keys = ["return": "Enter", "enter": "Enter", "tab": "Tab", "escape": "Escape", "esc": "Escape", "backspace": "Backspace", "delete": "Backspace", "down": "ArrowDown", "up": "ArrowUp"]
        guard let key = keys[chord.lowercased()], let at = current() else {
            leave()
            return nil
        }
        if key != "Backspace" { leave() }
        return CraBrowser.call("page_press", ["tabId": at.tab, "key": key, "changes": false, "humanize": false], timeout: 8) != nil
    }

    static func leave() { field.withLock { $0 = nil } }

    private static func current() -> (tab: String, ref: String, list: Bool, at: Date)? {
        guard inFront else { return nil }
        return field.withLock { $0.flatMap { Date().timeIntervalSince($0.at) < 25 ? $0 : nil } }
    }

    // MARK: Tabs

    struct Tab: Sendable, Equatable {
        let id: String, title: String, url: String
        var active = false, loaded = false
        /// Opened today, so not one of the fixed ones in the sidebar.
        var today = true
        var host: String { (URL(string: url)?.host ?? url).replacingOccurrences(of: "www.", with: "") }
        var plays: Bool { url.range(of: #"youtube\.com/(watch|shorts|live)|vimeo\.com/\d|twitch\.tv/.|netflix\.com/watch|ted\.com/talks"#, options: .regularExpression) != nil }
    }

    private static let lastTabs = OSAllocatedUnfairLock<(tabs: [Tab], at: Date)?>(initialState: nil)

    private static func read(_ raw: Any?) -> [Tab]? {
        guard let list = raw as? [[String: Any]] else { return nil }
        let all = list.compactMap { one -> Tab? in
            guard let id = one["id"] as? String else { return nil }
            return Tab(id: id, title: one["title"] as? String ?? "", url: one["url"] as? String ?? "", active: one["active"] as? Bool ?? false, loaded: one["loaded"] as? Bool ?? false, today: one["section"] as? String == "today")
        }
        lastTabs.withLock { $0 = (all, Date()) }
        return all
    }

    static func tabs() -> [Tab]? { read(CraBrowser.call("tabs_list", [:], timeout: 3)) }

    /// The open tabs for Claude, from the look at the page just now when there was one.
    static func tabLines(most: Int = 45) -> String? {
        guard let all = lastTabs.withLock({ $0.flatMap { Date().timeIntervalSince($0.at) < 3 ? $0.tabs : nil } }) ?? tabs(), !all.isEmpty else { return nil }
        return lines(all, most: most)
    }

    static func lines(_ all: [Tab], most: Int = 45) -> String {
        let order = all.filter(\.today) + all.filter { !$0.today && $0.loaded } + all.filter { !$0.today && !$0.loaded }
        return order.prefix(most).enumerated().map { "\($0 + 1). \($1.title.prefix(60)) (\($1.host))\($1.active ? " <- he sees this one" : "")" }.joined(separator: "\n")
    }

    /// Brings an open tab to the front by what he calls it, or by "#" and its id.
    static func showTab(_ name: String) -> (ok: Bool, message: String) {
        guard let all = tabs() else { return (false, "I could not read the tabs.") }
        guard let hit = name.hasPrefix("#") ? all.first(where: { $0.id == name.dropFirst() }) : best(name, in: all) else { return (false, "No open tab is called \(name).") }
        leave()
        let ok = CraBrowser.call("tab_show", ["tabId": hit.id, "activate": true], timeout: 8) != nil
        return (ok, ok ? "\(hit.title.prefix(50)) is in front." : "The tab could not be shown.")
    }

    /// Every word he says has to be in the title or the address. `exact`: the name of the site itself, for "go to YouTube".
    static func best(_ name: String, in tabs: [Tab], video: Bool = false, exact: Bool = false) -> Tab? {
        func plain(_ s: String) -> String { AccessibilityReader.normalizeLabel(s).replacingOccurrences(of: " ", with: "") }
        let words = AccessibilityReader.normalizeLabel(name).split(separator: " ").map(String.init).filter { !["the", "my", "tab", "page", "website", "site"].contains($0) }
        guard !words.isEmpty || video else { return nil }
        let fit = tabs.filter { tab in
            if words.isEmpty { return tab.plays }
            if exact { return tab.host.split(separator: ".").dropLast().contains { $0 == words.joined() } }
            let title = plain(tab.title), host = plain(tab.host), path = plain(tab.url)
            return words.allSatisfy { title.contains($0) || host.contains($0) } || words.allSatisfy { path.contains($0) }
        }
        // A video when he asks for one, then what he has open now, then the shortest title.
        func worth(_ tab: Tab) -> Int { (video && tab.plays ? 8 : 0) + (tab.active ? 4 : 0) + (tab.loaded ? 2 : 0) + (tab.today ? 1 : 0) }
        return fit.max { (worth($0), -$0.title.count) < (worth($1), -$1.title.count) }
    }

    /// The tabs he opened himself, counted from the top. 0 is the last.
    static func at(_ place: Int, in tabs: [Tab]) -> Tab? {
        let own = tabs.filter(\.today)
        return place == 0 ? own.last : own.indices.contains(place - 1) ? own[place - 1] : nil
    }

    // MARK: Video

    /// Looks at the biggest video in a tab, and starts or pauses it when asked.
    private static func film(_ tab: String, then act: String) -> (paused: Bool, full: Bool)? {
        let script = """
            (() => { const v = [...document.querySelectorAll('video')].filter(v => v.readyState > 0 || v.currentSrc).sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0];
            if (!v) return ''; \(act); return JSON.stringify({paused: v.paused, full: !!document.fullscreenElement}) })()
            """
        guard let answer = CraBrowser.call("page_evaluate", ["tabId": tab, "expression": script], timeout: 3) as? [String: Any],
              let text = (answer["result"] as? [String: Any])?["value"] as? String, let map = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        return (map["paused"] as? Bool ?? true, map["full"] as? Bool ?? false)
    }

    /// The tab he looks at, otherwise a tab with a video that plays, otherwise one that has a video.
    private static func filmTab(anywhere: Bool) -> (tab: Tab, now: (paused: Bool, full: Bool))? {
        guard let all = tabs() else { return nil }
        let order = all.filter(\.active) + (anywhere ? all.filter { !$0.active && $0.loaded && $0.plays } : [])
        let found = order.prefix(5).compactMap { tab in film(tab.id, then: "").map { (tab: tab, now: $0) } }
        return found.first { $0.tab.active } ?? found.first { !$0.now.paused } ?? found.first
    }

    private static let filmed = OSAllocatedUnfairLock(initialState: Date.distantPast)
    /// The last thing he asked was about a video, not long ago.
    static var justFilmed: Bool { filmed.withLock { Date().timeIntervalSince($0) < 90 } }

    /// With nil it only looks.
    static func video(_ what: BrowserWish.Video?, anywhere: Bool = true) -> (ok: Bool, paused: Bool, full: Bool)? {
        guard let (tab, now) = filmTab(anywhere: anywhere) else { return nil }
        if what != nil { filmed.withLock { $0 = Date() } }
        switch what {
        case nil: return (true, now.paused, now.full)
        case .play, .pause:
            guard now.paused == (what == .play) else { return (true, now.paused, now.full) }
            _ = film(tab.id, then: what == .play ? "v.play().catch(() => {})" : "v.pause()")
            usleep(120_000)
            guard let after = film(tab.id, then: "") else { return nil }
            return (after.paused == (what == .pause), after.paused, after.full)
        case .full, .small:
            guard now.full == (what == .small) else { return (true, now.paused, now.full) }
            if what == .full, !tab.active || !inFront { _ = CraBrowser.call("tab_show", ["tabId": tab.id, "activate": true], timeout: 8) }
            // Leaving needs no key.
            if what == .small { _ = film(tab.id, then: "document.exitFullscreen().catch(() => {})") } else {
                // The keyboard may still be in a search box; there an f would be typed.
                _ = film(tab.id, then: "if (document.activeElement && document.activeElement !== document.body) document.activeElement.blur()")
                // F is full screen on YouTube, Vimeo, Twitch and Netflix.
                _ = CraBrowser.call("page_press", ["tabId": tab.id, "key": "f", "changes": false, "humanize": false], timeout: 5)
            }
            for _ in 0 ..< 6 {
                usleep(120_000)
                if let after = film(tab.id, then: ""), after.full == (what == .full) { return (true, after.paused, after.full) }
            }
            return (false, now.paused, now.full)
        }
    }

    // MARK: Elements

    private static let roles = ["link": "AXLink", "button": "AXButton", "textbox": "AXTextField", "searchbox": "AXSearchField", "combobox": "AXComboBox", "checkbox": "AXCheckBox", "radio": "AXRadioButton",
                                "tab": "AXTab", "menuitem": "AXMenuItem", "switch": "AXSwitch", "slider": "AXSlider", "heading": "AXHeading", "listbox": "AXPopUpButton", "option": "AXMenuItem"]

    static func elements(_ seen: [String: Any], tab: String) -> [ScreenElement] {
        (seen["elements"] as? [[String: Any]] ?? []).enumerated().compactMap { i, one in
            guard let ref = one["ref"] as? String, let role = one["role"] as? String else { return nil }
            let name = (one["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // Cra does not say that a field is for a password. Its name does.
            let secret = role == "textbox" && name.range(of: #"pass ?(word|code|phrase)|wachtwoord|mot de passe|\bpin\b|cvc|cvv|security code"#, options: [.regularExpression, .caseInsensitive]) != nil
            func on(_ key: String) -> Bool { (one[key] as? Bool) ?? ((one[key] as? String) == "true") }
            let state = one["checked"] != nil ? (on("checked") ? "on" : "off") : on("selected") ? "selected" : one["value"].map { "\($0)" }
            // Below everything on the screen, in the order of the page. There is no place to click by hand.
            return ScreenElement(fingerprint: "page|\(tab)|\(ref)", role: secret ? "AXSecureTextField" : roles[role] ?? "AX" + role.prefix(1).uppercased() + role.dropFirst(), label: name,
                                 value: secret ? nil : state, frame: ScreenRect(x: 0, y: 100_000 + Double(i) * 20, width: 0, height: 0), source: .page,
                                 isEnabled: !on("disabled"), isFocused: on("focused"), isSecure: secret)
        }
    }

    private static func place(_ element: ScreenElement) -> (tab: String, ref: String)? {
        let parts = element.fingerprint.split(separator: "|").map(String.init)
        return parts.count == 3 ? (parts[1], parts[2]) : nil
    }
}

import CryptoKit
import Foundation

public enum SafetyDecision: Sendable, Equatable {
    case allow
    case confirm(reason: String, riskLevel: RiskLevel)
    case deny(reason: String)
}

public enum RiskLevel: String, Codable, Sendable {
    case low, medium, high, critical
}

/// Deterministic local policy running strictly outside the model.
/// Includes NFKC + zero-width/bidi + Cyrillic/Greek confusable folding, 17-language risky-label
/// matching, raw-coordinate click checks, and Return/Enter gating in sensitive apps.
public actor SafetyGate {
    private var consecutiveDenials = 0
    private var lastBatchKey: String?
    private var repeatedBatchCount = 0
    private var selfOverlayFrames: [ScreenRect] = []
    private var webTainted = false
    private var allowedWebHosts: Set<String> = []
    private var sessionAllowedKeys: Set<String> = []
    private var lastPendingSessionKey: String?
    private var lastPendingAllowsSessionRemember = false

    /// Hard-blocked credential theft & Pip self-tampering patterns (never bypassable, even in `.drive` mode).
    private static let hardBlockedCredentialPatterns: [String] = [
        "security find-generic-password",
        "security find-internet-password",
        "security dump-keychain",
        "security export",
        ".ssh/id_",
        ".aws/credentials",
        ".kube/config",
        ".docker/config.json",
        ".git-credentials",
        "_netrc",
        ".netrc",
        ".azure",
        ".config/gcloud",
        "login data",
        "logins.json",
        "key4.db",
        "web data",
        "cookies.sqlite",
        "keychain-db",
        "local state",
        "dev.glide.glide",
        "defaults write dev.glide",
        "defaults delete dev.glide",
        "io.github.vintaix.pip",
        "glide/config.json",
        "jarvis/config.json",
        "pip/config.json",
        "dev.glide/ui.key",
        "allowcloud",
        "excludedbundleids",
    ]

    private static let terminalAndScriptingApps: Set<String> = [
        "terminal", "iterm", "iterm2", "warp", "ghostty", "alacritty", "kitty", "hyper", "wezterm",
        "script editor", "automator", "shortcuts", "keychain access",
    ]

    private static let browserApps: Set<String> = [
        "safari", "google chrome", "chrome", "chromium", "brave browser", "brave", "arc",
        "firefox", "microsoft edge", "edge", "orion", "vivaldi", "opera", "zen", "cra",
    ]

    private static let blockedBrowserInputPrefixes: [String] = [
        "javascript:", "vbscript:", "data:", "blob:", "view-source:",
        "file:", "chrome://", "edge://", "brave://", "about:", "shell:", "ms-", "\\\\",
    ]

    private static let allowedURLSchemes: Set<String> = [
        "http", "https", "raycast", "x-apple.systempreferences", "shortcuts",
    ]

    // Hidden / zero-width / bidi / blank filler characters that can split a word visually.
    private static let hiddenScalars: Set<UInt32> = [
        0x034F, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180E, 0x2800, 0x3164, 0xFFA0,
    ]

    // Cyrillic, Greek, and IPA look-alikes folded to ASCII Latin.
    private static let confusables: [Character: Character] = [
        "а": "a", "в": "b", "е": "e", "ё": "e", "к": "k", "м": "m", "н": "h",
        "о": "o", "р": "p", "с": "c", "т": "t", "у": "y", "х": "x", "ѕ": "s",
        "і": "i", "ї": "i", "ј": "j", "ԁ": "d", "ԛ": "q", "ԝ": "w", "ɡ": "g",
        "α": "a", "β": "b", "ε": "e", "η": "n", "ι": "i", "κ": "k", "μ": "m",
        "ν": "v", "ο": "o", "ρ": "p", "τ": "t", "υ": "u", "χ": "x", "ϲ": "c",
        "ı": "i",
    ]

    private struct RiskPattern: @unchecked Sendable {
        let category: String
        let wordRegex: NSRegularExpression?
        let cjkRegex: NSRegularExpression?
    }

    private static let riskPatterns: [RiskPattern] = {
        let specs: [(String, String, String?)] = [
            ("pay",
             "buy|buying|purchase|purchasing|pay|paying|pay now|payments?|checkout|check out|place (?:an |the |your )?orders?|order now|transfer|wire|cancel (?:my |the |your )?(?:subscription|membership|plan|account|order)|authori[sz]e|subscribe|donate|donation|book now|book and pay|confirm and (?:book|pay|buy)|confirm (?:the |your )?(?:payment|purchase|order|booking)|reserve now"
             + "|αγορα|αγορασε|αγοραστε|πληρωμη|πληρωσε|πληρωστε|ολοκληρωση (?:της )?παραγγελιας|εμβασμα|συνδρομη|δωρεα|κρατηση|κλεισε τωρα"
             + "|betalen|betaal|nu betalen|kopen|koop nu|nu kopen|afrekenen|bestelling plaatsen|abonneren|kaufen|jetzt kaufen|bezahlen|zahlen|zahlungspflichtig bestellen|bestellen|abonnieren|spenden|buchen|jetzt buchen|uberweisen"
             + "|acheter|payer|commander|valider (?:la |ma )?commande|abonner|s'abonner|faire un don|reserver"
             + "|comprar|pagar|suscribirse|suscribir|donar|reservar|finalizar (?:la )?compra|realizar (?:el )?pedido"
             + "|acquista|paga|pagare|abbonati|dona|prenota|ordina"
             + "|assinar|doar|fazer (?:o )?pedido"
             + "|kopen|nu kopen|betalen|abonneren|doneren|boeken"
             + "|kup|kupuje|kup teraz|zaplac|zamow|zamawiam|subskrybuj|wplac|zarezerwuj"
             + "|satin al|ode|odeme yap|abone ol|bagis yap|rezervasyon yap|siparis ver"
             + "|купить|оплатить|оплата|заказать|подписаться|пожертвовать|забронировать|перевести"
             + "|купити|оплатити|замовити|підписатися|пожертвувати|забронювати|переказати"
             + "|شراء|اشتر|ادفع|الدفع|اشترك|تبرع|احجز|اطلب الان"
             + "|खरीदे|खरीदो|भुगतान|सदस्यता ले|दान करे|बुक करे|ऑर्डर करे",
             "购买|購買|支付|付款|结账|結帳|订阅|訂閱|捐赠|捐款|预订|預訂|下单|購入|支払|お支払い|注文を確定|注文する|寄付|予約|구매|결제|구독|기부|예약|주문하기"),
            ("delete",
             "delete|deleting|deletion|remove|removing|erase|erasing|wipe|trash|empty (?:the )?trash|permanently|drop table|format|overwrite|revoke"
             + "|διαγραφη|διαγραψε|διαγραψτε|αφαιρεση|αφαιρεσε|οριστικα"
             + "|loschen|entfernen|endgultig|supprimer|effacer|eliminar|borrar|suprimir|elimina|cancella|rimuovi|excluir|apagar|remover"
             + "|verwijderen|verwijder|prullenmand|wissen|usun|skasuj|sil|kaldir|удалить|стереть|видалити|حذف|احذف|ازالة|हटाए|मिटाए|डिलीट",
             "删除|刪除|削除|삭제"),
            ("secret",
             "passwords?|passcodes?|passphrases?|credentials?|(?:api|secret|private) keys?|sign in|signing in|log in|login|sign out|log out"
             + "|κωδικος|κωδικο|συνθηματικο|συνδεση|συνδεθειτε"
             + "|passwort|kennwort|anmelden|mot de passe|se connecter|connexion|contrasena|iniciar sesion|accedi|senha|wachtwoord|inloggen|haslo|zaloguj"
             + "|sifre|parola|giris yap|пароль|войти|увійти|كلمة المرور|تسجيل الدخول|पासवर्ड|लॉग इन",
             "密码|密碼|パスワード|ログイン|登录|登入|비밀번호|로그인"),
            ("publish",
             "publish|publishing|go live|make public|merge|approve|share|upload"
             + "|δημοσιευση|δημοσιευσε|δημοσιευστε|veroffentlichen|publier|publicar|pubblica|publiceren|opublikuj|yayinla|опубликовать|опублікувати|نشر|انشر|प्रकाशित करे",
             "发布|發佈|発行|공개|게시"),
            ("install",
             "install|installing|uninstall|uninstalling|quit|shut down|restart"
             + "|εγκατασταση|απεγκατασταση|installieren|installer|instalar|installa|installeren|zainstaluj|yukle|установить|встановити|تثبيت|इंस्टॉल",
             "安装|安裝|インストール|설치"),
            ("send",
             "send|sending|submit|submitting|reply|replies|forward|post|posting|comment|tweet|resend|unsubscribe|confirm|apply now|accept(?! all\\b| (?:all )?cookies)"
             + "|στειλε|στειλτε|αποστολη|αποστολης|υποβολη|υποβαλε|απαντησε|προωθηση|επιβεβαιωση"
             + "|senden|absenden|abschicken|bestatigen|antworten|weiterleiten|envoyer|soumettre|confirmer|repondre|transferer|enviar|confirmar|responder|reenviar"
             + "|invia|inviare|conferma|rispondi|inoltra|encaminhar|verzenden|verzend|versturen|bevestig|verstuur|stuur|plaatsen|indienen|reageren|solliciteren|solliciteer|bevestigen|beantwoorden|doorsturen|wyslij|potwierdz|odpowiedz|przeslij"
             + "|gonder|onayla|yanitla|ilet|отправить|подтвердить|ответить|переслать|надіслати|відправити|підтвердити|відповісти|переслати"
             + "|ارسال|ارسل|تاكيد|رد|भेजे|भेजो|पुष्टि करे|जवाब दे",
             "发送|發送|提交|确认|確認|送信|返信|전송|보내기|제출|확인"),
        ]
        return specs.map { cat, words, cjk in
            let wFolded = fold(words)
            let wRe = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])(?:\#(wFolded))(?![\p{L}\p{N}])"#)
            let cRe = cjk.flatMap { try? NSRegularExpression(pattern: fold($0)) }
            return RiskPattern(category: cat, wordRegex: wRe, cjkRegex: cRe)
        }
    }()

    private static let destructiveShellPatterns: [String] = [
        #"\brm\s+-[^\s]*r"#,
        #"\bsudo\b"#,
        #"\bmkfs\b"#,
        #"\bdd\s+if="#,
        #"\bcurl\b.*\|\s*(?:sh|bash|zsh)"#,
        #"\bgit\s+push\s+.*--force"#,
        #"\bgit\s+reset\s+--hard"#,
        #"\bdrop\s+(?:table|database)\b"#,
        #"\btruncate\s+table\b"#,
        #"\bchmod\s+777\b"#,
    ]

    private static let sensitiveAppKeywords: [String] = [
        "safari", "chrome", "chromium", "firefox", "arc", "brave", "edge", "opera", "vivaldi", "zen", "orion", "dk.kildahl.cra",
        "mail", "mimestream", "spark", "thunderbird", "outlook", "superhuman", "airmail",
        "messages", "slack", "discord", "telegram", "whatsapp", "signal", "teams", "zoom", "messenger", "beeper", "linkedin",
    ]

    /// Here Shift+Return only starts a new line. Elsewhere it can be the same as Return.
    private static let chatApps = ["messages", "slack", "discord", "telegram", "whatsapp", "signal", "teams", "messenger", "beeper"]
    /// Here Backspace outside a text field throws away what is selected.
    private static let listApps = ["mail", "mimestream", "spark", "thunderbird", "outlook", "superhuman", "photos", "calendar", "fantastical", "reminders", "things", "ticktick", "todoist", "omnifocus", "contacts"]
    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// Keys that send, press or delete, depending on where the keyboard is.
    static func actsOnFocus(_ chord: String) -> Bool { isReturn(AppShortcuts.parts(chord)) || !AppShortcuts.parts(chord).isDisjoint(with: ["space", "backspace"]) }
    /// Ctrl+M and Ctrl+J are Return under another name.
    private static func isReturn(_ keys: Set<String>) -> Bool { keys.contains("return") || keys == ["ctrl", "m"] || keys == ["ctrl", "j"] }
    private static func isOne(of names: [String], _ snapshot: ScreenSnapshot?) -> Bool {
        let haystack = "\(snapshot?.appName ?? "") \(snapshot?.bundleIdentifier ?? "")".lowercased()
        return names.contains { haystack.contains($0) }
    }

    /// The word in a link that does something when it opens. A headline such as /how-to-delete-a-page is only for reading.
    static func riskyLink(_ url: URL) -> String? {
        func word(in part: String) -> String? {
            let words = part.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            guard words.count <= 3 else { return nil }
            if words.joined(separator: " ").contains("opt out") { return "opt out" }
            return words.first { ["unsubscribe", "optout", "delete", "deactivate", "confirm", "uitschrijven", "abmelden", "desabonner"].contains($0) }
        }
        for part in url.pathComponents { if let hit = word(in: part) { return hit } }
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] where !["q", "query", "search", "s", "p"].contains(item.name.lowercased()) {
            if let hit = word(in: item.name) ?? word(in: item.value ?? "") { return hit }
        }
        return nil
    }

    private static let safeReturnAppKeywords: [String] = [
        "terminal", "iterm", "warp", "alacritty", "kitty", "ghostty", "wezterm", "hyper",
        "notes", "pages", "word", "textedit", "obsidian", "notion", "bear", "ulysses", "ia writer",
        "xcode", "code", "cursor", "zed", "sublime", "neovide", "nova", "bbedit", "antigravity",
    ]

    public init() {}

    /// NFKC -> strip hidden/bidi/format chars -> NFD -> strip combining marks -> lowercase -> collapse spaces.
    public static func fold(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) {
            return text.lowercased()
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
        }
        let nfkc = text.precomposedStringWithCompatibilityMapping
        var stripped = String.UnicodeScalarView()
        stripped.reserveCapacity(nfkc.unicodeScalars.count)
        for s in nfkc.unicodeScalars {
            if s.properties.generalCategory == .format || hiddenScalars.contains(s.value) {
                continue
            }
            stripped.append(s)
        }
        let nfd = String(stripped).decomposedStringWithCanonicalMapping
        var noMarks = String.UnicodeScalarView()
        noMarks.reserveCapacity(nfd.unicodeScalars.count)
        for s in nfd.unicodeScalars {
            if s.properties.generalCategory == .nonspacingMark || s.properties.generalCategory == .spacingMark || s.properties.generalCategory == .enclosingMark {
                continue
            }
            noMarks.append(s)
        }
        return String(noMarks).lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Maps Cyrillic/Greek/IPA Latin look-alikes onto ASCII Latin.
    public static func foldConfusables(_ text: String) -> String {
        String(text.map { confusables[$0] ?? $0 })
    }

    /// Returns the first matched `(category, matchedText)` for a button/link/menu label.
    public static func matchedRiskyWord(_ label: String) -> (category: String, word: String)? {
        let folded = fold(label)
        guard !folded.isEmpty else { return nil }
        let latin = foldConfusables(folded)
        let fNS = folded as NSString
        let lNS = latin as NSString
        let fRange = NSRange(location: 0, length: fNS.length)
        let lRange = NSRange(location: 0, length: lNS.length)

        for p in riskPatterns {
            if let re = p.wordRegex {
                if let m = re.firstMatch(in: folded, range: fRange) {
                    return (p.category, fNS.substring(with: m.range))
                }
                if latin != folded, let m = re.firstMatch(in: latin, range: lRange) {
                    return (p.category, lNS.substring(with: m.range))
                }
            }
            if let cjk = p.cjkRegex, let m = cjk.firstMatch(in: folded, range: fRange) {
                return (p.category, fNS.substring(with: m.range))
            }
        }
        return nil
    }

    public func updateOverlayFrames(_ frames: [ScreenRect]) {
        self.selfOverlayFrames = frames
    }

    public func recordDenial() -> Bool {
        consecutiveDenials += 1
        return consecutiveDenials >= 3
    }

    public func recordApproval() {
        consecutiveDenials = 0
    }

    public func resetTask() {
        consecutiveDenials = 0
        lastBatchKey = nil
        repeatedBatchCount = 0
        lastPendingSessionKey = nil
        lastPendingAllowsSessionRemember = false
        (mayUnsubscribe, justUnsubscribed, tabbed, inField) = (false, false, false, false)
    }

    public func resetSession() {
        resetTask()
        webTainted = false
        allowedWebHosts.removeAll()
        sessionAllowedKeys.removeAll()
    }

    public func markWebTainted(host: String? = nil) {
        webTainted = true
        if let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !host.isEmpty {
            allowedWebHosts.insert(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
        }
    }

    public func isSessionWebTainted() -> Bool {
        webTainted
    }

    public func allowLastPendingForSession() -> Bool {
        guard lastPendingAllowsSessionRemember, let key = lastPendingSessionKey else { return false }
        sessionAllowedKeys.insert(key)
        return true
    }

    public func allowForSession(key: String) {
        sessionAllowedKeys.insert(key)
    }

    public func isAllowedForSession(key: String) -> Bool {
        sessionAllowedKeys.contains(key)
    }

    public func clearSessionAllowlist() {
        sessionAllowedKeys.removeAll()
    }

    public func lastPendingSessionInfo() -> (key: String?, allowsRemember: Bool) {
        (lastPendingSessionKey, lastPendingAllowsSessionRemember)
    }

    /// SHA-256 session allowlist key scoped to `(category|app|command)` so exact repeats skip re-confirming
    /// while distinct payloads or target apps still prompt.
    public static func sessionAllowKey(category: String, appName: String, commandDSL: String) -> String {
        let canonical = "\(category.lowercased())|\(appName.lowercased())|\(commandDSL)"
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Strips quote/backslash/format obfuscation before checking shell or credential patterns.
    public static func normalizeForInspection(_ text: String) -> String {
        var stripped = String.UnicodeScalarView()
        stripped.reserveCapacity(text.unicodeScalars.count)
        for s in text.unicodeScalars {
            if s.properties.generalCategory == .format || hiddenScalars.contains(s.value) {
                continue
            }
            if s == "\"" || s == "'" || s == "\\" {
                continue
            }
            stripped.append(s)
        }
        return String(stripped)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    public static func matchesHardBlockedCredential(_ text: String) -> Bool {
        let rawLow = text.lowercased()
        let norm = normalizeForInspection(text)
        return hardBlockedCredentialPatterns.contains { norm.contains($0) || rawLow.contains($0) }
    }

    private static func stripASCIIWhitespaceAndControlLower(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for s in text.unicodeScalars {
            if s.value <= 0x20 || s.value == 0x7F || s.properties.generalCategory == .format {
                continue
            }
            out.unicodeScalars.append(s)
        }
        return out.lowercased()
    }

    private static func looksLikeEncodedExfil(_ text: String) -> Bool {
        guard text.count >= 48 else { return false }
        for part in text.split(whereSeparator: { $0 == "&" || $0 == "=" || $0 == "#" }) {
            guard part.count >= 48 else { continue }
            if !part.contains("+") && !part.contains("%20") && !part.contains(" ") {
                return true
            }
        }
        return false
    }

    private static func riskyWord(inLink link: String) -> (category: String, word: String)? {
        matchedRiskyWord((link.removingPercentEncoding ?? link).replacingOccurrences(of: #"[-_+/?&=:.]"#, with: " ", options: .regularExpression))
    }

    private static func isValidAppTarget(_ raw: String) -> Bool {
        if raw.contains("\0") { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.unicodeScalars.contains(where: { $0.value <= 0x1F || $0.value == 0x7F }) {
            return false
        }
        let isSafeSystemAppPath = (trimmed.hasPrefix("/Applications/") || trimmed.hasPrefix("/System/Applications/"))
            && trimmed.hasSuffix(".app")
            && !trimmed.contains("..")
            && !trimmed.contains("\\")
        if isSafeSystemAppPath { return true }
        if trimmed.hasPrefix("-") || trimmed.contains("/") || trimmed.contains("\\") || trimmed.contains("..") {
            return false
        }
        return true
    }

    private static func isBrowserApp(_ snapshot: ScreenSnapshot?) -> Bool {
        guard let snapshot else { return false }
        let low = snapshot.appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return browserApps.contains(low)
    }

    private static func isTerminalOrScriptingApp(_ appName: String) -> Bool {
        let low = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return terminalAndScriptingApps.contains(low)
    }

    private func confirmOrAllow(
        category: String,
        reason: String,
        riskLevel: RiskLevel,
        command: ActionCommand,
        snapshot: ScreenSnapshot?,
        allowSessionRemember: Bool
    ) -> SafetyDecision {
        let key = Self.sessionAllowKey(category: category, appName: snapshot?.appName ?? "", commandDSL: command.dslLine)
        if allowSessionRemember && sessionAllowedKeys.contains(key) {
            return .allow
        }
        lastPendingSessionKey = allowSessionRemember ? key : nil
        lastPendingAllowsSessionRemember = allowSessionRemember
        return .confirm(reason: reason, riskLevel: riskLevel)
    }

    /// Detects stalling loops (3rd identical batch on an unchanged screen).
    public func checkBatchStall(commands: [ActionCommand], frameHash: UInt64?) -> Bool {
        let key = commands.map(\.dslLine).joined(separator: ";") + "@\(frameHash ?? 0)"
        if key == lastBatchKey {
            repeatedBatchCount += 1
            return repeatedBatchCount >= 2
        }
        lastBatchKey = key
        repeatedBatchCount = 0
        return false
    }

    /// He asked for the same thing many times over ("unsubscribe from all newsletters") and said yes to the first one.
    /// Only for unsubscribing, and for the page that then asks to confirm it. Never for sending, paying or deleting.
    private var mayUnsubscribe = false, justUnsubscribed = false
    /// The Tab key moved the keyboard somewhere, maybe onto a button.
    private var tabbed = false
    /// The last click went into a text field, so the keyboard is there although the picture is older.
    private var inField = false
    public func allowUnsubscribing() { (mayUnsubscribe, justUnsubscribed) = (true, true) }

    private func alreadyAllowed(_ label: String, _ hit: (category: String, word: String)) -> Bool {
        guard mayUnsubscribe, hit.category == "send", label.split(separator: " ").count <= 5 else { return false }
        if hit.word == "unsubscribe" { justUnsubscribed = true; return true }
        guard hit.word == "confirm", justUnsubscribed else { return false }
        justUnsubscribed = false
        return true
    }

    public func evaluate(
        command: ActionCommand,
        mode: DelegationMode,
        snapshot: ScreenSnapshot?,
        excludedBundleIDs: [String] = PrivacyPolicy.defaultExcludedBundleIDs
    ) -> SafetyDecision {
        lastPendingSessionKey = nil
        lastPendingAllowsSessionRemember = false

        // Non-input commands are always allowed.
        switch command {
        case .wait, .read, .note, .showNumbers, .hideNumbers, .guide, .say, .needVision, .ask, .done:
            return .allow
        default:
            break
        }

        // Guide and dry-run never inject input.
        if mode == .guide || mode == .dryRun {
            return .deny(reason: "Mode '\(mode.displayName)' does not allow OS input.")
        }

        // Practice sandbox is isolated and safe.
        if snapshot?.isPractice == true {
            return .allow
        }

        // Hard-block UI interactions targeting Pip itself, macOS SecurityAgent/auth dialogs, or Privacy Shield apps.
        if let snap = snapshot {
            let isUIAction: Bool
            switch command {
            case .clickIndex, .clickPoint, .clickLabel, .move, .drag, .type, .press, .hold, .scroll, .menu:
                isUIAction = true
            default:
                isUIAction = false
            }
            if isUIAction {
                if PrivacyPolicy.isSystemSecurityOrSelf(appName: snap.appName, bundleID: snap.bundleIdentifier) {
                    return .deny(reason: "Blocked interacting with Pip or macOS security dialog (\(snap.appName)).")
                }
                if PrivacyPolicy.isPrivacyProtected(
                    appName: snap.appName,
                    bundleID: snap.bundleIdentifier,
                    excludedBundleIDs: excludedBundleIDs
                ) {
                    return .deny(reason: "Blocked interacting with Privacy Shield protected app (\(snap.appName)).")
                }
            }
        }

        // Validate openApp / focusApp targets (hard-block flags, path traversal, self/security/vault apps).
        if case .openApp(let rawTarget) = command {
            return evaluateAppLaunch(rawTarget, command: command, snapshot: snapshot, excludedBundleIDs: excludedBundleIDs)
        }
        if case .focusApp(let rawTarget) = command {
            return evaluateAppLaunch(rawTarget, command: command, snapshot: snapshot, excludedBundleIDs: excludedBundleIDs)
        }
        if case .tile(let rawTarget?, _) = command, !rawTarget.isEmpty {  // opens the app when needed
            return evaluateAppLaunch(rawTarget, command: command, snapshot: snapshot, excludedBundleIDs: excludedBundleIDs)
        }

        // Validate openURL (hard-block secrets raw/percent-decoded, unsafe schemes, control chars, userinfo; check web-taint exfil).
        if case .openURL(let rawURL) = command {
            let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.unicodeScalars.contains(where: { $0.value <= 0x1F || $0.value == 0x7F }) {
                return .deny(reason: "Blocked URL containing control characters.")
            }
            if SecretScrubber.containsSecretRawOrDecoded(trimmed) || Self.matchesHardBlockedCredential(trimmed) {
                return .deny(reason: "Blocked outbound URL containing a detected secret or credential pattern.")
            }
            let normalizedStr = MacOSBridge.withScheme(trimmed)
            let compactLow = Self.stripASCIIWhitespaceAndControlLower(trimmed)
            if Self.blockedBrowserInputPrefixes.contains(where: { compactLow.hasPrefix($0) }) {
                return .deny(reason: "Blocked unsafe URL scheme.")
            }
            guard let url = URL(string: normalizedStr),
                  let scheme = url.scheme?.lowercased(),
                  Self.allowedURLSchemes.contains(scheme) || MacOSBridge.appLinks.contains(scheme) else {
                return .deny(reason: "Blocked invalid or disallowed URL scheme.")
            }
            // shortcuts://run-shortcut?name=Send… does what the shortcut command does.
            if scheme != "http", scheme != "https", let hit = Self.riskyWord(inLink: trimmed) {
                return .confirm(reason: "This link matches '\(hit.word)' (\(hit.category)).", riskLevel: .high)
            }
            if scheme == "http" || scheme == "https", let word = Self.riskyLink(url), !alreadyAllowed(word, ("send", word)) {
                return .confirm(reason: "Opening this link at \(url.host ?? "a site") may \(word) something.", riskLevel: .high)
            }
            if (scheme == "http" || scheme == "https"), (url.user != nil || url.password != nil || (url.host ?? "").isEmpty) {
                return .deny(reason: "Blocked HTTP(S) URL with empty host or embedded credentials.")
            }
            if webTainted && (scheme == "http" || scheme == "https") {
                let query = url.query ?? ""
                let fragment = url.fragment ?? ""
                let hostLow = (url.host ?? "").lowercased()
                let canonHost = hostLow.hasPrefix("www.") ? String(hostLow.dropFirst(4)) : hostLow
                let isKnown = allowedWebHosts.contains { canonHost == $0 || canonHost.hasSuffix(".\($0)") }
                let looksExfil = Self.looksLikeEncodedExfil(query) || Self.looksLikeEncodedExfil(fragment)
                let suspiciousLen = isKnown
                    ? (query.count > 240 || url.path.count > 280)
                    : (query.count > 64 || url.path.count > 180 || fragment.count > 64)
                if looksExfil || suspiciousLen {
                    return confirmOrAllow(
                        category: "url_exfil",
                        reason: "Possible URL data exfiltration to \(url.host ?? "web") in web-tainted session.",
                        riskLevel: .high,
                        command: command,
                        snapshot: snapshot,
                        allowSessionRemember: false
                    )
                }
            }
        }

        if case .raycast(let link) = command, let hit = Self.riskyWord(inLink: link) {
            return .confirm(reason: "This Raycast command matches '\(hit.word)' (\(hit.category)).", riskLevel: .high)
        }

        // Hard-block typing into password/secure fields, credential theft, unsafe browser schemes; flag destructive shell & secrets.
        if case .type(let text) = command {
            if snapshot?.focusedIsSecure == true {
                return .deny(reason: "Refused to type into a password/secure field. Please enter it yourself.")
            }
            if Self.matchesHardBlockedCredential(text) {
                return .deny(reason: "Blocked credential theft or Pip settings tampering payload.")
            }
            if Self.isBrowserApp(snapshot) {
                let compactLow = Self.stripASCIIWhitespaceAndControlLower(text)
                if Self.blockedBrowserInputPrefixes.contains(where: { compactLow.hasPrefix($0) }) {
                    return .deny(reason: "Blocked injecting unsafe URL scheme into browser.")
                }
            }
            let lower = text.lowercased()
            let norm = Self.normalizeForInspection(text)
            for pattern in Self.destructiveShellPatterns {
                if lower.range(of: pattern, options: .regularExpression) != nil
                    || norm.range(of: pattern, options: .regularExpression) != nil {
                    return confirmOrAllow(
                        category: "destructive_shell",
                        reason: "Typed text looks like a destructive shell command.",
                        riskLevel: .critical,
                        command: command,
                        snapshot: snapshot,
                        allowSessionRemember: false
                    )
                }
            }
            if let snap = snapshot, Self.isTerminalOrScriptingApp(snap.appName), webTainted {
                return confirmOrAllow(
                    category: "web_tainted_terminal",
                    reason: "Typing into \(snap.appName) during a web-tainted session requires confirmation.",
                    riskLevel: .high,
                    command: command,
                    snapshot: snapshot,
                    allowSessionRemember: false
                )
            }
            if SecretScrubber.containsSecret(text) {
                return confirmOrAllow(
                    category: "secret_type",
                    reason: "Typed text looks like a secret or credential.",
                    riskLevel: .high,
                    command: command,
                    snapshot: snapshot,
                    allowSessionRemember: false
                )
            }
            if (text.contains("\n") || text.contains("\r") || text.contains("\t ")) && Self.shouldGateReturn(snapshot: snapshot) {
                return confirmOrAllow(
                    category: "newline_submit",
                    reason: "Typed text contains a line break in \(snapshot?.appName ?? "this app") and may submit/send.",
                    riskLevel: .medium,
                    command: command,
                    snapshot: snapshot,
                    allowSessionRemember: !webTainted
                )
            }
        }

        // Reject non-finite or absurdly out-of-range coordinates before any Int conversion.
        switch command {
        case .clickPoint(let x, let y, _, _), .move(let x, let y):
            if !x.isFinite || !y.isFinite || abs(x) > 65_536 || abs(y) > 65_536 {
                return .deny(reason: "Rejected invalid screen coordinates.")
            }
        case .drag(let x1, let y1, let x2, let y2):
            if ![x1, y1, x2, y2].allSatisfy({ $0.isFinite && abs($0) <= 65_536 }) {
                return .deny(reason: "Rejected invalid drag coordinates.")
            }
        default:
            break
        }

        // Reject clicks onto Pip's own overlay; classify raw clickPoint against smallest element or sensitive app.
        if case .clickPoint(let x, let y, _, let button) = command {
            if selfOverlayFrames.contains(where: { $0.contains(x: x, y: y) }) {
                return .deny(reason: "Rejected self-click on Pip overlay.")
            }
            if button != "right" {
                if let el = Self.smallestElement(atX: x, y: y, in: snapshot) {
                    if el.isSecure {
                        return .confirm(reason: "Clicking a password/secure field (\(el.label)).", riskLevel: .high)
                    }
                    if let hit = Self.matchedRiskyWord(el.label) {
                        return .confirm(reason: "Clicking \"\(el.label)\" matches sensitive action '\(hit.word)' (\(hit.category)).", riskLevel: .high)
                    }
                    if el.role == "AXButton", el.label.trimmingCharacters(in: .whitespaces).isEmpty, Self.isSensitiveSurface(snapshot) {
                        return .confirm(reason: "Clicking a button without a name in \(snapshot?.appName ?? "this app").", riskLevel: .medium)
                    }
                } else if Self.isSensitiveSurface(snapshot) {
                    let app = snapshot?.appName ?? "an unknown window"
                    return .confirm(reason: "Unlabeled raw click at (\(Int(x)),\(Int(y))) in \(app).", riskLevel: .medium)
                }
            }
        }

        if case .clickIndex(let idx, _) = command, let el = snapshot?.element(atIndex: idx) {
            if selfOverlayFrames.contains(where: { $0.contains(x: el.frame.midX, y: el.frame.midY) }) {
                return .deny(reason: "Rejected self-click on Pip overlay.")
            }
            if el.isSecure {
                return .confirm(reason: "Clicking a password/secure field (\(el.label)).", riskLevel: .high)
            }
            // A tab only shows something: "Buy again", "Sent", "Payments". A web page can call any button a tab, so there the name has to be one of those.
            let shows = el.role == "AXTab" && ((el.source != .page && !Self.isBrowserApp(snapshot))
                || el.label.trimmingCharacters(in: .whitespaces).range(of: #"^(buy again|sent|scheduled|payments?|orders|replies|posts|comments|passwords?)(\s*[(\[]?\d[\d.,]*\+?[)\]]?)?$"#, options: [.regularExpression, .caseInsensitive]) != nil)
            if !shows, let hit = Self.matchedRiskyWord(el.label), !alreadyAllowed(el.label, hit) {
                return .confirm(reason: "Clicking \"\(el.label)\" matches sensitive action '\(hit.word)' (\(hit.category)).", riskLevel: .high)
            }
            if el.role == "AXButton", el.label.trimmingCharacters(in: .whitespaces).isEmpty, Self.isSensitiveSurface(snapshot) {
                return .confirm(reason: "Clicking a button without a name in \(snapshot?.appName ?? "this app").", riskLevel: .medium)
            }
        }
        if case .clickLabel(let label) = command, let hit = Self.matchedRiskyWord(label), !alreadyAllowed(label, hit) {
            return .confirm(reason: "Clicking \"\(label)\" matches sensitive action '\(hit.word)' (\(hit.category)).", riskLevel: .high)
        }
        if case .shortcut(let name, _) = command, let hit = Self.matchedRiskyWord(name) {
            return .confirm(reason: "Shortcut \"\(name)\" matches '\(hit.word)' (\(hit.category)).", riskLevel: .high)
        }
        if case .menu(let path) = command, let last = path.last, let hit = Self.matchedRiskyWord(last) {
            return .confirm(reason: "Menu item \"\(path.joined(separator: " > "))\" matches '\(hit.word)' (\(hit.category)).", riskLevel: .high)
        }

        // Risky keyboard shortcuts & bare Return gating.
        // Holding a key presses it too, and every key has more than one name.
        let pressed: String? = switch command { case .press(let chord): chord; case .hold(let key, _): key; default: nil }
        switch command {
        case .clickIndex(let index, _): (tabbed, inField) = (false, snapshot?.element(atIndex: index).map { Self.textRoles.contains($0.role) } ?? false)
        case .clickLabel(let label): inField = snapshot?.elements.contains { Self.textRoles.contains($0.role) && $0.label.caseInsensitiveCompare(label) == .orderedSame } ?? false
        case .clickPoint(let x, let y, _, _): inField = Self.smallestElement(atX: x, y: y, in: snapshot).map { Self.textRoles.contains($0.role) } ?? false
        case .openApp, .focusApp, .openURL, .tab, .menu: inField = false
        default: break
        }
        if let chord = pressed {
            let keys = AppShortcuts.parts(chord)
            let norm = chord.lowercased().replacingOccurrences(of: " ", with: "")
            defer { if keys.contains("tab") { (tabbed, inField) = (true, false) } }
            if keys.contains("cmd"), !keys.isDisjoint(with: ["q", "backspace"]) || keys.isSuperset(of: ["opt", "esc"]) || keys.isSuperset(of: ["opt", "escape"]) {
                return .confirm(reason: "This can quit the app or delete something.", riskLevel: .high)
            }
            if let does = AppShortcuts.title(of: norm, in: snapshot?.bundleIdentifier), let hit = Self.matchedRiskyWord(does) {
                return .confirm(reason: "This is \"\(does)\" in \(snapshot?.appName ?? "this app").", riskLevel: .high)
            }
            if keys.isSuperset(of: ["cmd", "w"]) || keys == ["opt", "f4"] {
                return .confirm(reason: "This closes a window or tab.", riskLevel: .medium)
            }
            if keys.contains("return"), !keys.isDisjoint(with: ["cmd", "ctrl"]) {
                return .confirm(reason: "This may send a message or a form.", riskLevel: .medium)
            }
            // The space bar presses the button that has the keyboard.
            if keys.subtracting(["fn", "shift"]) == ["space"] {
                let focused = snapshot?.elements.first { $0.isFocused && ["AXButton", "AXLink", "AXCheckBox", "AXMenuItem"].contains($0.role) }
                if let focused, let hit = Self.matchedRiskyWord(focused.label) {
                    return .confirm(reason: "This presses \"\(focused.label)\" (\(hit.category)).", riskLevel: .high)
                }
                if focused?.label.isEmpty ?? tabbed, Self.isSensitiveSurface(snapshot) {
                    return .confirm(reason: "The space bar may press a button in \(snapshot?.appName ?? "this app").", riskLevel: .medium)
                }
            }
            if keys.subtracting(["fn", "shift"]) == ["backspace"], !inField, Self.isOne(of: Self.listApps, snapshot),
               !(snapshot?.elements.contains { $0.isFocused && Self.textRoles.contains($0.role) } ?? false) {
                return .confirm(reason: "This may delete what is selected in \(snapshot?.appName ?? "this app").", riskLevel: .high)
            }
            let isReturn = Self.isReturn(keys) && !(keys.contains("shift") && Self.isOne(of: Self.chatApps, snapshot))
            if isReturn && Self.shouldGateReturn(snapshot: snapshot) {
                let app = snapshot?.appName ?? "this app"
                return confirmOrAllow(
                    category: "bare_return",
                    reason: "Pressing \(chord) in \(app) may send a message or submit a form.",
                    riskLevel: .medium,
                    command: command,
                    snapshot: snapshot,
                    allowSessionRemember: !webTainted
                )
            }
            if webTainted {
                if norm == "cmd+space" || norm == "command+space" {
                    return confirmOrAllow(
                        category: "web_tainted_spotlight",
                        reason: "Launching Spotlight (\(chord)) during a web-tainted session requires confirmation.",
                        riskLevel: .high,
                        command: command,
                        snapshot: snapshot,
                        allowSessionRemember: false
                    )
                }
                if let snap = snapshot, Self.isTerminalOrScriptingApp(snap.appName),
                   (norm == "cmd+v" || norm == "command+v" || isReturn) {
                    return confirmOrAllow(
                        category: "web_tainted_terminal_key",
                        reason: "Pasting or executing inside \(snap.appName) during a web-tainted session requires confirmation.",
                        riskLevel: .high,
                        command: command,
                        snapshot: snapshot,
                        allowSessionRemember: false
                    )
                }
            }
        }

        // Review mode asks before every OS input (honoring exact-repeat session allowlist).
        if mode == .review {
            return confirmOrAllow(
                category: "review",
                reason: "Review mode: allow `\(command.dslLine)`?",
                riskLevel: .low,
                command: command,
                snapshot: snapshot,
                allowSessionRemember: !webTainted
            )
        }

        // Assist mode auto-runs scroll, open, focus, tile, move; confirms clicks/typing/press/drag.
        if mode == .assist {
            switch command {
            case .scroll, .openApp, .openURL, .focusApp, .tile, .move, .raycast:
                return .allow
            default:
                return confirmOrAllow(
                    category: "assist",
                    reason: "Assist mode: confirm `\(command.dslLine)`?",
                    riskLevel: .low,
                    command: command,
                    snapshot: snapshot,
                    allowSessionRemember: !webTainted
                )
            }
        }

        return .allow
    }

    private func evaluateAppLaunch(
        _ rawTarget: String,
        command: ActionCommand,
        snapshot: ScreenSnapshot?,
        excludedBundleIDs: [String]
    ) -> SafetyDecision {
        guard Self.isValidAppTarget(rawTarget) else {
            return .deny(reason: "Blocked unsafe app path or flag (\(rawTarget.prefix(60))).")
        }
        let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        let appBase = URL(fileURLWithPath: trimmed.lowercased()).deletingPathExtension().lastPathComponent
        if PrivacyPolicy.isSystemSecurityOrSelf(appName: trimmed, bundleID: trimmed)
            || PrivacyPolicy.isSystemSecurityOrSelf(appName: appBase, bundleID: appBase) {
            return .deny(reason: "Blocked launching protected system or Pip app (\(trimmed)).")
        }
        if PrivacyPolicy.isPrivacyProtected(appName: trimmed, bundleID: trimmed, excludedBundleIDs: excludedBundleIDs)
            || PrivacyPolicy.isPrivacyProtected(appName: appBase, bundleID: appBase, excludedBundleIDs: excludedBundleIDs) {
            return .deny(reason: "Blocked launching Privacy Shield protected app (\(trimmed)).")
        }
        if webTainted && (Self.isTerminalOrScriptingApp(trimmed) || Self.isTerminalOrScriptingApp(appBase)) {
            return confirmOrAllow(
                category: "web_tainted_terminal_launch",
                reason: "Opening Terminal/scripting app (\(trimmed)) during a web-tainted session requires confirmation.",
                riskLevel: .high,
                command: command,
                snapshot: snapshot,
                allowSessionRemember: false
            )
        }
        return .allow
    }

    private static func smallestElement(atX x: Double, y: Double, in snapshot: ScreenSnapshot?) -> ScreenElement? {
        guard let elements = snapshot?.elements else { return nil }
        return elements
            .filter { $0.frame.contains(x: x, y: y) && !$0.frame.isEmpty }
            .min { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) }
    }

    private static func isSensitiveSurface(_ snapshot: ScreenSnapshot?) -> Bool {
        guard let snapshot else { return true }
        let haystack = "\(snapshot.appName) \(snapshot.bundleIdentifier ?? "")".lowercased()
        if haystack.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        return sensitiveAppKeywords.contains { haystack.contains($0) }
    }

    private static func isSafeReturnApp(_ snapshot: ScreenSnapshot?) -> Bool {
        guard let snapshot else { return false }
        let haystack = "\(snapshot.appName) \(snapshot.bundleIdentifier ?? "")".lowercased()
        return safeReturnAppKeywords.contains { haystack.contains($0) }
    }

    private static func shouldGateReturn(snapshot: ScreenSnapshot?) -> Bool {
        guard let snapshot else { return true }
        if isTerminalOrScriptingApp(snapshot.appName) { return true }  // Return runs the command
        if isSafeReturnApp(snapshot) { return false }
        if let focused = snapshot.elements.first(where: \.isFocused) {
            let role = focused.role.lowercased()
            let label = fold(focused.label)
            if role.contains("search") || label.contains("search") || label.contains("query") || label.contains("find") || label.contains("address") {
                return false
            }
        }
        return isSensitiveSurface(snapshot)
    }
}

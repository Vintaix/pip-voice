import AppKit
import GlideCore
import SwiftUI

/// Pip sits above the Dock. While he talks Pip opens up, and the dots it is made of become a graph of his voice,
/// or of its own when it answers.
@MainActor
final class DictationBlob {
    private let model = BlobModel()
    private var panel: NSPanel?
    private var later: Task<Void, Never>?
    private var screens: NSObjectProtocol?
    private var awake = false

    /// Pip takes its place above the Dock, in the shape of its mode.
    func appear(_ pip: PipDots) {
        model.pip = pip
        awake = true
        show(.pip)
        rest()
        openEyes()
        guard screens == nil else { return }
        screens = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
    }

    func leave() {
        awake = false
        later?.cancel()
        closeEyes()
        panel?.orderOut(nil)
    }

    // MARK: - Eyes

    private var mouse: Any?
    private var blinking: Task<Void, Never>?
    private var staring: Task<Void, Never>?

    /// Pip follows the cursor and blinks. In between it stands still, so it costs nothing.
    private func openEyes() {
        guard mouse == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        mouse = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        blinking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double.random(in: 2.4...6.5)))
                guard !Task.isCancelled, let self else { return }
                if self.model.dots.asleep { continue }
                // Nobody at the Mac: Pip takes a nap too.
                if self.model.phase == .pip, CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 240 {
                    self.sleep()
                    continue
                }
                for _ in 0..<(Int.random(in: 0..<6) == 0 ? 2 : 1) {
                    self.model.dots.blink()
                    self.move(for: 0.3)
                    try? await Task.sleep(for: .milliseconds(260))
                }
            }
        }
        look()
    }

    private func closeEyes() {
        if let mouse { NSEvent.removeMonitor(mouse) }
        mouse = nil
        blinking?.cancel()
        staring?.cancel()
    }

    private func look() {
        guard let panel, model.phase == .pip || model.phase == .perked else { return }
        let at = NSEvent.mouseLocation
        if model.dots.asleep {
            guard hypot(at.x - slept.x, at.y - slept.y) > 60 else { return }
            model.dots.asleep = false
            model.dots.blink()
        }
        if model.dots.stir(to: at) { move(for: 2.6) }
        model.dots.look(x: at.x - panel.frame.midX, y: at.y - (panel.frame.minY + 19))
        move(for: 0.5)
    }

    /// Draws for a moment, then rests again.
    private func move(for time: Double) {
        guard model.phase == .pip, panel?.occlusionState.contains(.visible) == true else { return }
        if model.resting { model.resting = false }
        staring?.cancel()
        staring = Task {
            try? await Task.sleep(for: .seconds(time))
            if !Task.isCancelled, model.phase == .pip { model.resting = true }
        }
    }

    // MARK: - Tricks

    var isShowing: Bool { if case .show = model.phase { true } else { false } }
    /// Called when a film is over, so Pip can go back to what it was doing.
    var onShowEnd: (() -> Void)?

    /// A film on the dots. His voice, a question and Esc go before it; talking and working do not.
    func play(_ film: PipShow, for time: Double? = nil) {
        guard awake else { return }
        model.dots.quiet()
        model.showBegan = Date()
        show(.show(film))
        later = Task {
            try? await Task.sleep(for: .seconds(time ?? film.length))
            guard !Task.isCancelled else { return }
            endShow()
        }
    }

    /// Open for something: no room for a trick of the small Pip.
    var isBusy: Bool { model.phase != .pip }

    func endShow() {
        guard isShowing else { return }
        close()
        onShowEnd?()
    }

    /// Once around, eyes and all.
    func roll() {
        guard model.phase == .pip else { return }
        model.dots.roll()
        move(for: 1.3)
    }

    var rainbow: Bool {
        get { model.rainbow }
        set {
            model.rainbow = newValue
            UserDefaults.standard.set(newValue, forKey: "pipRainbow")
            move(for: 0.2)
        }
    }

    /// Eyes shut until he moves the mouse again.
    func sleep() {
        slept = NSEvent.mouseLocation
        model.dots.asleep = true
        move(for: 0.6)
    }
    private var slept = NSPoint.zero

    /// The key is down, but the microphone gives nothing yet.
    func perk() { if !isShowing { show(.perked) } }

    /// He is heard: Pip opens.
    func listen() {
        guard model.phase != .listening else { return }
        model.dots.quiet()
        show(.listening)
    }

    func work() { if model.phase != .working, !isShowing { show(.working) } }

    /// Pip answers: the graph follows its own voice.
    func speak() {
        guard model.phase != .speaking, !isShowing else { return }
        model.dots.quiet()
        show(.speaking)
    }

    /// Needs his yes. The buttons are the only part of Pip that takes clicks.
    func ask(_ text: String, answer: @escaping (Bool) -> Void) {
        guard model.phase != .ask(text) else { return }
        model.answer = answer
        show(.ask(text))
    }

    func note(_ text: String) {
        show(.note(text))
        let time = min(12, 2.5 + Double(text.count) * 0.05)
        later = Task {
            try? await Task.sleep(for: .seconds(time))
            if !Task.isCancelled { close() }
        }
    }

    var showsNote: Bool { if case .note = model.phase { true } else { false } }

    /// The text is typed. A note stays up for its own time.
    func done() {
        if model.phase == .working { close() }
    }

    func close() {
        guard awake else { return leave() }
        guard model.phase != .pip else { return }
        show(.pip)
        rest()
    }

    func heard(_ levels: [Float], own: Bool = false) { model.dots.add(levels, own: own) }

    /// Stops drawing once Pip has closed: standing still costs nothing.
    private func rest() {
        look()
        staring?.cancel()
        later = Task {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { model.resting = true }
        }
    }

    private func show(_ phase: BlobModel.Phase) {
        later?.cancel()
        if panel == nil { makePanel() }
        if model.phase == .pip || panel?.isVisible != true { place() }
        panel?.orderFrontRegardless()
        if case .ask = phase { panel?.ignoresMouseEvents = false } else { panel?.ignoresMouseEvents = true }
        model.resting = false
        model.phase = phase
    }

    /// On the screen with the Dock or, when he dictates, the one he works on. `visibleFrame` ends where the Dock begins.
    private func place() {
        guard let panel, let area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.minY))
    }

    private func makePanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 120), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.sharingType = ProcessInfo.processInfo.environment["GLIDE_CAPTURE_OVERLAY"] == "1" ? .readOnly : .none
        panel.contentView = FirstClickView(rootView: BlobView(model: model))
        self.panel = panel
    }
}

/// Takes a click although another app is in front.
private final class FirstClickView: NSHostingView<BlobView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
@Observable
final class BlobModel {
    enum Phase: Equatable { case pip, perked, listening, working, speaking, show(PipShow), note(String), ask(String) }
    var phase = Phase.pip
    var resting = false
    var pip = PipDots.reading
    /// After the secret code: every column its own colour.
    var rainbow = UserDefaults.standard.bool(forKey: "pipRainbow")
    @ObservationIgnored var showBegan = Date()
    @ObservationIgnored let dots = DotMotion()
    @ObservationIgnored var answer: ((Bool) -> Void)?
}

/// Pip as the dots it is made of. A digit is the size of a dot, from the pictures in the `Pip` folder.
struct PipDots: Equatable {
    struct Dot: Equatable { var x: CGFloat, y: CGFloat, size: CGFloat }
    let dots: [Dot]
    /// The middles of the two eyes: holes in the face, two dots high.
    let eyes: [CGPoint]
    let color: Color

    private init(_ rows: [String], _ color: Color) {
        var all: [Dot] = [], holes: [CGPoint] = []
        for (y, row) in rows.enumerated() {
            let marks = Array(row)
            for (x, mark) in marks.enumerated() {
                let inFace = mark == "." && marks[..<x].contains { $0 != "." } && marks[x...].contains { $0 != "." }
                if inFace { holes.append(CGPoint(x: CGFloat(x) - CGFloat(row.count - 1) / 2, y: CGFloat(y) - CGFloat(rows.count - 1) / 2)) }
                guard let size = inFace ? 9 : mark.wholeNumberValue else { continue }
                all.append(Dot(x: CGFloat(x) - CGFloat(row.count - 1) / 2, y: CGFloat(y) - CGFloat(rows.count - 1) / 2, size: CGFloat(size) / 10))
            }
        }
        // Column by column, like the graph, so no two dots cross on their way.
        func middle(_ side: [CGPoint]) -> CGPoint? {
            guard !side.isEmpty else { return nil }
            let count = CGFloat(side.count)
            return CGPoint(x: side.reduce(0) { $0 + $1.x } / count, y: side.reduce(0) { $0 + $1.y } / count)
        }
        eyes = [middle(holes.filter { $0.x < 0 }), middle(holes.filter { $0.x > 0 })].compactMap { $0 }
        dots = all.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        self.color = color
    }

    static let rested = PipDots([
        "....334433....", "...35677653...", "..4689999864..", ".368999999863.", ".479.9999.974.", "3589.9999.9853", "36999999999963",
        "36999999999963", "35899999999853", ".579999999975.", ".368999999863.", "..4567777654..", "...33444433...",
    ], Color(red: 0.40, green: 0.92, blue: 0.57))
    static let reading = PipDots([
        "....344443....", "..3467887643..", ".357999999753.", ".589.9999.985.", "3699.9999.9963", "47999999999974", "47999999999974",
        "36999999999963", "35799999999753", ".356788887653.", "...34444443...",
    ], Color(red: 0.97, green: 0.95, blue: 0.92))
}

/// Where every dot is at this moment, between Pip and the graph.
@MainActor
final class DotMotion {
    static let columns = 21, rows = 7
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var scale = VoiceScale(), ownScale = VoiceScale()
    private var waiting: [Float] = []
    private var past = [Float](repeating: 0, count: columns / 2 + 1)
    private var shown = [Float](repeating: 0, count: columns / 2 + 1)
    private var lastStep = 0.0, lastFrame = 0.0
    private(set) var open = 0.0, lift = 0.0
    private var speed = 0.0
    private var gaze = CGPoint.zero, wanted = CGPoint.zero
    private var shut: Double?  // when the blink began
    private var lid = 0.0      // 0 open, 1 shut
    var asleep = false
    private var rolled: Double?, dizzy: Double?
    private var last = CGPoint.zero, heading: Double?, turns: [(at: Double, angle: Double)] = []

    func roll() { rolled = Date.timeIntervalSinceReferenceDate }

    /// True when he has just made Pip dizzy: three quick rounds with the mouse.
    func stir(to at: CGPoint) -> Bool {
        let now = Date.timeIntervalSinceReferenceDate, dx = at.x - last.x, dy = at.y - last.y
        guard hypot(dx, dy) > 12 else { return false }
        defer { last = at }
        let way = atan2(dy, dx)
        if let heading { turns.append((now, atan2(sin(way - heading), cos(way - heading)))) }
        heading = way
        turns.removeAll { now - $0.at > 2 }
        guard abs(turns.reduce(0) { $0 + $1.angle }) > 6 * .pi, dizzy.map({ now - $0 > 6 }) ?? true else { return false }
        dizzy = now
        turns = []
        return true
    }

    /// Where the cursor is, seen from Pip, in points; up is positive.
    func look(x: CGFloat, y: CGFloat) {
        let far = max(1, hypot(x, y)), reach = far / (far + 160)  // close by it hardly has to turn its eyes
        // Whole dots, or the eyes turn into a blur; and never past the edge of the face.
        wanted = CGPoint(x: (x / far * reach * 1.45).rounded(), y: (-y / far * reach * 1.45).rounded())
    }

    func blink() { shut = Date.timeIntervalSinceReferenceDate }

    private func moveEyes(_ now: Double, _ passed: Double) {
        if let begin = dizzy, now - begin < 2.4 {
            let t = now - begin
            gaze = CGPoint(x: (cos(t * 11) * 1.5).rounded(), y: (sin(t * 11) * 1.5).rounded())
            lid = 0
            return
        }
        let part = CGFloat(1 - exp(-passed * 15))
        gaze.x += (wanted.x - gaze.x) * part
        gaze.y += (wanted.y - gaze.y) * part
        if hypot(wanted.x - gaze.x, wanted.y - gaze.y) < 0.04 { gaze = wanted }
        if asleep { return lid = min(1, lid + passed * 5) }
        guard let begin = shut else { return lid = max(0, lid - passed * 9) }
        let t = now - begin  // shut in 70 ms, open again in 110
        lid = t < 0.07 ? max(0, t / 0.07) : max(0, 1 - (t - 0.1) / 0.11)
        if t < 0.1, t >= 0.07 { lid = 1 }
        if t > 0.22 { (shut, lid) = (nil, 0) }
    }

    /// How much of a dot is eye: 1 is a hole.
    private func hole(_ dot: PipDots.Dot, in pip: PipDots) -> CGFloat {
        let half = CGFloat(1 - lid)
        var most: CGFloat = 0
        for eye in pip.eyes {
            let across: CGFloat = min(1, max(0, 1 - abs(dot.x - eye.x - gaze.x)))
            let along: CGFloat = min(1, max(0, half + 0.5 - abs(dot.y - eye.y - gaze.y)))
            most = max(most, across * along * min(1, half * 3))
        }
        return most
    }

    func quiet() {
        waiting = []
        past = past.map { _ in 0 }
    }

    func add(_ levels: [Float], own: Bool) {
        waiting += levels.compactMap { own ? ownScale.add($0) : scale.add($0) }
        // Sound arrives in lumps. Never run more than a fifth of a second behind his voice.
        if waiting.count > 5 { waiting.removeFirst(waiting.count - 5) }
    }

    func step(to now: Double, phase: BlobModel.Phase, resting: Bool) {
        let wide = phase != .pip && phase != .perked
        guard !resting, !reduceMotion else {
            (open, speed, lift) = (wide ? 1 : 0, 0, phase == .perked ? 1 : 0)
            if resting, !reduceMotion { lid = asleep ? 1 : 0 }
            follow(now, 0.03)
            return
        }
        let passed = min(0.05, max(0, now - lastFrame))
        moveEyes(now, passed)
        for _ in 0..<4 {  // a spring that lands with a hint of overshoot
            let dt = passed / 4
            speed += ((wide ? 1 : 0) - open) * 330 * dt - speed * 29 * dt
            open += speed * dt
        }
        lift += ((phase == .perked ? 1 : 0) - lift) * (1 - exp(-passed * 22))
        follow(now, passed)
    }

    private func follow(_ now: Double, _ passed: Double) {
        lastFrame = now
        if now - lastStep > 1 { lastStep = now }
        while now - lastStep >= 0.04 {
            lastStep += 0.04
            past.insert(waiting.isEmpty ? past[0] * 0.8 : waiting.removeFirst(), at: 0)
            past.removeLast()
        }
        for i in shown.indices {  // up quickly, down gently
            shown[i] += (past[i] - shown[i]) * Float(1 - exp(-passed * (past[i] > shown[i] ? 24 : 11)))
        }
    }

    struct Placed { var x: CGFloat, y: CGFloat, radius: CGFloat, strength: Double, color: Color? }

    func dots(of pip: PipDots, at now: Double, working: Bool, film: ((Int, Int) -> PipShow.Lamp)? = nil) -> [Placed] {
        var turn = 0.0
        if let begin = rolled {
            let t = min(1, (now - begin) / 0.9)
            turn = (t < 0.5 ? 4 * t * t * t : 1 - pow(2 - 2 * t, 3) / 2) * 2 * .pi
            if t >= 1 { (rolled, turn) = (nil, 0) }
        }
        let (c, s) = (CGFloat(cos(turn)), CGFloat(sin(turn)))
        let small: CGFloat = 1.75 * (1 + 0.14 * lift), wide: CGFloat = 5.4, tall: CGFloat = 4.4
        let middle = Self.columns / 2, count = Self.columns * Self.rows
        return (0..<count).map { i in
            let from = pip.dots[i * pip.dots.count / count]
            let column = i / Self.rows - middle, row = i % Self.rows - Self.rows / 2
            let height = working
                ? CGFloat(0.26 + 0.2 * sin(now * 7 - Double(column) * 0.55))
                : CGFloat(shown[abs(column)]) * (1 - 0.35 * CGFloat(abs(column)) / CGFloat(middle))
            let lamp = film?(column + middle, row + Self.rows / 2)
            let lit = lamp.map { CGFloat(min(1, max(0, $0.lit))) } ?? min(1, max(0, height * 4.2 - CGFloat(abs(row)) + 0.35))
            // The middle leads and the sides follow.
            let own = min(1, max(0, open * 1.3 - 0.3 * Double(abs(column)) / Double(middle)))
            let t = CGFloat(own * own * (3 - 2 * own))
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
            let faint: CGFloat = film == nil ? 0.32 : 0.14
            return Placed(x: mix((from.x * c - from.y * s) * small, CGFloat(column) * wide), y: mix((from.x * s + from.y * c) * small, CGFloat(row) * tall),
                          radius: mix(from.size * small * 0.5 * (1 - hole(from, in: pip)), 0.65 + 1.3 * lit), strength: Double(mix(1, faint + (1 - faint) * lit)),
                          color: t > 0.5 && lit > 0.02 ? lamp?.color : nil)
        }
    }
}

struct BlobView: View {
    var model: BlobModel

    var body: some View {
        TimelineView(.animation(minimumInterval: model.phase == .pip ? 1.0 / 40 : nil, paused: model.resting)) { time in
            let now = time.date.timeIntervalSinceReferenceDate
            let _ = model.dots.step(to: now, phase: model.phase, resting: model.resting)
            let open = CGFloat(model.dots.open), lift = CGFloat(model.dots.lift)
            VStack {
                Spacer(minLength: 0)
                Group {
                    switch model.phase {
                    case .note(let text): words(text).padding(.horizontal, 18)
                    case .ask(let text): question(text)
                    default: dots(now).frame(width: 34 + 104 * open + 4 * lift, height: 30 + 12 * open + 4 * lift)
                    }
                }
                .background(.black, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1))
                .shadow(color: .black.opacity(0.26), radius: 3 + 5 * open, y: 1 + 2 * open)
                .padding(.bottom, 4 + 8 * open)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 12)
            .frame(maxWidth: 400)
            .fixedSize(horizontal: text.count < 55, vertical: false)
    }

    private func question(_ text: String) -> some View {
        HStack(spacing: 8) {
            words(text).padding(.leading, 18).padding(.trailing, 4)
            choice("No", "xmark", .white.opacity(0.16), .white, yes: false)
            choice("Yes", "checkmark", model.pip.color, .black, yes: true)
        }
        .padding(.trailing, 7)
        .frame(maxWidth: 460)
        .fixedSize(horizontal: text.count < 40, vertical: false)
        .id(text)
    }

    private func choice(_ name: String, _ symbol: String, _ fill: Color, _ ink: Color, yes: Bool) -> some View {
        Button { model.answer?(yes) } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(ink)
                .frame(width: 30, height: 30)
                .background(fill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    private func dots(_ now: Double) -> some View {
        var film: ((Int, Int) -> PipShow.Lamp)?
        if case .show(let show) = model.phase {
            let date = Date(timeIntervalSinceReferenceDate: now), t = now - model.showBegan.timeIntervalSinceReferenceDate
            film = { show.lamp($0, $1, at: t, now: date) }
        }
        let placed = model.dots.dots(of: model.pip, at: now, working: model.phase == .working, film: film)
        let rainbow = model.rainbow
        return Canvas { canvas, size in
            for dot in placed {
                let box = CGRect(x: size.width / 2 + dot.x - dot.radius, y: size.height / 2 + dot.y - dot.radius, width: dot.radius * 2, height: dot.radius * 2)
                canvas.fill(Path(ellipseIn: box), with: .color((dot.color ?? (rainbow ? PipShow.rainbow(dot.x / size.width) : model.pip.color)).opacity(dot.strength)))
            }
        }
        .accessibilityHidden(true)
    }
}

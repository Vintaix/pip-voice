import SwiftUI

/// Little films on Pip's own dots: 21 wide, 7 high.
enum PipShow: Equatable {
    /// Counts down to `end`, or shows a fixed text.
    case countdown(end: Date), text(String), ticker(String)
    case dice(Int), coin(heads: Bool), heart, selfDestruct, eye, life(PipLife), matrix, reactor, dance, fireworks, newYear(Date)

    struct Lamp { var lit = 0.0, color: Color? }

    /// How long it lasts when nobody says otherwise.
    var length: Double {
        switch self {
        case .countdown, .text: 4
        case .ticker(let text): Double(Self.width(text) + 23) / 14
        case .dice, .coin: 4.5
        case .heart: 3.2
        case .selfDestruct: 10
        case .eye: 7
        case .life: 16
        case .matrix: 9
        case .reactor: 6
        case .dance: 14
        case .fireworks: 9
        case .newYear: 24
        }
    }

    func lamp(_ x: Int, _ y: Int, at t: Double, now: Date) -> Lamp {
        let cx = Double(x) - 10, cy = Double(y) - 3
        switch self {
        case .countdown(let end):
            let left = max(0, end.timeIntervalSince(now)).rounded(.up)
            let text = left >= 3600 ? String(format: "%d:%02d", Int(left) / 3600, Int(left) / 60 % 60) : left > 10 ? String(format: "%d:%02d", Int(left) / 60, Int(left) % 60) : String(Int(left))
            return Lamp(lit: Self.ink(text, x, y), color: left <= 10 ? .orange : nil)
        case .text(let text):
            return Lamp(lit: Self.ink(text, x, y))
        case .ticker(let text):
            return Lamp(lit: Self.ink(text, x, y, start: 21 - Int(t * 14)))
        case .dice(let face):
            let shown = t < 1.3 ? Int(Self.chance(Int(t * 11), 3) * 6) + 1 : face
            let edge = abs(cx) <= 4 && abs(cx) >= 4 || (abs(cx) <= 4 && abs(cy) == 3)
            let spots: [(Double, Double)] = switch shown {
            case 1: [(0, 0)]
            case 2: [(-2, -1.0), (2, 1)]
            case 3: [(-2, -1), (0, 0), (2, 1)]
            case 4: [(-2, -1), (2, -1), (-2, 1), (2, 1)]
            case 5: [(-2, -1), (2, -1), (0, 0), (-2, 1), (2, 1)]
            default: [(-2, -1), (0, -1), (2, -1), (-2, 1), (0, 1), (2, 1)]
            }
            return Lamp(lit: spots.contains { $0 == (cx, cy) } ? 1 : edge ? 0.35 : 0)
        case .coin(let heads):
            if t < 1.6 {  // turning, ever slower
                let wide = abs(cos(t * (14 - t * 5))) * 3.4 + 0.3
                return Lamp(lit: min(1, max(0, 1.3 - hypot(cx / wide, cy / 3.4) * 0.9)) > 0.42 ? 1 : 0, color: .yellow)
            }
            return Lamp(lit: Self.ink(heads ? "HEADS" : "TAILS", x, y), color: .yellow)
        case .heart:
            let beat = 1 + 0.16 * pow(abs(sin(t * 4.2)), 6), hx = cx / (3.5 * beat), hy = -(cy + 0.2) / (3.1 * beat)
            let inside = pow(hx * hx + hy * hy - 0.55, 3) - hx * hx * hy * hy * hy * 1.3
            return Lamp(lit: inside < 0 ? 1 : 0, color: Color(red: 1, green: 0.27, blue: 0.38))
        case .selfDestruct:
            if t < 5 {
                let left = 5 - t, bar = abs(cx) <= left * 2 && y == 6
                return Lamp(lit: bar ? 0.7 : Self.ink(String(Int(left.rounded(.up))), x, y, top: 0), color: Int(t * 4) % 2 == 0 || left > 2 ? .red : .orange)
            }
            if t < 5.18 { return Lamp(lit: 1, color: .white) }
            if t < 6.6 {
                let age = t - 5.18, ring = abs(hypot(cx, cy * 1.6) - age * 13)
                let spark = Self.chance(x * 7 + y, Int(t * 18)) > 0.55 + age * 0.3 ? 0.9 - age * 0.6 : 0
                return Lamp(lit: max(1 - ring / 2.2, spark, 0), color: ring < 1.5 ? .yellow : .orange)
            }
            if t < 7.4 { return Lamp() }
            return Lamp(lit: Self.ink("JK :)", x, y))
        case .eye:
            let far = hypot(cx, cy), breath = 0.8 + 0.2 * sin(t * 2.2)
            return Lamp(lit: far < 0.6 ? 1 : max(0, (1 - far / 4.2)) * breath, color: far < 0.6 ? .yellow : .red)
        case .life(let life):
            return Lamp(lit: life.lit(x, y, at: t))
        case .matrix:
            let speed = 5 + 7 * Self.chance(x, 1), long = 14.0
            let head = (t * speed + Self.chance(x, 2) * long).truncatingRemainder(dividingBy: long) - 1, behind = head - Double(y)
            let lit = behind < 0 ? 0 : max(0, 1 - behind / 5) * (0.7 + 0.3 * Self.chance(x * 9 + y, Int(t * 9)))
            return Lamp(lit: lit, color: behind >= 0 && behind < 1 ? .white : Color(red: 0.2, green: 1, blue: 0.4))
        case .reactor:
            let far = hypot(cx, cy), start = min(1, t / 1.4)
            let ring = max(0, 1 - abs(far - 3) / 0.9) * (0.65 + 0.35 * sin(atan2(cy, cx) * 3 + t * 6)), core = max(0, 1 - far / 1.7)
            let wave = t > 1.4 ? max(0, 1 - abs(far - (t - 1.4) * 16) / 2) : 0
            return Lamp(lit: min(1, (ring + core) * start + wave), color: Color(red: 0.55, green: 0.9, blue: 1))
        case .dance:
            let beat = pow(1 - (t * 2.1).truncatingRemainder(dividingBy: 1), 1.6)
            let high = 1.2 + 5.8 * beat * (0.35 + 0.65 * Self.chance(abs(x - 10), Int(t * 2.1))) + 0.8 * sin(t * 5 + Double(x))
            return Lamp(lit: Double(6 - y) < high ? 1 : 0, color: Self.rainbow(Double(x) / 21 + t * 0.25))
        case .fireworks:
            return Self.rocket(x, y, t)
        case .newYear(let midnight):
            let left = midnight.timeIntervalSince(now)
            if left > 0 { return Lamp(lit: Self.ink(String(Int(left.rounded(.up))), x, y), color: .yellow) }
            let after = -left, year = String(Calendar.current.component(.year, from: midnight.addingTimeInterval(60)))
            let text = Self.ink(year, x, y), sky = Self.rocket(x, y, after)
            return after < 3 || after.truncatingRemainder(dividingBy: 5) > 3 ? sky : Lamp(lit: max(text, sky.lit * 0.25), color: text > 0 ? .yellow : sky.color)
        }
    }

    /// One burst after another, each in its own place and colour.
    private static func rocket(_ x: Int, _ y: Int, _ t: Double) -> Lamp {
        var best = Lamp()
        for lane in 0..<3 {
            let own = t + Double(lane) * 0.43, turn = Int(own / 1.3), age = own - Double(turn) * 1.3
            let sx = 3 + chance(turn * 3 + lane, 5) * 15, sy = 1.5 + chance(turn * 3 + lane, 6) * 2
            let lit: Double
            if age < 0.4 {
                lit = Int(sx.rounded()) == x && abs(Double(y) - (6 - (6 - sy) * age / 0.4)) < 0.8 ? 0.8 : 0
            } else {
                let far = hypot(Double(x) - sx, (Double(y) - sy) * 1.1), spread = (age - 0.4) * 6.5
                lit = min(1, max(0, 1.5 - abs(far - spread) / 0.9)) * min(1, max(0, 1.7 - (age - 0.4) / 0.55))
            }
            if lit > best.lit { best = Lamp(lit: lit, color: rainbow(chance(turn * 3 + lane, 7))) }
        }
        return best
    }

    static func rainbow(_ at: Double) -> Color { Color(hue: at - at.rounded(.down), saturation: 0.72, brightness: 1) }

    /// The same number for the same two numbers, between 0 and 1.
    static func chance(_ a: Int, _ b: Int) -> Double {
        var h = UInt64(bitPattern: Int64(a &* 73_856_093 ^ b &* 19_349_663)) &* 0x9E37_79B9_7F4A_7C15
        h ^= h >> 31
        h = h &* 0xBF58_476D_1CE4_E5B9
        return Double((h ^ h >> 29) % 10_000) / 10_000
    }

    // MARK: Letters of 3 by 5 dots

    private static let letters: [Character: [String]] = [
        "0": ["###", "#.#", "#.#", "#.#", "###"], "1": [".#.", "##.", ".#.", ".#.", "###"], "2": ["###", "..#", "###", "#..", "###"],
        "3": ["###", "..#", ".##", "..#", "###"], "4": ["#.#", "#.#", "###", "..#", "..#"], "5": ["###", "#..", "###", "..#", "###"],
        "6": ["###", "#..", "###", "#.#", "###"], "7": ["###", "..#", "..#", ".#.", ".#."], "8": ["###", "#.#", "###", "#.#", "###"],
        "9": ["###", "#.#", "###", "..#", "###"], ":": [".", "#", ".", "#", "."], " ": ["..", "..", "..", "..", ".."],
        ")": ["#.", ".#", ".#", ".#", "#."], "-": ["...", "...", "###", "...", "..."], "'": ["#", "#", ".", ".", "."], ".": [".", ".", ".", ".", "#"], "!": ["#", "#", "#", ".", "#"],
        "A": [".#.", "#.#", "###", "#.#", "#.#"], "B": ["##.", "#.#", "##.", "#.#", "##."], "C": [".##", "#..", "#..", "#..", ".##"], "D": ["##.", "#.#", "#.#", "#.#", "##."],
        "E": ["###", "#..", "##.", "#..", "###"], "F": ["###", "#..", "##.", "#..", "#.."], "G": [".##", "#..", "#.#", "#.#", ".##"], "H": ["#.#", "#.#", "###", "#.#", "#.#"],
        "I": ["#", "#", "#", "#", "#"], "J": ["..#", "..#", "..#", "#.#", ".#."], "K": ["#.#", "#.#", "##.", "#.#", "#.#"], "L": ["#..", "#..", "#..", "#..", "###"],
        "M": ["#...#", "##.##", "#.#.#", "#...#", "#...#"], "N": ["#..#", "##.#", "#.##", "#..#", "#..#"], "O": [".#.", "#.#", "#.#", "#.#", ".#."], "P": ["##.", "#.#", "##.", "#..", "#.."],
        "Q": [".#.", "#.#", "#.#", ".#.", "..#"], "R": ["##.", "#.#", "##.", "#.#", "#.#"], "S": [".##", "#..", ".#.", "..#", "##."], "T": ["###", ".#.", ".#.", ".#.", ".#."],
        "U": ["#.#", "#.#", "#.#", "#.#", "###"], "V": ["#.#", "#.#", "#.#", "#.#", ".#."], "W": ["#...#", "#...#", "#.#.#", "##.##", "#...#"], "X": ["#.#", "#.#", ".#.", "#.#", "#.#"],
        "Y": ["#.#", "#.#", ".#.", ".#.", ".#."], "Z": ["###", "..#", ".#.", "#..", "###"],
    ]

    /// Capitals this alphabet has; the rest falls away.
    static func plain(_ text: String) -> String {
        String(text.folding(options: [.diacriticInsensitive], locale: nil).uppercased().filter { letters[$0] != nil })
    }

    static func width(_ text: String) -> Int { max(0, text.reduce(0) { $0 + (letters[$1]?[0].count ?? 0) + 1 } - 1) }

    /// In the middle, unless it starts somewhere else.
    private static func ink(_ text: String, _ x: Int, _ y: Int, start: Int? = nil, top: Int = 1) -> Double {
        guard y >= top, y < top + 5 else { return 0 }
        var at = start ?? (21 - width(text)) / 2
        for letter in text {
            guard let rows = letters[letter] else { continue }
            let wide = rows[0].count
            if x >= at, x < at + wide { return Array(rows[y - top])[x - at] == "#" ? 1 : 0 }
            at += wide + 1
        }
        return 0
    }
}

/// Conway's game of life, worked out beforehand. The edges are joined.
struct PipLife: Equatable {
    private let days: [[Bool]]

    init(seed: Int = .random(in: 0..<1_000_000)) {
        var now = (0..<147).map { PipShow.chance($0, seed) > 0.64 }
        var all = [now]
        for _ in 0..<110 {
            now = (0..<147).map { i in
                let x = i % 21, y = i / 21
                var near = 0
                for dy in -1...1 { for dx in -1...1 where (dx, dy) != (0, 0) { near += now[(y + dy + 7) % 7 * 21 + (x + dx + 21) % 21] ? 1 : 0 } }
                return near == 3 || (near == 2 && now[i])
            }
            all.append(now)
        }
        days = all
    }

    /// Fades between two generations.
    func lit(_ x: Int, _ y: Int, at t: Double) -> Double {
        let day = min(days.count - 2, max(0, Int(t * 6.5))), part = min(1, max(0, (t * 6.5 - Double(day)) * 2))
        let a = days[day][y * 21 + x] ? 1.0 : 0, b = days[day + 1][y * 21 + x] ? 1.0 : 0
        return a + (b - a) * part
    }
}

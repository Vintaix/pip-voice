import AppKit
import GlideCore

/// What Pip in the menu bar is set to.
enum PipMode: String, CaseIterable {
    case pip, dictation, off

    var title: String {
        switch self {
        case .pip: return "Pip mode"
        case .dictation: return "Dictation only"
        case .off: return "Off"
        }
    }

    var picture: String {
        switch self {
        case .pip: return "rested"
        case .dictation: return "reading"
        case .off: return "asleep"
        }
    }

    private static func read(_ key: String) -> PipMode { PipMode(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .pip }

    static var saved: PipMode {
        get { read("pipMode") }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "pipMode") }
    }

    /// The mode a click on a sleeping Pip goes back to.
    static var lastOn: PipMode {
        get { read("pipLastOn") }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "pipLastOn") }
    }

    /// A still picture that follows the light or dark menu bar.
    var image: NSImage {
        func load(_ name: String) -> NSImage? {
            Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Pip").flatMap(NSImage.init(contentsOf:))
        }
        let light = load(picture), dark = load(picture + "-dark")
        let image = NSImage(size: NSSize(width: 26, height: 21), flipped: false) { rect in
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            (isDark ? dark : light)?.draw(in: rect)
            return true
        }
        image.accessibilityDescription = "Pip: " + title
        return image
    }
}

import AppKit
import SwiftUI

/// Holds the welcome window. Closing it early is fine: the questions not answered yet come back the next time.
@MainActor
final class WelcomeWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private(set) var model: WelcomeModel?
    var onClose: (() -> Void)?

    var isOpen: Bool { window != nil }

    func show(_ model: WelcomeModel) {
        window?.delegate = nil
        window?.close()
        self.model = model
        model.onDone = { [weak self] in self?.window?.close() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 560), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Pip"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.delegate = self
        let view = NSHostingView(rootView: WelcomeView(model: model))
        view.safeAreaRegions = []  // or the title bar would be added to the height
        window.contentView = view
        window.setFrame(NSRect(x: 0, y: 0, width: 440, height: 560), display: false)
        window.center()
        self.window = window
        follow(window, model)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private var eyes: Task<Void, Never>?

    /// Pip looks at the cursor.
    private func follow(_ window: NSWindow, _ model: WelcomeModel) {
        eyes?.cancel()
        eyes = Task { [weak window] in
            while !Task.isCancelled, let window {
                let at = NSEvent.mouseLocation
                model.face.dots.look(x: at.x - window.frame.midX, y: at.y - (window.frame.maxY - 109))
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        eyes?.cancel()
        window?.contentView = nil
        window = nil
        model = nil
        onClose?()
    }
}

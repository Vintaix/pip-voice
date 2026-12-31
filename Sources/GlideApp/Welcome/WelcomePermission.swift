import AVFoundation
import AppKit
import GlideCore

enum WelcomePermission: String, CaseIterable, Identifiable {
    case microphone, accessibility, inputMonitoring, screenRecording

    var id: String { rawValue }

    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        case .screenRecording: "Screen Recording"
        }
    }

    var why: String {
        switch self {
        case .microphone: "To hear you"
        case .accessibility: "To click and type"
        case .inputMonitoring: "To feel the Fn key"
        case .screenRecording: "To see what you mean"
        }
    }

    var symbol: String {
        switch self {
        case .microphone: "mic.fill"
        case .accessibility: "cursorarrow.click"
        case .inputMonitoring: "keyboard.fill"
        case .screenRecording: "rectangle.dashed.badge.record"
        }
    }

    static func granted() -> Set<WelcomePermission> {
        let now = PermissionManager.check()
        return Set(allCases.filter {
            switch $0 {
            case .microphone: now.microphone
            case .accessibility: now.accessibility
            case .inputMonitoring: now.inputMonitoring
            case .screenRecording: now.screenRecording
            }
        })
    }

    /// macOS shows its question only once. After that, the page in System Settings is the way.
    func ask(again: Bool) async {
        if self == .microphone, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            return
        }
        switch self {
        case .microphone: break
        case .accessibility: _ = PermissionManager.check(promptAccessibility: true)
        case .inputMonitoring: PermissionManager.requestInputMonitoring()
        case .screenRecording: PermissionManager.requestScreenRecording()
        }
        guard again || self == .microphone, let link = PermissionManager.settingsURLs[rawValue], let url = URL(string: link) else { return }
        NSWorkspace.shared.open(url)
    }
}

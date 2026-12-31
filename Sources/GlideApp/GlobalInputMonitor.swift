import CoreGraphics
import Foundation
import GlideCore
import os

/// Passive `CGEventTap` for:
/// - `Esc Esc` (within 0.75s) -> instant emergency kill switch
/// - `Option + Esc` -> instant emergency kill switch
/// - Physical mouse movement (`>= 28 pt` while an agent task is actively executing) -> instant kill switch
/// - `Fn` (globe) held -> dictation into the focused app; tapped twice -> hands-free until the next press
/// - Right `⌘` held on its own -> dictation too
/// Never intercepts or logs typed characters.
public final class GlobalInputMonitor: @unchecked Sendable {
    public var onEmergencyStop: (@Sendable () -> Void)?
    public var onHoldStart: (@Sendable () -> Void)?
    /// Asked on every Fn press: false leaves the key to another dictation app.
    public var mayUseFn: (() -> Bool)?
    /// `cancelled`: another key was pressed, so it was an ordinary shortcut.
    public var onHoldStop: (@Sendable (_ cancelled: Bool) -> Void)?

    private struct MouseKillState: Sendable {
        var agentWorking = false
        var mouseKillEnabled = true
        var anchorPoint: CGPoint?
        var armedAt: CFAbsoluteTime = 0
    }

    private let mouseKillState = OSAllocatedUnfairLock(initialState: MouseKillState())
    private static let mouseKillDistanceThreshold: CGFloat = 28.0
    private static let mouseKillArmGraceSeconds: CFAbsoluteTime = 0.25

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var lastEscTime: TimeInterval = 0
    private static let rightCommand: Int64 = 54
    private static let holdDelay: TimeInterval = 0.25
    private var holdTimer: Timer?
    private var holding = false
    private static let fn: Int64 = 63
    private var fnKey = FnKey()
    public var isRunning: Bool { eventTap != nil }

    public init() {}

    /// Arms or disarms the physical mouse-move kill switch when an agent task starts/ends.
    public func setAgentWorking(_ working: Bool, mouseKillEnabled: Bool = true) {
        let currentPos = working ? CGEvent(source: nil)?.location : nil
        let now = CFAbsoluteTimeGetCurrent()
        mouseKillState.withLock { s in
            s.agentWorking = working
            s.mouseKillEnabled = mouseKillEnabled
            s.anchorPoint = currentPos
            s.armedAt = working ? now : 0
        }
    }

    public func start() {
        guard eventTap == nil, CGPreflightListenEventAccess() else { return }
        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.mouseMoved.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<GlobalInputMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.handle(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else { return }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    public func stop() {
        endHold(cancelled: true)
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private func handle(type: CGEventType, event: CGEvent) {
        // macOS switches a slow tap off; switch it on again or the keys stay dead.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return
        }

        // Ignore Pip's own synthetic mouse/keyboard events.
        if event.getIntegerValueField(.eventSourceUserData) == InputExecutor.syntheticEventTag {
            return
        }

        if type == .mouseMoved {
            let loc = event.location
            let now = CFAbsoluteTimeGetCurrent()
            let shouldKill: Bool = mouseKillState.withLock { s in
                guard s.agentWorking, s.mouseKillEnabled else { return false }
                if (now - s.armedAt) < Self.mouseKillArmGraceSeconds {
                    s.anchorPoint = loc
                    return false
                }
                guard let anchor = s.anchorPoint else {
                    s.anchorPoint = loc
                    return false
                }
                let dist = hypot(loc.x - anchor.x, loc.y - anchor.y)
                if dist >= Self.mouseKillDistanceThreshold {
                    s.agentWorking = false
                    s.anchorPoint = nil
                    return true
                }
                return false
            }
            if shouldKill {
                onEmergencyStop?()
            }
            return
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if type == .flagsChanged {
            if keyCode == Self.fn { return fnChanged(down: flags.contains(.maskSecondaryFn), flags: flags, at: Double(event.timestamp) / 1e9) }
            if fnKey.handsFree || fnKey.held { return }
            let others = flags.intersection([.maskControl, .maskAlternate, .maskShift])
            if keyCode == Self.rightCommand, flags.contains(.maskCommand), others.isEmpty {
                holdTimer?.invalidate()
                holdTimer = Timer.scheduledTimer(withTimeInterval: Self.holdDelay, repeats: false) { [weak self] _ in
                    self?.holding = true
                    self?.onHoldStart?()
                }
            } else {
                endHold(cancelled: keyCode != Self.rightCommand)
            }
            return
        }
        if type == .leftMouseDown {
            if !fnKey.held, !fnKey.handsFree { endHold(cancelled: true) }  // ⌘-click
            return
        }

        guard type == .keyDown, !isRepeat else { return }
        // Up up down down left right left right B A. Only how far he is gets kept, never the keys. A is another key on AZERTY.
        let wanted: [Set<Int64>] = [[126], [126], [125], [125], [123], [124], [123], [124], [11], [0, 12]]
        code = wanted[code].contains(keyCode) ? code + 1 : keyCode == 126 ? min(code, 2) == 2 ? 2 : 1 : 0
        if code == wanted.count {
            code = 0
            onSecretCode?()
        }
        // Hands-free he may use the keyboard; only Esc throws the dictation away.
        if !fnKey.handsFree || keyCode == 53 { endHold(cancelled: true) }

        // Option + Esc (53) -> instant emergency stop.
        if keyCode == 53 && flags.contains(.maskAlternate) && flags.intersection([.maskCommand, .maskControl]).isEmpty {
            lastEscTime = 0
            onEmergencyStop?()
            return
        }

        // Esc (53) twice within 0.75s -> instant emergency stop.
        if keyCode == 53 && flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty {
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastEscTime <= 0.75 {
                lastEscTime = 0
                onEmergencyStop?()
            } else {
                lastEscTime = now
            }
            return
        }

    }

    var onSecretCode: (() -> Void)?
    private var code = 0

    /// `now` is when the key moved, not when we got to it, so a busy moment does not turn a tap into a hold.
    private func fnChanged(down: Bool, flags: CGEventFlags, at now: TimeInterval) {
        let action: FnKey.Action
        if down {
            let alone = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
            guard fnKey.handsFree || (alone && mayUseFn?() ?? true) else { return }
            action = fnKey.down(at: now, busy: holding)
        } else {
            action = fnKey.up(at: now)
        }
        switch action {
        case .none: break
        case .start:
            holding = true
            onHoldStart?()
        case .finish: endHold(cancelled: false)
        case .cancel: endHold(cancelled: true)
        }
    }

    private func endHold(cancelled: Bool) {
        fnKey.reset()
        holdTimer?.invalidate()
        holdTimer = nil
        guard holding else { return }
        holding = false
        onHoldStop?(cancelled)
    }
}

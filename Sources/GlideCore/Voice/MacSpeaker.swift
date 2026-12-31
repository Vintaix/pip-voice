import CoreAudio
import Foundation
import os

/// Sound stays on the Mac's own speakers while the AirPods are only the microphone, for example during a demo.
///
/// macOS sends the sound to AirPods in his ears as soon as something starts to play. Putting it back is all an app can do.
public final class MacSpeaker: @unchecked Sendable {
    public static let shared = MacSpeaker()

    private static let key = "soundOnMac"
    private let hardware = CoreAudioBluetoothHardware.shared
    private let work = DispatchQueue(label: "dev.glide.macspeaker", qos: .userInitiated)
    private struct State { var awake = false, lent = false }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var watching: CoreAudioListenerToken?  // only touched on `work`

    /// His choice in the menu. It counts while Pip is on.
    public var chosen: Bool {
        get { UserDefaults.standard.bool(forKey: Self.key) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.key)
            work.async { self.keep() }
        }
    }

    public func wake(_ on: Bool) {
        state.withLock { $0.awake = on }
        work.async { [self] in
            if watching == nil {
                let address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                watching = hardware.addPropertyListener(objectID: AudioObjectID(kAudioObjectSystemObject), address: address, queue: work) { [weak self] in self?.keep() }
            }
            keep()
        }
    }

    /// The speakers to use, or nil when he did not choose them.
    var device: AudioObjectID? { chosen && state.withLock { $0.awake } ? builtIn : nil }

    /// While the AirPods are being brought over they have to be the speaker for a moment.
    func lend(_ on: Bool) {
        state.withLock { $0.lent = on }
        if !on { work.async { self.keep() } }
    }

    private var builtIn: AudioObjectID? {
        hardware.allDevices().first { hardware.transportType($0) == kAudioDeviceTransportTypeBuiltIn && hardware.streamCount($0, scope: kAudioObjectPropertyScopeOutput) > 0 }
    }

    /// What can play sound now, and which one does.
    public func outputs() -> (now: String?, all: [String]) {
        let ids = hardware.allDevices().filter { hardware.streamCount($0, scope: kAudioObjectPropertyScopeOutput) > 0 }
        return (hardware.deviceName(hardware.defaultOutputDeviceID()), ids.compactMap { hardware.deviceName($0) })
    }

    /// "the Mac mini", "my AirPods", "the monitor": sends the sound there.
    public func choose(_ said: String) -> (ok: Bool, message: String) {
        let ids = hardware.allDevices().filter { hardware.streamCount($0, scope: kAudioObjectPropertyScopeOutput) > 0 }
        let named = ids.map { (id: $0, name: hardware.deviceName($0) ?? "", builtIn: hardware.transportType($0) == kAudioDeviceTransportTypeBuiltIn) }
        guard let i = Self.pick(said, from: named.map { ($0.name, $0.builtIn) }) else {
            return (false, "I do not see \(said) here. I can use \(named.map(\.name).joined(separator: ", ")).")
        }
        if device != nil, !named[i].builtIn { chosen = false }  // otherwise it is put straight back
        if named[i].builtIn { chosen = true }
        Self.use(named[i].id)
        return (true, "Sound now comes from \(named[i].name), sir.")
    }

    /// The device he means. Nil when nothing fits.
    public static func pick(_ said: String, from devices: [(name: String, builtIn: Bool)]) -> Int? {
        func words(_ s: String) -> Set<String> { Set(s.lowercased().replacingOccurrences(of: "air pods", with: "airpods").split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let wanted = words(said).subtracting(["the", "my", "a", "speakers", "speaker", "output", "sound", "s", "pro"])
        let scores = devices.map { words($0.name).intersection(wanted).count }
        if let best = scores.max(), best > 0 { return scores.firstIndex(of: best) }
        if !wanted.isDisjoint(with: ["mac", "mini", "computer", "built", "internal", "desktop"]) || wanted.isEmpty, let i = devices.firstIndex(where: \.builtIn) { return i }
        if !wanted.isDisjoint(with: ["headphones", "earphones", "earbuds", "ears", "airports", "earpods"]) { return devices.firstIndex { $0.name.lowercased().contains("airpods") } }
        if !wanted.isDisjoint(with: ["monitor", "screen", "display"]) { return devices.firstIndex { !$0.builtIn && !$0.name.lowercased().contains("airpods") } }
        return nil
    }

    private func keep() {
        guard !state.withLock({ $0.lent }), let device, hardware.defaultOutputDeviceID() != device else { return }
        Self.use(device)
    }

    static func use(_ device: AudioObjectID) {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = device
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id)
        if status != noErr { VoiceLog.write("speaker not changed (\(status))") }
    }
}

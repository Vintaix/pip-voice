import CoreAudio
import Foundation

/// What the Mac's sound devices are doing right now.
public enum AudioRoute {
    public static var headphones: Bool { MacSpeaker.shared.device == nil && AudioOutputRouteMonitor.detectHeadphonesActive() }

    /// The default microphone, or nil when there is none worth opening. An iPhone nearby counts as none:
    /// macOS picks it when the AirPods leave, and listening all day through a phone is never what is meant.
    public static var microphone: String? {
        let id = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(0))
        guard id != 0 else { return nil }
        let kind = read(id, kAudioDevicePropertyTransportType, UInt32(0))
        guard kind != kAudioDeviceTransportTypeContinuityCaptureWireless,
              kind != kAudioDeviceTransportTypeContinuityCaptureWired else { return nil }
        return read(id, kAudioObjectPropertyName, "" as CFString) as String
    }

    /// Another app that is recording, for example a call.
    public static var otherAppUsingMicrophone: String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return nil }
        for id in ids where read(id, kAudioProcessPropertyIsRunningInput, UInt32(0)) != 0 {
            let pid = read(id, kAudioProcessPropertyPID, pid_t(0))
            let bundle = read(id, kAudioProcessPropertyBundleID, "" as CFString) as String
            if pid == getpid() || pid == 0 || ["com.apple.CoreSpeech", "com.apple.MediaRemoteUIService"].contains(bundle) { continue }  // "Hey Siri", and the Now Playing panel while music plays
            return bundle.isEmpty ? "pid \(pid)" : bundle
        }
        return nil
    }

    /// Another app is playing something, for example music.
    public static var otherSound: Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return false }
        return ids.contains { read($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0 && read($0, kAudioProcessPropertyPID, pid_t(0)) != getpid() }
    }

    private static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ fallback: T) -> T {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : fallback
    }
}

/// A short log for "it did not answer". Never contains what was said.
public enum VoiceLog {
    public static let url = AppFolder.url.appendingPathComponent("voice.log")
    private static let queue = DispatchQueue(label: "dev.glide.voicelog", qos: .utility)

    /// The full steps, for finding a fault. Only written while a file named `trace.log` exists next to the log.
    static var tracing: Bool { FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("trace.log").path) }

    static func trace(_ line: String) {
        let file = url.deletingLastPathComponent().appendingPathComponent("trace.log")
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((Date().formatted(.iso8601) + "  " + SecretScrubber.scrub(line) + "\n").utf8))
    }

    public static func write(_ line: String) {
        let stamped = Date().formatted(.iso8601) + "  " + line + "\n"
        queue.async {
            var old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if old.utf8.count > 200_000 { old = String(old.suffix(50_000)) }
            try? (old + stamped).write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

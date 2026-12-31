@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import os

/// The microphone, read straight from Core Audio.
///
/// Not with AVAudioEngine: that first puts AirPods in call mode by itself and waits until they report the change. When `AirPodsSound`
/// has already switched them nothing changes any more, so every start waited 3 seconds, on the thread that draws Pip.
/// It also throws exceptions Swift cannot catch when there is no microphone.
final class Microphone: @unchecked Sendable {
    let format: AVAudioFormat
    private let device: AudioObjectID
    private var proc: AudioDeviceIOProcID?
    private var watching: [CoreAudioListenerToken] = []
    private let told = OSAllocatedUnfairLock(initialState: false)
    /// When it last gave anything but pure silence, and whether it ever did. Real microphones always give some noise.
    private let alive = OSAllocatedUnfairLock(initialState: (at: ProcessInfo.processInfo.systemUptime, ever: false))
    var silentFor: TimeInterval { alive.withLock { ProcessInfo.processInfo.systemUptime - $0.at } }
    var givesSound: Bool { alive.withLock { $0.ever } }

    /// Starting and stopping can take a while with Bluetooth. One after the other, never on the main thread.
    private static let work = DispatchQueue(label: "dev.glide.microphone", qos: .userInteractive)
    private static let sound = DispatchQueue(label: "dev.glide.microphone.sound", qos: .userInteractive)

    static func problem(_ text: String) -> NSError { NSError(domain: "Pip", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }

    /// `take` gets 16 kHz mono sound. `changed` is called once, when this microphone is no longer the one to use.
    static func open(take: @escaping @Sendable ([Float]) -> Void, changed: @escaping @Sendable () -> Void) async throws -> Microphone {
        try await withCheckedThrowingContinuation { done in
            work.async { done.resume(with: Result { try Microphone(take: take, changed: changed) }) }
        }
    }

    private init(take: @escaping @Sendable ([Float]) -> Void, changed: @escaping @Sendable () -> Void) throws {
        let hardware = CoreAudioBluetoothHardware.shared
        device = hardware.defaultInputDeviceID()
        guard device != 0 else { throw Self.problem("No microphone. Put in your AirPods.") }
        guard var layout = Self.layout(of: device), let format = AVAudioFormat(streamDescription: &layout), format.sampleRate > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else { throw Self.problem("The microphone gives no sound.") }
        self.format = format

        var made: AudioDeviceIOProcID?
        let rate = format.sampleRate, alive = alive
        let status = AudioDeviceCreateIOProcIDWithBlock(&made, device, Self.sound) { _, input, _, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input), buffer.frameLength > 0,
                  let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / rate) + 32) else { return }
            nonisolated(unsafe) var given = false
            converter.convert(to: out, error: nil) { _, status in
                status.pointee = given ? .noDataNow : .haveData
                defer { given = true }
                return given ? nil : buffer
            }
            guard let data = out.floatChannelData?[0], out.frameLength > 0 else { return }
            let samples = Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
            if samples.contains(where: { $0 != 0 }) { alive.withLock { $0 = (ProcessInfo.processInfo.systemUptime, true) } }
            take(samples)
        }
        guard status == noErr, let made else { throw Self.problem("The microphone does not open (\(status)).") }
        let started = AudioDeviceStart(device, made)
        guard started == noErr else {
            AudioDeviceDestroyIOProcID(device, made)
            throw Self.problem("The microphone does not start (\(started)).")
        }
        proc = made

        // AirPods in or out, another microphone chosen, or the same one with another sound format.
        let id = device
        let look: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            let same = hardware.defaultInputDeviceID() == id && hardware.isAlive(id) && Self.layout(of: id)?.mSampleRate == rate
            guard !same, self.told.withLock({ told in defer { told = true }; return !told }) else { return }
            changed()
        }
        for (object, selector, scope) in [(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal),
                                          (id, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
                                          (id, kAudioDevicePropertyStreamFormat, kAudioObjectPropertyScopeInput)] {
            let address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            if let token = hardware.addPropertyListener(objectID: object, address: address, queue: Self.work, block: look) { watching.append(token) }
        }
    }

    /// Returns when the sound has really stopped: only then can AirPods be switched.
    func closeAndWait() async {
        close()
        await withCheckedContinuation { done in Self.work.async { done.resume() } }
    }

    func close() {
        told.withLock { $0 = true }
        Self.work.async { [self] in
            watching.forEach { $0.invalidate() }
            watching = []
            guard let proc else { return }
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
            self.proc = nil
        }
    }

    private static func layout(of device: AudioObjectID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamFormat, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var out = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &out) == noErr, out.mSampleRate > 0, out.mChannelsPerFrame > 0 else { return nil }
        return out
    }
}

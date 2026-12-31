import CoreAudio
import Foundation
import os

/// Keeps music in full quality while the AirPods microphone is on.
///
/// Normally macOS drops AirPods to call quality as soon as an app opens their microphone. AirPods Pro 2 and later can also
/// do 48 kHz stereo together with a 48 kHz microphone, but the Mac has to ask for it before the microphone opens.
/// The switching itself, and keeping the volume steady meanwhile, is done by Airband's code.
public final class AirPodsSound: @unchecked Sendable {
    public static let shared = AirPodsSound()

    private struct Pair: Equatable { let output: UInt32, input: UInt32 }
    private let hardware = CoreAudioBluetoothHardware.shared
    private let work = DispatchQueue(label: "dev.glide.airpods", qos: .userInitiated)
    private let engine: HighStereoTransitionEngine
    // Only touched on `work`.
    private var on: Pair?
    private var generation: UInt64 = 0
    private var closedAt: Date?
    private var timer: DispatchSourceTimer?
    private var redone: (output: UInt32, times: Int) = (0, 0)

    private struct State { var low = false }
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// The AirPods that were brought over from another device without him asking for it.
    private var broughtOver: UInt32 = 0
    /// They ended up in 24 kHz and nothing plays now, so it can be tried again without anyone hearing it.
    public var wantsAnotherGo: Bool {
        guard state.withLock({ $0.low }) else { return false }
        return work.sync { !hardware.isRunningSomewhere(hardware.defaultOutputDeviceID()) && (redone.output != hardware.defaultOutputDeviceID() || redone.times < 1) }
    }

    private init() {
        engine = HighStereoTransitionEngine(
            hardware: hardware, keeper: InputKeeper(), volume: StereoHFPVolumeController(hardware: hardware),
            timing: .default, queue: DispatchQueue(label: "dev.glide.airpods.switch", qos: .userInitiated))
    }

    /// Call before opening the microphone. Returns at once when there is nothing to switch, otherwise after about 0.1 s.
    /// False: the AirPods play for another device, so leave the microphone alone. When he asks for it himself (`asked`) they
    /// are always brought over; when Pip only wants to listen, once per connection, so his phone can take them back.
    @discardableResult
    public func microphoneOpens(asked: Bool = true) async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            work.async { [self] in
                closedAt = nil
                timer?.cancel()
                timer = nil
                // Still on from a moment ago.
                if let on, hardware.isAlive(on.output), hardware.currentAudioProfile(on.output) == BluetoothAudioProfile.sco.rawValue,
                   hardware.defaultOutputDeviceID() == on.output, hardware.defaultInputDeviceID() == on.input { return done.resume(returning: true) }
                if let on, !hardware.isAlive(on.output) { engine.forget(outputID: on.output) }
                on = nil
                state.withLock { $0 = State() }
                let mouth = hardware.defaultInputDeviceID()
                guard let headset = hardware.discoverBluetoothHeadsets().first(where: { $0.inputDeviceID == mouth }) else { return done.resume(returning: true) }
                let ear = headset.outputDeviceID, chosen = MacSpeaker.shared.device ?? hardware.defaultOutputDeviceID()
                // Also when the Mac plays through its own speakers and the AirPods are only the microphone.
                if isElsewhere(ear) {
                    guard asked || broughtOver != ear else { return done.resume(returning: false) }
                    broughtOver = ear
                    guard bringOver(ear) || asked else { return done.resume(returning: false) }
                }
                // The better sound is only needed when the music comes out of the same AirPods.
                guard chosen == ear, headset.stereoHFPSupported, headset.canUseStereoHFP else { return done.resume(returning: true) }
                generation += 1
                engine.noteRequest(generation: generation)
                let begin = Date(), pair = Pair(output: ear, input: mouth)
                engine.engage(outputID: ear, inputID: mouth, holdInput: true, allowBusyOutput: true, generation: generation) { [self] outcome in
                    let rate = Int(hardware.nominalSampleRate(ear))
                    if case .engaged = outcome { work.async { self.on = pair } }
                    work.asyncAfter(deadline: .now() + 1.5) { self.checkQuality(ear) }  // the sound format settles a little later
                    work.asyncAfter(deadline: .now() + 2.2) { self.evenOut(ear) }
                    VoiceLog.write("AirPods: \(Self.name(outcome)), \(rate) Hz, \(Int(Date().timeIntervalSince(begin) * 1000)) ms")
                    done.resume(returning: true)
                }
            }
        }
    }

    /// He turned Pip on: that is asking for his AirPods once more.
    public func mayBringOverAgain() { work.async { self.broughtOver = 0 } }

    /// For finding a fault: which device has the AirPods, and in what quality.
    public var status: String {
        let headsets = hardware.discoverBluetoothHeadsets()
        guard !headsets.isEmpty else { return "no Bluetooth headset" }
        return headsets.map { "\($0.profileLabel), \(Int($0.nominalSampleRate)) Hz, speaker of this Mac: \($0.isDefaultOutput), microphone of this Mac: \($0.inputDeviceID == hardware.defaultInputDeviceID())" }.joined(separator: "\n")
    }

    private func isElsewhere(_ ear: UInt32) -> Bool { hardware.currentAudioProfile(ear) == BluetoothAudioProfile.routedElsewhere.rawValue }

    /// Plays silence until the AirPods belong to this Mac, as any sound does. Opening their microphone while another device
    /// has them gives only silence, and macOS then keeps them at 24 kHz until they are connected again.
    private func bringOver(_ ear: UInt32) -> Bool {
        let begin = Date(), speaker = MacSpeaker.shared.device ?? hardware.defaultOutputDeviceID()
        MacSpeaker.shared.lend(true)
        var player: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&player, ear, nil, { _, _, _, output, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(output) { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        }) == noErr, let player else {
            MacSpeaker.shared.lend(false)
            return false
        }
        // After he picks another speaker by hand, macOS leaves the AirPods with the iPhone and for minutes refuses every request
        // ("too soon since last manual route"). Being the speaker for a moment gets them here.
        if speaker != ear { MacSpeaker.use(ear) }
        AudioDeviceStart(ear, player)
        while isElsewhere(ear), hardware.isAlive(ear), Date().timeIntervalSince(begin) < 2.5 { Thread.sleep(forTimeInterval: 0.025) }
        AudioDeviceStop(ear, player)
        AudioDeviceDestroyIOProcID(ear, player)
        let stopped = Date()
        while hardware.isRunningSomewhere(ear), Date().timeIntervalSince(stopped) < 0.3 { Thread.sleep(forTimeInterval: 0.02) }
        Thread.sleep(forTimeInterval: 0.1)
        let here = !isElsewhere(ear)
        // Back once the microphone runs: with a running microphone they stay.
        work.asyncAfter(deadline: .now() + (here ? 0.5 : 0)) {
            if speaker != ear { self.keepSpeaker(speaker) }
            MacSpeaker.shared.lend(false)
        }
        VoiceLog.write("AirPods: \(here ? "brought over" : "stay with another device"), \(Int(Date().timeIntervalSince(begin) * 1000)) ms")
        return here
    }

    /// The sound goes back to the speaker he chose, for example the Mac's own, also when macOS moves it a second time.
    private func keepSpeaker(_ speaker: UInt32, for seconds: Int = 2) {
        if hardware.defaultOutputDeviceID() != speaker, hardware.isAlive(speaker) {
            MacSpeaker.use(speaker)
            VoiceLog.write("AirPods: sound back on his own choice of speaker")
        }
        guard seconds > 0 else { return }
        work.asyncAfter(deadline: .now() + 1) { self.keepSpeaker(speaker, for: seconds - 1) }
    }

    private func checkQuality(_ ear: UInt32) {
        guard hardware.isAlive(ear), hardware.defaultOutputDeviceID() == ear, hardware.currentAudioProfile(ear) == BluetoothAudioProfile.sco.rawValue else { return }
        let rate = hardware.nominalSampleRate(ear), low = rate < 44_100
        state.withLock { $0.low = low }
        if low { VoiceLog.write("AirPods: only \(Int(rate)) Hz") }
    }

    /// With the microphone closed: back to normal sound, so the next `microphoneOpens` starts clean.
    public func letGo() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            work.async { [self] in
                let ear = hardware.defaultOutputDeviceID()
                redone = (ear, redone.output == ear ? redone.times + 1 : 1)
                state.withLock { $0.low = false }
                // Without our own switch macOS lets go by itself, about 2 seconds after the microphone closes.
                guard let on else { return work.asyncAfter(deadline: .now() + 2.5) { done.resume() } }
                self.on = nil
                generation += 1
                engine.noteRequest(generation: generation)
                engine.release(outputID: on.output, inputID: on.input, reason: "try for 48 kHz", routeTaken: false) { [self] in
                    work.asyncAfter(deadline: .now() + 0.5) { done.resume() }
                }
            }
        }
    }

    /// The microphone is closed. Going back costs a short dip in the music, so wait a while and prefer a moment of silence.
    public func microphoneClosed() {
        work.async { [self] in
            guard on != nil, timer == nil else { return }
            closedAt = Date()
            let timer = DispatchSource.makeTimerSource(queue: work)
            timer.schedule(deadline: .now() + 4, repeating: 10)
            timer.setEventHandler { [weak self] in self?.goBackIfIdle() }
            timer.resume()
            self.timer = timer
        }
    }

    private func goBackIfIdle() {
        guard let on, let closedAt else { return }
        let idle = Date().timeIntervalSince(closedAt)
        guard Self.mayGoBack(idle: idle, playing: hardware.isRunningSomewhere(on.output), low: state.withLock { $0.low }) else { return }
        timer?.cancel()
        timer = nil
        self.on = nil
        generation += 1
        engine.noteRequest(generation: generation)
        engine.release(outputID: on.output, inputID: on.input, reason: "microphone not used", routeTaken: false) { [work] in
            VoiceLog.write("AirPods: back to normal sound")
            work.asyncAfter(deadline: .now() + 2.5) { self.evenOut(on.output) }
        }
    }

    /// Sometimes one AirPod misses the last volume command of a switch and stays silent or soft, while the Mac shows the right
    /// volume. Turning the volume by hand cures it, so this does the same: one step away and back.
    private func evenOut(_ ear: UInt32) {
        guard hardware.isAlive(ear), hardware.defaultOutputDeviceID() == ear, !isElsewhere(ear),
              let volume = hardware.getVirtualMainVolume(ear), let step = Self.stepAside(from: volume), setVolume(ear, step) else { return }
        Thread.sleep(forTimeInterval: 0.15)
        // He turned it himself just now: that is already the cure.
        guard let now = hardware.getVirtualMainVolume(ear), abs(now - step) < 0.035 else { return }
        VoiceLog.write("AirPods: volume sent again, \(Int(volume * 100))%\(setVolume(ear, volume) ? "" : " FAILED")")
    }

    /// When he says that one side is gone. False: no AirPods are playing for this Mac.
    public func evenOutNow() async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            work.async { [self] in
                let ear = hardware.defaultOutputDeviceID()
                let ours = hardware.discoverBluetoothHeadsets().contains { $0.outputDeviceID == ear } && !isElsewhere(ear)
                if ours { evenOut(ear) }
                done.resume(returning: ours)
            }
        }
    }

    private func setVolume(_ ear: UInt32, _ volume: Float) -> Bool {
        SystemAudioVolume.setOutputVolume(hardware: hardware, deviceID: ear, volume: volume, expectedProfile: nil)
    }

    /// AirPods know 16 steps with the microphone on, so a smaller change would not be sent. Muted stays muted.
    public static func stepAside(from volume: Float) -> Float? { volume < 0.02 ? nil : volume >= 0.12 ? volume - 0.07 : volume + 0.07 }

    /// In 24 kHz the music sounds worse, so then it goes back at once.
    public static func mayGoBack(idle: TimeInterval, playing: Bool, low: Bool = false) -> Bool { idle > (low ? 3 : playing ? 1_800 : 180) }

    /// Before the app quits.
    public func shutdown() {
        work.sync {
            timer?.cancel()
            engine.shutdownSynchronously(inputID: on?.input ?? 0)
            on = nil
        }
    }

    private static func name(_ outcome: HighStereoEngageOutcome) -> String {
        switch outcome {
        case .engaged(let warm, let reached, let busy): "full quality with microphone\(reached ? "" : " asked")\(warm ? ", kept warm" : "")\(busy ? ", music was playing" : "")"
        case .outputBusy: "busy"
        case .waitingForA2DP: "another app uses the microphone"
        case .routedElsewhere: "connected to another device"
        case .failed(let status): "failed (\(status))"
        case .cancelled: "cancelled"
        }
    }
}

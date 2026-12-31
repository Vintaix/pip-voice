import Foundation

/// Tells his voice from other voices. Measured with `GlideBench voice-id`: from one second of speech
/// it knew him in 94% of the pieces, and none of 26 strangers got through. Shorter is less sure, so asks less.
public enum OwnVoice {
    public static let needed = 3
    static let rate = 16_000

    public static func limit(seconds: Double) -> Float { seconds >= 1 ? 0.35 : seconds >= 0.5 ? 0.25 : 0.2 }

    /// Without the quiet before and after: what counts is how long he really speaks.
    public static func speech(in sound: [Float]) -> [Float] {
        let step = rate / 50
        let levels = stride(from: 0, to: sound.count, by: step).map { FluidAudioSTT.rms(of: Array(sound[$0..<min($0 + step, sound.count)])) }
        let line = max(0.002, (levels.max() ?? 0) * 0.12)
        guard let first = levels.firstIndex(where: { $0 > line }), let last = levels.lastIndex(where: { $0 > line }) else { return [] }
        return Array(sound[max(0, first - 2) * step..<min(sound.count, (last + 3) * step)])
    }

    public static func isLongEnoughToLearn(_ sound: [Float]) -> Bool { speech(in: sound).count >= rate * 2 }

    public static func best(_ voice: [Float], of known: [[Float]]) -> Float {
        known.map { SpeakerVerifierController.cosineSimilarity(voice, $0) }.max() ?? -1
    }
}

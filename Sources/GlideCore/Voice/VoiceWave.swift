import Foundation

/// Loudness as graph heights from 0 to 1, one per 40 ms, set to how loud he normally talks.
public struct VoiceScale: Sendable {
    /// His normal loud moments in dB. His own recordings peak around -16; a softer microphone settles lower by itself.
    private(set) var loud: Float = -16
    private var half: Float?

    public init() {}

    /// Takes the loudness (RMS) of 20 ms of sound; answers once per two.
    public mutating func add(_ rms: Float) -> Float? {
        guard let first = half else {
            half = rms
            return nil
        }
        half = nil
        let level = 20 * log10(max(1e-5, (first + rms) / 2))
        if level > loud { loud += (level - loud) * 0.12 } else if level > loud - 18 { loud -= 0.02 }
        loud = min(-10, max(-32, loud))
        // Room noise stays flat, normal talk moves in the middle, only a raised voice fills the graph.
        return pow(min(1, max(0, (level - loud + 25) / 29)), 1.6)
    }
}

import Foundation

public struct SpeechStillLoading: LocalizedError {
    public var errorDescription: String? { "the speech model is still being downloaded" }
}

import SwiftUI

/// The download. The system's bar turns grey as soon as another window is in front, and during a download one is.
struct WelcomeBar: View {
    let part: Double

    var body: some View {
        Capsule()
            .fill(.white.opacity(0.14))
            .overlay(alignment: .leading) { Capsule().fill(PipDots.rested.color).frame(width: max(6, 240 * part)) }
            .frame(width: 240, height: 6)
            .animation(.easeOut(duration: 0.4), value: part)
            .accessibilityElement()
            .accessibilityLabel("Download")
            .accessibilityValue(part.formatted(.percent.precision(.fractionLength(0))))
    }
}

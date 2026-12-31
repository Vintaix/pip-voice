import SwiftUI

struct WelcomeProgress: View {
    let steps: [WelcomeStep]
    let step: WelcomeStep

    var body: some View {
        HStack(spacing: 7) {
            ForEach(steps, id: \.self) { one in
                Circle().fill(.white.opacity(one == step ? 1 : 0.25)).frame(width: 5, height: 5)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \((steps.firstIndex(of: step) ?? 0) + 1) of \(steps.count)")
    }
}

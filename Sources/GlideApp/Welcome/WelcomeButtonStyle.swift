import SwiftUI

struct WelcomeButtonStyle: ButtonStyle {
    var isMain = false
    var isSmall = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(isSmall ? .callout.weight(.medium) : .body.weight(.medium))
            .foregroundStyle(isMain ? .black : .white)
            .padding(.horizontal, isSmall ? 14 : 20)
            .frame(minWidth: isSmall ? nil : 104, minHeight: isSmall ? 28 : 38)
            .background(isMain ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.12)), in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

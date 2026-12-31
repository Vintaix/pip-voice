import SwiftUI

struct WelcomePermissionRow: View {
    let permission: WelcomePermission
    let isGranted: Bool
    let allow: () async -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: permission.symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(permission.title)
                Text(permission.why).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if isGranted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(PipDots.rested.color)
                    .accessibilityLabel("Allowed")
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                Button("Allow") { Task { await allow() } }
                    .buttonStyle(WelcomeButtonStyle(isSmall: true))
                    .accessibilityLabel("Allow \(permission.title)")
            }
        }
        .frame(height: 46)
        .animation(.snappy(duration: 0.25), value: isGranted)
    }
}

import SwiftUI

/// One question with two answers. The buttons stand at the same place on every page.
struct WelcomeQuestion: View {
    let title: String
    let detail: String
    let yes: String
    let no: String
    let answer: (Bool) async -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text(title).font(.title.bold())
            Text(detail)
                .font(.body)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button(no) { Task { await answer(false) } }.buttonStyle(WelcomeButtonStyle())
                Button(yes) { Task { await answer(true) } }.buttonStyle(WelcomeButtonStyle(isMain: true)).keyboardShortcut(.defaultAction)
            }
        }
        .multilineTextAlignment(.center)
    }
}

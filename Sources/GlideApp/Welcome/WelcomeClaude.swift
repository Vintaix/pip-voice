import SwiftUI

struct WelcomeClaude: View {
    var model: WelcomeModel

    var body: some View {
        if model.hasClaude {
            WelcomeQuestion(title: "Hi, I\u{2019}m Pip", detail: "May I think with your Claude? It gets your words as text, your notifications, and your screen when I need to look.\n\nThe sound of your voice stays on this Mac. If Claude can open your mail or calendar, so can I.", yes: "Allow", no: "Not Now", answer: model.answer)
        } else {
            VStack(spacing: 14) {
                Text("Hi, I\u{2019}m Pip").font(.title.bold())
                Text("I think with Claude Code.\nInstall it, sign in, then come back.")
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    Button("Not Now") { Task { await model.answer(false) } }.buttonStyle(WelcomeButtonStyle())
                    Button("Get Claude Code", action: model.getClaude).buttonStyle(WelcomeButtonStyle(isMain: true)).keyboardShortcut(.defaultAction)
                }
            }
            .multilineTextAlignment(.center)
        }
    }
}

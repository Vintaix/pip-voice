import SwiftUI

/// First the speech model, then the first words.
struct WelcomeTryOut: View {
    var model: WelcomeModel

    var body: some View {
        VStack(spacing: 14) {
            if model.loadFailed {
                Text("No connection").font(.title.bold())
                Text("I could not download what I need to understand you.").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Try Again") { model.onRetry?() }.buttonStyle(WelcomeButtonStyle(isMain: true)).keyboardShortcut(.defaultAction)
            } else if let part = model.loading {
                Text("Learning to listen").font(.title.bold())
                WelcomeBar(part: part).padding(.top, 8)
                Text("\(part.formatted(.percent.precision(.fractionLength(0)))), only this once")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Close", action: model.next).buttonStyle(WelcomeButtonStyle())
            } else {
                Text(model.mode == .pip ? "\u{201C}Hey Pip, what time is it?\u{201D}" : "Hold Fn and talk").font(.title.bold())
                Text(model.heard.isEmpty ? "Say it out loud." : model.heard)
                    .foregroundStyle(model.heard.isEmpty ? .secondary : .primary)
                    .lineLimit(3)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.2), value: model.heard)
                Spacer(minLength: 0)
                Button("Done", action: model.next).buttonStyle(WelcomeButtonStyle(isMain: !model.heard.isEmpty)).keyboardShortcut(.defaultAction)
            }
        }
        .multilineTextAlignment(.center)
    }
}

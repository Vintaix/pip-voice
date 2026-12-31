import SwiftUI

struct WelcomeView: View {
    var model: WelcomeModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 22) {
            WelcomeFace(model: model.face)
            ZStack {
                switch model.step {
                case .claude: WelcomeClaude(model: model)
                case .ears:
                    WelcomeQuestion(title: "When do I listen?", detail: "Always: say \u{201C}Hey Pip, open my mail.\u{201D}\nOr only while you hold Fn.", yes: "Always", no: "Only With Fn", answer: model.answer)
                case .words:
                    WelcomeQuestion(title: "Learn your words?", detail: "I keep your dictations on this Mac for 90 days, sound too. Every morning Claude reads the text and I learn the names I heard wrong.", yes: "Learn", no: "Not Now", answer: model.answer)
                case .permissions: WelcomePermissions(model: model)
                case .tryOut: WelcomeTryOut(model: model)
                }
            }
            .frame(maxHeight: .infinity)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            .id(model.step)
            WelcomeProgress(steps: model.steps, step: model.step)
        }
        .padding(.top, 44)
        .padding(.horizontal, 44)
        .padding(.bottom, 26)
        .frame(width: 440, height: 560)
        .background(.black)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.22), value: model.step)
        .task { await model.watch() }
    }
}

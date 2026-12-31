import SwiftUI

/// Pip, large. Its eyes follow the cursor, and when you may talk it opens into the graph of your voice.
struct WelcomeFace: View {
    var model: BlobModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { time in
            let now = time.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                model.dots.step(to: now, phase: model.phase, resting: false)
                let scale = 4.4 - 2 * min(1, max(0, model.dots.open))
                for dot in model.dots.dots(of: model.pip, at: now, working: false) {
                    let radius = dot.radius * scale
                    let box = CGRect(x: size.width / 2 + dot.x * scale - radius, y: size.height / 2 + dot.y * scale - radius, width: radius * 2, height: radius * 2)
                    canvas.fill(Path(ellipseIn: box), with: .color(model.pip.color.opacity(dot.strength)))
                }
            }
        }
        .frame(height: 130)
        .accessibilityHidden(true)
    }
}

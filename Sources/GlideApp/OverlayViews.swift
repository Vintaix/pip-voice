import GlideCore
import Observation
import SwiftUI

@Observable
@MainActor
final class OverlayModel {
    var numberedElements: [ScreenElement] = []
    var annotations: [GuideAnnotation] = []
}

/// Full-screen click-through canvas for Vimium-style numbered hints and guide annotations.
struct AnnotationsCanvasView: View {
    @Bindable var model: OverlayModel
    var screenOrigin: CGPoint

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.numberedElements.prefix(90)) { el in
                let x = el.frame.x - screenOrigin.x
                let y = el.frame.y - screenOrigin.y
                Text("\(el.index)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color(red: 0.91, green: 0.64, blue: 0.29), in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.black.opacity(0.6), lineWidth: 0.75))
                    .position(x: x + 10, y: y + 8)
            }

            ForEach(model.annotations) { ann in
                let x = ann.frame.x - screenOrigin.x
                let y = ann.frame.y - screenOrigin.y
                VStack(alignment: .leading, spacing: 2) {
                    RoundedRectangle(cornerRadius: ann.shape == .ring ? 999 : 8)
                        .strokeBorder(Color(red: 0.91, green: 0.64, blue: 0.29), lineWidth: 3)
                        .frame(width: max(28, ann.frame.width + 10), height: max(28, ann.frame.height + 10))
                        .shadow(color: .black.opacity(0.45), radius: 6)
                    if let note = ann.note, !note.isEmpty {
                        Text(note)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.85), in: Capsule())
                    }
                }
                .position(x: x + ann.frame.width / 2, y: y + ann.frame.height / 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
    }
}

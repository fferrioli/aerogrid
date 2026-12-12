import SwiftUI
import GridCore

/// Finger positions and the arrow follow physical motion. The adjacent action
/// list shows where that movement will go, including inverted directions.
struct GestureTrackpad: View {
    let chord: GestureChord
    let motion: Direction
    var listening = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var offset: CGSize {
        switch motion {
        case .right: CGSize(width: 1, height: 0)
        case .left: CGSize(width: -1, height: 0)
        case .up: CGSize(width: 0, height: -1)
        case .down: CGSize(width: 0, height: 1)
        }
    }

    var body: some View {
        let pad = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            pad.fill(LinearGradient(colors: scheme == .dark
                    ? [Color(white: 0.30), Color(white: 0.21)] : [Color(white: 0.98), Color(white: 0.91)],
                    startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.13), radius: 4, y: 3)
                .overlay(pad.strokeBorder(.primary.opacity(0.16), lineWidth: 1))
                .overlay(pad.inset(by: 1).strokeBorder(.white.opacity(scheme == .dark ? 0.10 : 0.8)))
            if listening { pad.fill(Color.accentColor.opacity(0.08)) }
            HStack(alignment: .center, spacing: 5) {
                ForEach(0..<chord.fingers, id: \.self) { finger in
                    Capsule().fill(Color.accentColor.gradient)
                        .frame(width: 15, height: 24)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.24)))
                        .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                        .offset(y: finger == 1 ? -4 : finger == 3 ? 7 : 0)
                }
            }
            .offset(x: -offset.width * 17, y: -offset.height * 14)
            Image(systemName: "arrow." + motion.rawValue)
                .font(.system(size: 22, weight: .semibold))
                .offset(x: offset.width * 49, y: offset.height * 29)
        }
        .frame(width: 168, height: 113)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: motion)
        .accessibilityHidden(true)
    }
}

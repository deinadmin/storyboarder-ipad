import SwiftUI
import StoryboardKit

/// Pulling the film strip past either end, toward the neighbouring scene. Let go far enough
/// out and that scene opens.
struct ScenePull {
    /// How far the strip is pulled past its ends, in points: negative past the start (toward
    /// the previous scene), positive past the end (toward the next).
    var overscroll: CGFloat = 0
    /// A finger is on the strip. Momentum running into an end never counts as a pull.
    var interacting = false
    /// A pull let go past the threshold, while the strip springs back and the scene opens.
    var committed: (direction: Int, scene: Script.Scene)?

    /// Far enough out for the leader frame to sit fully on the strip, one frame gap from the first board.
    static let threshold: CGFloat = SceneLeader.width + 8

    var direction: Int { committed?.direction ?? (overscroll < 0 ? -1 : 1) }
    var progress: CGFloat { min(1, abs(overscroll) / Self.threshold) }
    var armed: Bool { interacting && abs(overscroll) >= Self.threshold }

    /// Overscroll past the ends of a scroll view, from its geometry.
    static func overscroll(_ g: ScrollGeometry) -> CGFloat {
        let minX = -g.contentInsets.leading
        let maxX = max(g.contentSize.width + g.contentInsets.trailing - g.containerSize.width, minX)
        let x = g.contentOffset.x
        if x < minX { return x - minX }
        if x > maxX { return x - maxX }
        return 0
    }
}

/// The neighbouring scene's leader, spliced onto the end of the tape: it rides in with the pull,
/// its ring filling as it comes, and lights up in the scene's color once letting go will open it.
struct SceneLeader: View {
    static let width: CGFloat = 100

    var scene: Script.Scene
    var locationIndex: Int
    /// -1: the previous scene, 1: the next.
    var direction: Int
    var progress: CGFloat
    var lit: Bool
    var height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                PullRing(progress: progress, lit: lit, direction: direction, color: SceneColor.color(locationIndex))
                Text("SCENE \(scene.number)")
                    .font(Theme.mono(9, weight: .bold))
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            Text(scene.slugline)
                .font(Theme.mono(8, weight: .semibold))
                .lineLimit(1)
                .opacity(0.85)
            Text(lit ? "RELEASE TO OPEN" : direction < 0 ? "PREVIOUS SCENE" : "NEXT SCENE")
                .font(Theme.mono(7, weight: .bold))
                .tracking(0.3)
                .lineLimit(1)
                .opacity(lit ? 1 : 0.6)
                .padding(.top, 1)
        }
        .foregroundStyle(.white)
        .padding(6)
        .frame(width: Self.width, height: height, alignment: .topLeading)
        .background {
            // The scene's color develops as the pull comes on, like the scene cards at full strength.
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.06))
                RoundedRectangle(cornerRadius: 4)
                    .fill(SceneColor.gradient(locationIndex))
                    .opacity(lit ? 1 : 0.15 + 0.45 * progress)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(.white.opacity(lit ? 1 : 0.4),
                              style: StrokeStyle(lineWidth: lit ? 2 : 1, dash: lit ? [] : [4, 4]))
                .padding(-1.5)
        }
        .shadow(color: lit ? SceneColor.color(locationIndex).opacity(0.6) : .clear, radius: 10)
        .scaleEffect(lit ? 1.04 : 1)
        .animation(Theme.snap, value: lit)
        .accessibilityHidden(true)      // the script panel and Navigation menu step scenes for VoiceOver
    }
}

/// Fills round as the strip is pulled; solid once the pull will switch scenes.
private struct PullRing: View {
    var progress: CGFloat
    var lit: Bool
    var direction: Int
    var color: Color

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.22), lineWidth: 2)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle().fill(.white).scaleEffect(lit ? 1 : 0.001)
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 7, weight: .heavy))
                .foregroundStyle(lit ? color : .white)
        }
        .frame(width: 15, height: 15)
    }
}

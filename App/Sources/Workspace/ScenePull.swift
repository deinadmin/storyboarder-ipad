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

    /// Far enough out for the leader frame, which starts just off the screen's edge and comes in
    /// with the tape, to reach the boards' inset, where it stops: a clear gap from the first board.
    static let threshold: CGFloat = SceneLeader.width + FilmStrip.inset + 2

    var direction: Int { overscroll < 0 ? -1 : 1 }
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

/// The tape rolling on from one scene to the next once a pull is let go. The old scene's frames
/// and the leader run on the way they were pulled until they are off the strip; the new scene's
/// frames follow them on at the same speed and ease to rest where the strip will settle. Driven
/// by the clock, so it stays one continuous roll however long the scene takes to open.
struct TapeRoll {
    /// Points per second the tape runs at.
    static let speed: CGFloat = 3600

    struct Arrival {
        /// When the new scene's frames start rolling on, and how far the tape has run by then.
        var time: Date
        var from: CGFloat
        /// How far they roll on, from just off the strip to rest.
        var distance: CGFloat
        /// Where the new strip's content starts at rest, in the strip's coordinates.
        var restLeading: CGFloat
        /// The new tape's items that roll on: the ones on the strip at rest.
        var shown: ClosedRange<Int>?
    }

    let id = UUID()
    /// 1: the tape runs right (to the previous scene); -1: left (to the next).
    let sign: CGFloat
    let leader: Script.Scene
    let locationIndex: Int
    /// The scene rolling off, kept for its frames.
    let old: ProjectSession
    /// Where things were when the pull was let go.
    let oldOffset: CGFloat
    let leaderInset: CGFloat
    let sprocketPhase: CGFloat
    let width: CGFloat
    let start: Date
    /// The old tape's items (frames, then the "+") that roll off; the rest stay out of sight,
    /// so a jump from the middle of a long scene doesn't stream its far end past. All if nil.
    var oldShown: ClosedRange<Int>? = nil
    /// The new scene opens on its last board, its tape's end at rest on the strip.
    var landsAtEnd: Bool
    var arrival: Arrival?

    /// The leader is last off the strip (it trails the old boards); past this it and its glow are
    /// out of sight.
    var outDistance: CGFloat { width - leaderInset + 24 }
    var outEnd: Date { start.addingTimeInterval(Double(outDistance / Self.speed)) }

    /// Long enough to ease from full speed to rest over the arrival's distance. A short scene
    /// gets a little longer, so its frames don't stop dead (capped where the curve would
    /// otherwise overshoot its resting place).
    var settleDuration: Double { arrival.map { Self.settleDuration($0.distance) } ?? 0 }

    static func settleDuration(_ distance: CGFloat) -> Double {
        let travel = Double(distance / speed)
        return max(1.15 * travel, min(0.26, 2.8 * travel))
    }

    var settleEnd: Date? { arrival.map { $0.time.addingTimeInterval(settleDuration) } }

    /// How far the old tape has run: full speed until it is gone.
    func outRun(at date: Date) -> CGFloat {
        Self.speed * CGFloat(max(0, date.timeIntervalSince(start)))
    }

    /// How far the new tape has run: full speed until it starts rolling on, then easing to rest
    /// (a Hermite curve that starts at full speed).
    func inRun(at date: Date) -> CGFloat {
        guard let arrival, date > arrival.time else { return outRun(at: date) }
        let duration = settleDuration
        guard duration > 0 else { return arrival.from + arrival.distance }
        let u = CGFloat(min(1, max(0, date.timeIntervalSince(arrival.time) / duration)))
        let startVelocity = Self.speed * CGFloat(duration)
        return arrival.from + (u * u * u - 2 * u * u + u) * startVelocity + (3 * u * u - 2 * u * u * u) * arrival.distance
    }

    /// Where the new strip's content starts, in the strip's coordinates; nil until it has opened.
    func incomingLeading(at date: Date) -> CGFloat? {
        guard let arrival else { return nil }
        return arrival.restLeading + sign * (inRun(at: date) - arrival.from - arrival.distance)
    }

    /// The sprocket holes run with the tape that stays: the old one until the new one arrives.
    func sprocketPhase(at date: Date) -> CGFloat { sprocketPhase - sign * inRun(at: date) }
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
            // In the scene's color, like its scene card.
            RoundedRectangle(cornerRadius: 4)
                .fill(SceneColor.gradient(locationIndex))
                .opacity(lit ? 1 : 0.7)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(.white.opacity(lit ? 1 : 0.4),
                              style: StrokeStyle(lineWidth: lit ? 2 : 1, dash: lit ? [] : [4, 4]))
                .padding(-1.5)
        }
        .shadow(color: lit ? SceneColor.color(locationIndex).opacity(0.6) : .clear, radius: 10)
        // Half there while it's only being pulled; whole once letting go will open the scene.
        .opacity(lit ? 1 : 0.5)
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

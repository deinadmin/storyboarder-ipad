import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import StoryboardKit

/// Play / pause, board steps, the scene clock and a scrub bar with one segment per board.
struct ScreeningTransport: View {
    @Environment(ProjectSession.self) private var session

    var body: some View {
        let player = session.screening
        HStack(spacing: 14) {
            Button { session.leavePlay() } label: {
                Image(systemName: "xmark").frame(width: 32, height: 32)
            }
            .help("Leave the screening room (Esc)")
            .accessibilityLabel("Done")

            Button { withAnimation(nil) { session.step(-1) } } label: {
                Image(systemName: "backward.end.fill").frame(width: 32, height: 32)
            }
            .disabled(session.currentIndex == 0)
            .accessibilityLabel("Previous Board")

            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20))
                    .frame(width: 40, height: 40)
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Button { withAnimation(nil) { session.step(1) } } label: {
                Image(systemName: "forward.end.fill").frame(width: 32, height: 32)
            }
            .disabled(session.currentIndex >= session.boards.count - 1)
            .accessibilityLabel("Next Board")

            // Its own view, so only the clock (not the whole bar) redraws as the playhead runs.
            PlayheadClock()
            ScrubBar()
                .frame(height: 44)
            Text(Self.clock(player.end))
                .font(Theme.mono(13))
                .monospacedDigit()
                .opacity(0.6)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular.tint(.black.opacity(0.35)).interactive(), in: .capsule)
        .environment(\.colorScheme, .dark)
        // Solid to touch: a tap between the controls stays here, not in the room behind.
        .contentShape(.capsule)
    }

    /// m:ss, or h:mm:ss past an hour (desktop `msToTime` style).
    static func clock(_ ms: Double) -> String {
        let total = Int(max(0, ms) / 1000)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Board segments in proportion to their durations; boards with sound are marked, the current
/// one is lit, and a playhead runs across. Press and drag anywhere on it to scrub: the bar
/// swells into its pressed state and the playhead (and the board on screen) follow the finger.
private struct ScrubBar: View {
    @Environment(ProjectSession.self) private var session
    /// The finger has slid since it came down (so lifting it isn't a tap).
    @State private var moved = false
    @State private var startX: CGFloat = 0
    /// How far past the bar's ends a touch still grabs it.
    static let grabMargin: CGFloat = 12

    var body: some View {
        let file = session.file
        let player = session.screening
        let end = max(Playback.end(of: file), 1)
        let pressed = player.scrubbing
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                // All segments in one Canvas (not a view per board), and the playhead in its own
                // view: as the playhead runs only it redraws, however many boards the scene has.
                ScrubSegments(file: file, end: end, current: session.currentIndex, swell: pressed ? 1 : 0)
                ScrubPlayhead(end: end, width: w, pressed: pressed)
            }
            // Segments are placed by offset, which takes no room: without this the bar (and the
            // touch area on it) would only be as wide as the first board.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            // The whole height of the transport, and a margin past the bar's ends and the
            // capsule's edges, grabs the bar: a finger only roughly on it still scrubs.
            .overlay(ScrubTouches { phase, touchX in
                let x = touchX - Self.grabMargin
                let ms = min(max(0, x / w), 1) * end
                switch phase {
                case .began:
                    // First touch: the playhead glides to the finger…
                    player.beginScrub()
                    moved = false
                    startX = x
                    withAnimation(.snappy(duration: 0.25)) { player.scrub(to: ms) }
                case .changed:
                    // …then follows it (springy enough to finish that glide smoothly).
                    if abs(x - startX) > 4 { moved = true }
                    withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.9)) { player.scrub(to: ms) }
                case .ended:
                    // A tap: jump to the start of the board under the finger.
                    if !moved, let i = Playback.boardIndex(at: ms, in: file) {
                        withAnimation(.snappy(duration: 0.25)) { player.scrub(to: file.boards[i].time) }
                    }
                    player.endScrub()
                case .cancelled:
                    player.endScrub()
                }
            }
            .padding(.horizontal, -Self.grabMargin)
            .padding(.vertical, -18))
        }
        .animation(.snappy(duration: 0.2), value: pressed)
        // A tick per board crossed, unless the boards are packed so tight that a scrub would
        // turn it into a buzz.
        .sensoryFeedback(.selection, trigger: session.currentIndex) { _, _ in file.boards.count <= 120 }
        .accessibilityElement()
        .accessibilityLabel("Scene position")
        .accessibilityValue("Board \(session.currentIndex + 1) of \(file.boards.count)")
        .accessibilityAdjustableAction { dir in session.step(dir == .increment ? 1 : -1) }
    }
}

/// Every board's segment, drawn in one pass. Segments are spaced apart while there is room for a
/// gap; packed tighter they run together into one track with the current board lit on it.
/// `swell` (0 resting, 1 pressed) animates the bar's thickness.
private struct ScrubSegments: View, Animatable {
    let file: ProjectFile
    let end: Double
    let current: Int
    var swell: Double

    var animatableData: Double {
        get { swell }
        set { swell = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let count = max(file.boards.count, 1)
            let perBoard = w / CGFloat(count)
            let gap: CGFloat = perBoard >= 8 ? 2 : perBoard >= 4 ? 1 : 0
            let h = 10 + 8 * swell
            let y = (size.height - h) / 2
            let radius = 3 + swell
            let rest = Color.white.opacity(0.22 + 0.1 * swell)
            if gap == 0 {
                // Too many boards for gaps: one track.
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: y, width: w, height: h), cornerRadius: radius), with: .color(rest))
            }
            var sounds = Path()
            for (i, board) in file.boards.enumerated() {
                let x = board.time / end * w
                let segment = CGRect(x: x, y: y, width: max(1, file.duration(of: board) / end * w - gap), height: h)
                if gap > 0, i != current {
                    ctx.fill(Path(roundedRect: segment, cornerRadius: min(radius, segment.width / 2)), with: .color(rest))
                }
                if let audio = board.audio {
                    // The sound's length, which can run past the board.
                    sounds.addRoundedRect(in: CGRect(x: x, y: y + h + 3, width: max(2, (audio.duration ?? 0) / end * w), height: 2),
                                          cornerSize: CGSize(width: 1, height: 1))
                }
            }
            if file.boards.indices.contains(current) {
                let board = file.boards[current]
                let lit = CGRect(x: board.time / end * w, y: y,
                                 width: max(3, file.duration(of: board) / end * w - gap), height: h)
                ctx.fill(Path(roundedRect: lit, cornerRadius: min(radius, lit.width / 2)), with: .color(Theme.tally))
            }
            ctx.fill(sounds, with: .color(.white.opacity(0.7)))
        }
    }
}

/// The playhead: the only part of the bar that moves while playing.
private struct ScrubPlayhead: View {
    @Environment(ProjectSession.self) private var session
    let end: Double
    let width: CGFloat
    let pressed: Bool

    var body: some View {
        Capsule()
            .fill(.white)
            .shadow(color: .black.opacity(pressed ? 0.4 : 0), radius: 3)
            .frame(width: pressed ? 4 : 2, height: pressed ? 34 : 22)
            .offset(x: min(width, session.screening.playhead / end * width) - (pressed ? 2 : 1))
    }
}

/// The scene clock, kept apart so its ticking doesn't redraw the rest of the transport.
private struct PlayheadClock: View {
    @Environment(ProjectSession.self) private var session

    var body: some View {
        Text(ScreeningTransport.clock(session.screening.playhead))
            .font(Theme.mono(13, weight: .semibold))
            .monospacedDigit()
            .frame(minWidth: 44, alignment: .trailing)
    }
}

/// Press-and-drag on the scrub bar, read straight from a UIView's touches rather than through
/// any gesture recognizer: touch down, every move and the lift always arrive, even for the
/// quickest tap, which the gesture system was dropping on this bar. Reports x in the bar.
#if os(macOS)
private struct ScrubTouches: NSViewRepresentable {
    enum Phase { case began, changed, ended, cancelled }
    var action: (Phase, CGFloat) -> Void

    final class TouchView: NSView {
        var action: (Phase, CGFloat) -> Void = { _, _ in }
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        private func x(_ e: NSEvent) -> CGFloat { convert(e.locationInWindow, from: nil).x }
        override func mouseDown(with event: NSEvent) { action(.began, x(event)) }
        override func mouseDragged(with event: NSEvent) { action(.changed, x(event)) }
        override func mouseUp(with event: NSEvent) { action(.ended, x(event)) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    }

    func makeNSView(context: Context) -> TouchView {
        let view = TouchView()
        view.action = action
        return view
    }

    func updateNSView(_ view: TouchView, context: Context) { view.action = action }
}
#else
private struct ScrubTouches: UIViewRepresentable {
    enum Phase { case began, changed, ended, cancelled }
    var action: (Phase, CGFloat) -> Void

    final class TouchView: UIView {
        var action: (Phase, CGFloat) -> Void = { _, _ in }
        private weak var tracked: UITouch?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard tracked == nil, let touch = touches.first else { return }
            tracked = touch
            action(.began, touch.location(in: self).x)
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = tracked, touches.contains(touch) else { return }
            action(.changed, touch.location(in: self).x)
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = tracked, touches.contains(touch) else { return }
            tracked = nil
            action(.ended, touch.location(in: self).x)
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = tracked, touches.contains(touch) else { return }
            tracked = nil
            action(.cancelled, touch.location(in: self).x)
        }
    }

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = false
        view.isExclusiveTouch = true
        view.action = action
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) { view.action = action }
}
#endif

import SwiftUI
import StoryboardKit

/// Where the board sits in each mode. Draw, Boards and Play all place the *same* board, so a mode
/// change is one picture flying between these rectangles (see `WorkspaceView`).
enum BoardLayout {
    static let coordinateSpace = "workspace"

    static func stageInsets(inspector: Bool, script: Bool) -> EdgeInsets {
        var i = EdgeInsets(top: 96, leading: 124, bottom: 136, trailing: 112)
        if inspector { i.trailing = 366 }
        if script { i.trailing = 386 }
        return i
    }

    static func stage(in size: CGSize, aspect: Double, inspector: Bool, script: Bool) -> CGRect {
        let i = stageInsets(inspector: inspector, script: script)
        return fit(CGRect(origin: .zero, size: size).inset(by: UIEdgeInsets(top: i.top, left: i.leading, bottom: i.bottom, right: i.trailing)), aspect)
    }

    /// Letterboxed, centred, with room underneath for the caption.
    static func screening(in size: CGSize, aspect: Double) -> CGRect {
        fit(CGRect(origin: .zero, size: size).inset(by: UIEdgeInsets(top: 40, left: 60, bottom: 130, right: 60)), aspect)
    }

    static func fit(_ avail: CGRect, _ aspect: Double) -> CGRect {
        var w = avail.width, h = w / aspect
        if h > avail.height { h = avail.height; w = h * aspect }
        return CGRect(x: avail.midX - w / 2, y: avail.midY - h / 2, width: w, height: h)
    }
}

/// One flight: where the board starts, where it lands.
struct FlightSpec: Equatable {
    var id: Int
    var from: CGRect
    var to: CGRect
    var fromRadius: CGFloat
    var toRadius: CGFloat
}

/// The picture in flight. Its position is computed every frame from a clock and a closed-form
/// spring, not from SwiftUI's animation of state, so it always moves smoothly from its first
/// frame; `begin` slides the chrome in the same instant, and `land` fires when it has settled.
struct FlyingBoardView: View {
    let spec: FlightSpec
    let board: Board
    var glow: Bool
    var begin: () -> Void
    var land: () -> Void
    @State private var start: Date?

    var body: some View {
        TimelineView(.animation) { context in
            let elapsed = start.map { context.date.timeIntervalSince($0) } ?? 0
            BoardImage(board: board, maxPixel: 2048)
                .modifier(FlightFrame(spec: spec, glow: glow, t: Spring.progress(elapsed / Spring.scale)))
        }
        .allowsHitTesting(false)
        .onAppear {
            start = .now
            withAnimation(.flight) { begin() }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Spring.duration * Spring.scale))
                land()
            }
        }
    }
}

/// Critically-ish damped spring (response 0.46 s, damping 0.88) in closed form.
enum Spring {
    static let scale: Double = ProcessInfo.processInfo.arguments.contains("-slowFlight") ? 8 : 1
    static let duration = 0.55
    static func progress(_ t: Double) -> Double {
        let response = 0.46, zeta = 0.88
        let w = 2 * Double.pi / response
        let wd = w * (1 - zeta * zeta).squareRoot()
        let e = exp(-zeta * w * max(t, 0))
        return 1 - e * (cos(wd * t) + zeta * w / wd * sin(wd * t))
    }
}

/// Places its content along the flight at progress `t`.
struct FlightFrame: ViewModifier {
    var spec: FlightSpec
    var glow: Bool
    var t: Double

    func body(content: Content) -> some View {
        let rect = CGRect(x: lerp(spec.from.minX, spec.to.minX), y: lerp(spec.from.minY, spec.to.minY),
                          width: lerp(spec.from.width, spec.to.width), height: lerp(spec.from.height, spec.to.height))
        content
            .frame(width: rect.width, height: rect.height)
            .clipShape(.rect(cornerRadius: lerp(spec.fromRadius, spec.toRadius)))
            .shadow(color: glow ? .white.opacity(0.18) : .black.opacity(0.18), radius: 24, y: 10)
            .position(x: rect.midX, y: rect.midY)
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
}

/// Frames of the overview's cards, in workspace coordinates (kept out of SwiftUI state so
/// scrolling doesn't redraw the workspace).
final class CardFrames {
    var value: [String: CGRect] = [:]
}

struct CardFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension Animation {
    /// The one spring every board flight uses: quick, no overshoot to speak of.
    /// (`-slowFlight` on the command line slows it down for inspecting frames.)
    static let flight: Animation = {
        let spring = Animation.spring(response: 0.46, dampingFraction: 0.88)
        return ProcessInfo.processInfo.arguments.contains("-slowFlight") ? spring.speed(0.12) : spring
    }()
}

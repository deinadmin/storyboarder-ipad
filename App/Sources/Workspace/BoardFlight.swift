import SwiftUI
import StoryboardKit
import BrushEngine

/// Where the board sits in each mode. Draw, Boards and Play all place the *same* board, so a mode
/// change is one picture flying between these rectangles (see `WorkspaceView`).
enum BoardLayout {
    static let coordinateSpace = "workspace"

    static func stageInsets(inspector: Bool, script: Bool) -> EdgeInsets {
        var i = EdgeInsets(top: Chrome.top(96), leading: 124, bottom: 136, trailing: 112)
        if inspector { i.trailing = 366 }
        if script { i.trailing = 386 }
        return i
    }

    static func stage(in size: CGSize, aspect: Double, inspector: Bool, script: Bool) -> CGRect {
        let i = stageInsets(inspector: inspector, script: script)
        return fit(CGRect(origin: .zero, size: size).inset(top: i.top, left: i.leading, bottom: i.bottom, right: i.trailing), aspect)
    }

    /// Letterboxed, centred, with room underneath for the caption.
    static func screening(in size: CGSize, aspect: Double) -> CGRect {
        fit(CGRect(origin: .zero, size: size).inset(top: 40, left: 60, bottom: 130, right: 60), aspect)
    }

    static func fit(_ avail: CGRect, _ aspect: Double) -> CGRect {
        var w = avail.width, h = w / aspect
        if h > avail.height { h = avail.height; w = h * aspect }
        return CGRect(x: avail.midX - w / 2, y: avail.midY - h / 2, width: w, height: h)
    }
}

/// How the board's picture is lit in a mode, so the flying picture can turn into it.
struct BoardShadow: Equatable {
    var black: Double = 0
    var white: Double = 0
    var radius: CGFloat = 0
    var y: CGFloat = 0
    /// How much of the live canvas's own sheet shadow it wears (`SheetShadow`), 0...1.
    var sheet: Double = 0

    static let none = BoardShadow()
    static let card = BoardShadow(white: 0.22, radius: 34)          // OverviewCard, current
    static let screen = BoardShadow(white: 0.18, radius: 60)        // ScreeningView
    /// The live canvas's own sheet shadow, drawn the canvas's way, so the hand-over doesn't pop.
    static let sheet = BoardShadow(sheet: 1)

    func mix(_ other: BoardShadow, _ t: Double) -> BoardShadow {
        func l(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        return BoardShadow(black: l(black, other.black), white: l(white, other.white),
                           radius: CGFloat(l(radius, other.radius)), y: CGFloat(l(y, other.y)),
                           sheet: l(sheet, other.sheet))
    }
}

/// The live canvas's drop shadow (CanvasEngine), cast by a picture of the sheet standing in for
/// it: the same falloff, computed the same way, rather than a blur that only resembles it, so
/// the shadow doesn't jump when the canvas takes over. Sits behind a view of the sheet's size.
struct SheetShadow: View {
    var size: CGSize
    /// 0...1 of the canvas's own shadow.
    var amount: Double = 1

    var body: some View {
        let blur = CGFloat(CanvasEngine.sheetShadowBlur)
        let pad = blur * 2
        Rectangle()
            .frame(width: size.width + pad * 2, height: size.height + pad * 2)
            .colorEffect(ShaderLibrary.sheetShadow(.float4(pad, pad, size.width, size.height), .float(blur),
                                                   .float(Double(CanvasEngine.sheetShadow) * amount)))
            .allowsHitTesting(false)
    }
}

/// One flight: where the board starts, where it lands.
struct FlightSpec: Equatable {
    var id: Int
    var from: CGRect
    var to: CGRect
    var fromRadius: CGFloat
    var toRadius: CGFloat
    var fromShadow: BoardShadow = .none
    var toShadow: BoardShadow = .none
}

/// The picture in flight. Its position is computed every frame from a clock and the flight
/// spring in closed form, not from SwiftUI's animation of state, so it always moves smoothly from
/// its first frame; `begin` slides the chrome in the same instant (on the same spring), and
/// `land` fires once what is left of the motion is under half a point.
/// `target` is read every frame, so the picture lands exactly where the destination's own
/// picture is, even if that moved after the flight began (a grid still scrolling into place).
struct FlyingBoardView: View {
    let spec: FlightSpec
    let board: Board
    var target: () -> CGRect?
    var begin: () -> Void
    var land: () -> Void
    @State private var start: Date?

    var body: some View {
        // Built once, outside the per-frame closure: only the geometry changes each frame.
        let picture = BoardImage(board: board, maxPixel: 2048)
        let settle = FlightSpring.settleTime(for: spec)
        TimelineView(.animation) { context in
            let elapsed = start.map { context.date.timeIntervalSince($0) / FlightSpring.scale } ?? 0
            let t = elapsed >= settle ? 1 : FlightSpring.progress(elapsed)
            // The glow fades on the clock over the whole flight, not on the spring: the spring
            // is half-way within a tenth of a second, which makes a glow look switched on.
            let g = min(elapsed / settle, 1)
            let glow = 1 - (1 - g) * (1 - g) * (1 - g)      // ease out: builds early, settles soft
            picture.modifier(FlightFrame(spec: spec, to: target() ?? spec.to, t: t, glow: glow))
        }
        .allowsHitTesting(false)
        .onAppear {
            start = .now
            withAnimation(.flight) { begin() }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(settle * FlightSpring.scale))
                land()
            }
        }
    }
}

/// The one spring every mode change rides: quick and snappy with a touch of overshoot, like
/// Apple's `.snappy`. The flying picture evaluates it in closed form; the chrome animates with
/// `Animation.flight`, built from the same `Spring`, so the two never drift apart.
enum FlightSpring {
    /// `-slowFlight` on the command line slows every flight down 8× for inspecting frames.
    static let scale: Double = ProcessInfo.processInfo.arguments.contains("-slowFlight") ? 8 : 1
    static let spring = SwiftUI.Spring(duration: 0.4, bounce: 0.15)

    static func progress(_ t: Double) -> Double {
        spring.value(target: 1.0, time: max(t, 0))
    }

    /// When the picture is within half a point of where it lands (from the spring's decay
    /// envelope and how far this flight travels), so the hand-over to the real view is invisible
    /// without holding input back longer than needed.
    static func settleTime(for spec: FlightSpec) -> Double {
        let travel = max(abs(spec.to.minX - spec.from.minX), abs(spec.to.minY - spec.from.minY),
                         abs(spec.to.maxX - spec.from.maxX), abs(spec.to.maxY - spec.from.maxY), 1)
        let zeta = spring.dampingRatio
        let omega = 2 * Double.pi / spring.response
        let k = 1 / max(1 - zeta * zeta, 0.01).squareRoot()
        return max(log(k * Double(travel) / 0.5) / (zeta * omega), spring.duration)
    }
}

/// Places its content along the flight at progress `t`.
struct FlightFrame: ViewModifier {
    var spec: FlightSpec
    /// Where it lands, as measured this frame.
    var to: CGRect
    var t: Double
    /// How far the lighting has turned from the start's to the landing's, 0...1.
    var glow: Double

    func body(content: Content) -> some View {
        let rect = CGRect(x: lerp(spec.from.minX, to.minX), y: lerp(spec.from.minY, to.minY),
                          width: lerp(spec.from.width, to.width), height: lerp(spec.from.height, to.height))
        let shadow = spec.fromShadow.mix(spec.toShadow, min(max(glow, 0), 1))
        let radius = max(lerp(spec.fromRadius, spec.toRadius), 0)
        // One shadow, cast by a plain shape behind the picture: far cheaper per frame than
        // shadowing the image itself, which forces an offscreen pass over every pixel of it.
        let tone = shadow.black + shadow.white > 0 ? shadow.white / (shadow.black + shadow.white) : 0
        content
            .frame(width: rect.width, height: rect.height)
            .clipShape(.rect(cornerRadius: radius))
            .background {
                RoundedRectangle(cornerRadius: radius)
                    .fill(.white)
                    .shadow(color: Color(white: tone, opacity: max(shadow.black, shadow.white)),
                            radius: shadow.radius, y: shadow.y)
            }
            .background {
                if shadow.sheet > 0 { SheetShadow(size: rect.size, amount: shadow.sheet) }
            }
            .position(x: rect.midX, y: rect.midY)
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
}

/// Chrome that leaves by sliding all the way off its edge (past the safe area and its own
/// shadow), rather than `.move(edge:)`, which stops one view-height away — still on screen
/// for anything inset from the edge.
struct SlideOff: Transition {
    var edge: Edge
    var distance: CGFloat = 240

    func body(content: Content, phase: TransitionPhase) -> some View {
        let d = phase.isIdentity ? 0 : distance
        return content.offset(x: edge == .leading ? -d : edge == .trailing ? d : 0,
                              y: edge == .top ? -d : edge == .bottom ? d : 0)
    }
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
    /// The chrome's half of a flight: the same spring as the flying picture.
    static let flight: Animation = {
        let spring = Animation.spring(FlightSpring.spring)
        return FlightSpring.scale == 1 ? spring : spring.speed(1 / FlightSpring.scale)
    }()
}

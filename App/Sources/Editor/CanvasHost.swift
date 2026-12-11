import SwiftUI
import BrushEngine
import StoryboardKit

/// Pointer/Pencil hover state, kept separate so 120 Hz hover updates only redraw the ring.
@Observable
final class HoverState {
    var location: CGPoint?
    var zOffset: CGFloat = 0
    /// View points per working canvas pixel.
    var canvasScale: CGFloat = 1
    /// Working canvas px → view points.
    var canvasToView: CGAffineTransform = .identity
    /// The lasso being drawn, in canvas px.
    var lasso: [CGPoint]?
}

#if os(macOS)
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

struct CanvasHost: PlatformViewRepresentable {
    let session: ProjectSession
    let hover: HoverState
    var insets: EdgeInsets
    var selecting: Bool

    #if os(macOS)
    func makeNSView(context: Context) -> CanvasView { make() }
    func updateNSView(_ view: CanvasView, context: Context) { update(view) }
    static func dismantleNSView(_ view: CanvasView, coordinator: ()) { view.engine = nil }
    #else
    func makeUIView(context: Context) -> CanvasView { make() }
    func updateUIView(_ view: CanvasView, context: Context) { update(view) }
    #endif

    private var fitInsets: PlatformEdgeInsets {
        PlatformEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
    }

    private func make() -> CanvasView {
        let view = CanvasView()
        view.engine = session.engine
        view.maximumFrameRate = AppSettings.shared.drawingActiveFrameRate
        view.onUndo = { [session] in session.undo() }
        view.onRedo = { [session] in session.redo() }
        view.onPencilDoubleTap = { [session] in
            withAnimation(Theme.snap) { session.swapToPreviousTool() }
        }
        view.onStrokeActive = { [session] active in
            if session.isStroking != active { session.isStroking = active }
        }
        view.onPinchOut = { [session] in session.mode = .overview }
        view.onHover = { [hover] point, z in
            hover.location = point
            hover.zOffset = z
        }
        view.onViewportChange = { [hover] t in
            hover.canvasScale = sqrt(t.a * t.a + t.b * t.b)
            hover.canvasToView = t
        }
        view.onLassoChange = { [hover] points in hover.lasso = points }
        view.onSelectionChange = { [session] in session.refreshSelection() }
        view.inputMode = selecting ? .select : .draw
        view.viewportSpring = Theme.panelSpring
        view.fitInsets = fitInsets
        #if os(macOS)
        session.canvasView = view
        #endif
        return view
    }

    private func update(_ view: CanvasView) {
        view.fitInsets = fitInsets
        view.inputMode = selecting ? .select : .draw
        view.maximumFrameRate = AppSettings.shared.drawingActiveFrameRate
    }
}

/// A ring that previews the brush under a hovering Pencil or pointer.
struct HoverRing: View {
    let hover: HoverState
    @Environment(ProjectSession.self) private var session

    var body: some View {
        if let p = hover.location, !session.isStroking, !session.selecting, session.mode == .draw {
            // Exactly the mark a click leaves: the engine's own stamp size and the tip's visible
            // share of it, in view points (turned with the canvas). Its colored line's outer edge
            // is the mark's edge; the white halo sits outside it.
            let footprint = session.engine?.brushFootprint(tool: session.tool, size: session.settings.size) ?? .zero
            let t = hover.canvasToView
            let w = max(1, footprint.width * hover.canvasScale), h = max(1, footprint.height * hover.canvasScale)
            let color = session.tool == .eraser ? Color.gray : Color(rgb: (session.settings.color.r, session.settings.color.g, session.settings.color.b))
            ZStack {
                Ellipse().strokeBorder(.white.opacity(0.9), lineWidth: 2)
                    .frame(width: w + 4, height: h + 4)
                Ellipse().strokeBorder(color.opacity(0.95), lineWidth: 1)
                    .frame(width: w, height: h)
            }
            .rotationEffect(.radians(atan2(t.b, t.a)))
            .opacity(Double(max(0.35, 1 - hover.zOffset)))
            .position(p)
            // Only the part over the board shows: near its edge the ring slides in from
            // under the board's border instead of floating over the room.
            .mask(alignment: .topLeading) {
                let size = session.engine?.workingSize ?? (0, 0)
                Path(CGRect(x: 0, y: 0, width: size.0, height: size.1))
                    .applying(hover.canvasToView)
            }
            .allowsHitTesting(false)
        }
    }
}

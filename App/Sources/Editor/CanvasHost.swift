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

struct CanvasHost: UIViewRepresentable {
    let session: ProjectSession
    let hover: HoverState
    var insets: EdgeInsets
    var selecting: Bool

    func makeUIView(context: Context) -> CanvasView {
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
        view.fitInsets = UIEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
        return view
    }

    func updateUIView(_ view: CanvasView, context: Context) {
        let ui = UIEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
        if view.fitInsets != ui { view.fitInsets = ui }
        view.inputMode = selecting ? .select : .draw
        view.maximumFrameRate = AppSettings.shared.drawingActiveFrameRate
    }
}

/// A ring that previews the brush under a hovering Pencil or pointer.
struct HoverRing: View {
    let hover: HoverState
    @Environment(ProjectSession.self) private var session

    var body: some View {
        if let p = hover.location, !session.isStroking, !session.selecting {
            let preset = Double(CanvasEngine.workingScale)
            let diameter = max(6, session.settings.size * preset * hover.canvasScale * 0.85)
            let color = session.tool == .eraser ? Color.gray : Color(rgb: (session.settings.color.r, session.settings.color.g, session.settings.color.b))
            ZStack {
                Circle().strokeBorder(.white.opacity(0.9), lineWidth: 2.5)
                Circle().strokeBorder(color.opacity(0.9), lineWidth: 1.2)
            }
            .frame(width: diameter, height: diameter)
            .opacity(Double(max(0.35, 1 - hover.zOffset)))
            .position(p)
            .allowsHitTesting(false)
        }
    }
}

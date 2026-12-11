#if os(macOS)
import SwiftUI
import AppKit
import RealityKit
import simd
import ShotKit

/// The RealityKit view, taking the Mac's pointer and trackpad directly rather than through
/// gesture recognizers, so every event (and its modifier keys) arrives.
final class SGMacARView: ARView {
    weak var input: SGViewportInput?

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private func point(_ e: NSEvent) -> CGPoint {
        // RealityKit's hit tests and projections use top-left view points, as on iPad.
        let p = convert(e.locationInWindow, from: nil)
        return isFlipped ? p : CGPoint(x: p.x, y: bounds.height - p.y)
    }

    override func mouseDown(with event: NSEvent) { input?.mouseDown(point(event), event) }
    override func mouseDragged(with event: NSEvent) { input?.mouseDragged(point(event), event) }
    override func mouseUp(with event: NSEvent) { input?.mouseUp(point(event), event) }
    override func rightMouseDown(with event: NSEvent) { input?.truckBegan(point(event)) }
    override func rightMouseDragged(with event: NSEvent) { input?.truck(point(event)) }
    override func rightMouseUp(with event: NSEvent) { input?.truckEnded() }
    override func otherMouseDown(with event: NSEvent) { input?.truckBegan(point(event)) }
    override func otherMouseDragged(with event: NSEvent) { input?.truck(point(event)) }
    override func otherMouseUp(with event: NSEvent) { input?.truckEnded() }
    override func scrollWheel(with event: NSEvent) { input?.scroll(event) }
    override func magnify(with event: NSEvent) { input?.magnify(event) }
    override func rotate(with event: NSEvent) { input?.rotate(event, at: point(event)) }
    override func smartMagnify(with event: NSEvent) {}

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    // MARK: hover

    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        input?.hover(isUncovered(event) ? point(event) : nil)
    }

    override func mouseExited(with event: NSEvent) { input?.hover(nil) }

    /// Over the view itself, not a handle, panel or the title bar above it (the tracking area
    /// reports moves under those too).
    private func isUncovered(_ event: NSEvent) -> Bool {
        guard let frame = window?.contentView?.superview else { return true }
        let hit = frame.hitTest(frame.convert(event.locationInWindow, from: nil))
        return hit === self || hit?.isDescendant(of: self) == true
    }
}

/// Turns the Mac's pointer and trackpad into Shot Generator edits:
///
/// - Click: select (⇧- or ⌘-click adds or removes). Click empty space to deselect.
/// - Drag: look around. Dragging an object that is already selected slides it on the floor.
/// - ⌥-drag: orbit around what the camera sees, or turn the selection.
/// - Right- or middle-drag: truck and pedestal the camera.
/// - Scroll: dolly in and out (sideways scroll trucks). Pinch dollies too; twist turns.
@MainActor
final class SGViewportInput {
    let model: ShotGeneratorModel
    private var viewport: SGViewport { model.viewport }

    private var down: CGPoint?
    private var last: CGPoint = .zero
    private var moved = false
    private var orbiting = false
    private var dragIDs: Set<String> = []
    private var dragLast: SIMD3<Float>?
    private var dragHeight: Float = 0
    private var orbitCenter: SIMD3<Float>?
    private var truckLast: CGPoint?

    init(model: ShotGeneratorModel) { self.model = model }

    private func pick(_ p: CGPoint) -> SGObject? { model.pickable(at: p) }

    /// The pointer moved with no button down (`nil`: it left, or something covers the view).
    func hover(_ p: CGPoint?) {
        guard down == nil, truckLast == nil else { return }
        model.hover(at: p)
    }

    private var height: CGFloat { max(viewport.arView.bounds.height, 1) }

    func mouseDown(_ p: CGPoint, _ event: NSEvent) {
        model.hover(at: nil)    // a press: the outline goes, whether it becomes a click or a drag
        down = p
        last = p
        moved = false
        orbiting = event.modifierFlags.contains(.option)
        dragIDs = []
        if orbiting {
            if model.selection.isEmpty { orbitCenter = viewCenterOnGround() }
            return
        }
        if let o = pick(p), model.selection.contains(o.id), o.type != .attachable,
           !event.modifierFlags.contains(.shift), !event.modifierFlags.contains(.command) {
            dragIDs = model.selection
            dragHeight = o.type == .light || o.type == .camera ? Float(o.z) : (viewport.surfacePoint(at: p)?.y ?? 0)
            dragLast = viewport.groundPoint(p, height: dragHeight) ?? viewport.groundPoint(p, height: Float(o.z))
            NSCursor.closedHand.push()
        }
    }

    func mouseDragged(_ p: CGPoint, _ event: NSEvent) {
        guard let start = down else { return }
        if !moved, hypot(p.x - start.x, p.y - start.y) < 2 { return }
        moved = true
        let dx = p.x - last.x, dy = p.y - last.y
        defer { last = p }
        if orbiting {
            let d = Double(dx) * .pi / Double(height)
            if !model.selection.isEmpty { model.rotate(model.selection, by: d) }
            else if let c = orbitCenter { model.orbit(around: c, dYaw: d) }
            return
        }
        if !dragIDs.isEmpty, let lastPoint = dragLast {
            guard let now = viewport.groundPoint(p, height: dragHeight) else { return }
            var d = now - lastPoint
            let maxStep: Float = 0.5
            if simd_length(d) > maxStep { d = simd_normalize(d) * maxStep }
            model.move(dragIDs, by: SIMD2(Double(d.x), Double(d.z)), coalesce: "drag")
            dragLast = now
            return
        }
        // Grabbing the world: drag right turns the camera left, like moving a photo.
        let perPoint = Double(viewport.liveFieldOfView) / Double(height)
        model.look(dYaw: Double(dx) * perPoint, dTilt: Double(dy) * perPoint)
    }

    func mouseUp(_ p: CGPoint, _ event: NSEvent) {
        defer {
            if !dragIDs.isEmpty { NSCursor.pop() }
            down = nil; dragIDs = []; dragLast = nil; orbitCenter = nil; orbiting = false
            model.endCoalescing()
            model.hover(at: p)
        }
        guard !moved else { return }
        // A click: select.
        let toggle = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        if let o = pick(p) {
            if toggle {
                if model.selection.contains(o.id) { model.selection.remove(o.id) } else { model.selection.insert(o.id) }
            } else {
                model.selection = [o.id]
            }
        } else if !toggle {
            model.selection = []
        }
    }

    func truckBegan(_ p: CGPoint) {
        model.hover(at: nil)
        truckLast = p
        NSCursor.closedHand.push()
    }

    func truck(_ p: CGPoint) {
        guard let l = truckLast else { return }
        model.moveCamera(right: -Double(p.x - l.x) * 0.008, up: Double(p.y - l.y) * 0.008, forward: 0, coalesce: "truck")
        truckLast = p
    }

    func truckEnded() {
        guard truckLast != nil else { return }
        truckLast = nil
        NSCursor.pop()
        model.endCoalescing()
    }

    func scroll(_ e: NSEvent) {
        let k: Double = e.hasPreciseScrollingDeltas ? 1 : 8
        let dy = Double(e.scrollingDeltaY) * k, dx = Double(e.scrollingDeltaX) * k
        if e.modifierFlags.contains(.shift) || e.modifierFlags.contains(.option) {
            model.moveCamera(right: -dx * 0.008, up: dy * 0.008, forward: 0, coalesce: "truck")
        } else {
            model.moveCamera(right: -dx * 0.006, up: 0, forward: dy * 0.01, coalesce: "dolly")
        }
        if e.phase == .ended || e.momentumPhase == .ended || (!e.hasPreciseScrollingDeltas) { model.endCoalescing() }
    }

    func magnify(_ e: NSEvent) {
        model.moveCamera(right: 0, up: 0, forward: Double(e.magnification) * 4, coalesce: "dolly")
        if e.phase == .ended || e.phase == .cancelled { model.endCoalescing() }
    }

    func rotate(_ e: NSEvent, at p: CGPoint) {
        if e.phase == .began, model.selection.isEmpty { orbitCenter = viewCenterOnGround() }
        let d = Double(e.rotation) * .pi / 180
        if !model.selection.isEmpty { model.rotate(model.selection, by: d) }
        else if let c = orbitCenter { model.orbit(around: c, dYaw: d) }
        if e.phase == .ended || e.phase == .cancelled {
            orbitCenter = nil
            model.endCoalescing()
        }
    }

    private func viewCenterOnGround() -> SIMD3<Float>? {
        let b = viewport.arView.bounds
        let center = CGPoint(x: b.midX, y: b.midY)
        return viewport.groundPoint(center) ?? viewport.groundPoint(CGPoint(x: center.x, y: b.maxY - 10))
    }
}

struct SGViewportView: NSViewRepresentable {
    let model: ShotGeneratorModel
    var shot: CGRect
    var canvas: CGSize

    func makeCoordinator() -> SGViewportInput { SGViewportInput(model: model) }

    func makeNSView(context: Context) -> ARView {
        let view: ARView = model.viewport.arView
        (view as? SGMacARView)?.input = context.coordinator
        model.viewport.frameShot(shot, in: canvas)
        return view
    }

    func updateNSView(_ view: ARView, context: Context) {
        (view as? SGMacARView)?.input = context.coordinator
        model.viewport.frameShot(shot, in: canvas)
    }
}
#endif

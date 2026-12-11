import SwiftUI
import RealityKit
import simd
import ShotKit

/// Hosts the RealityKit view and turns touches into Shot Generator edits:
///
/// - Tap: select (tap empty space to deselect).
/// - Drag: look around (pan / tilt). Dragging an object that is already selected slides it
///   across the floor instead, so moving something takes a tap first and a drag can't grab
///   things by accident.
/// - Two-finger drag: truck and pedestal the camera. Pinch: dolly in and out.
/// - Twist: turn the selection; with nothing selected, orbit the camera around what it sees.
#if os(iOS)
struct SGViewportView: UIViewRepresentable {
    let model: ShotGeneratorModel
    /// The camera's frame inside this view, and the view's size: the view runs on past the
    /// shot to fill the screen (see `SGViewport.frameShot`).
    var shot: CGRect
    var canvas: CGSize

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> ARView {
        let view: ARView = model.viewport.arView
        view.gestureRecognizers?.forEach(view.removeGestureRecognizer)
        let c = context.coordinator

        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        let pan2 = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan2(_:)))
        pan2.minimumNumberOfTouches = 2
        pan2.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch(_:)))
        let rotate = UIRotationGestureRecognizer(target: c, action: #selector(Coordinator.rotate(_:)))
        let hover = UIHoverGestureRecognizer(target: c, action: #selector(Coordinator.hover(_:)))
        let scroll = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.scroll(_:)))
        scroll.allowedScrollTypesMask = .continuous
        scroll.allowedTouchTypes = []
        for g in [tap, pan, pan2, pinch, rotate, hover, scroll] as [UIGestureRecognizer] {
            g.delegate = c
            view.addGestureRecognizer(g)
        }
        model.viewport.frameShot(shot, in: canvas)
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {
        model.viewport.frameShot(shot, in: canvas)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let model: ShotGeneratorModel
        private var dragIDs: Set<String> = []
        private var dragLast: SIMD3<Float>?
        private var dragHeight: Float = 0
        private var lastPan = CGPoint.zero
        private var lastPan2 = CGPoint.zero
        private var lastScale: CGFloat = 1
        private var lastRotation: CGFloat = 0
        private var orbitCenter: SIMD3<Float>?

        init(model: ShotGeneratorModel) { self.model = model }

        private var viewport: SGViewport { model.viewport }

        /// The object (or its group) a point lands on. Locked ones can't be picked here, only
        /// from the scene list.
        private func pick(_ p: CGPoint) -> SGObject? { model.pickable(at: p) }

        @objc func tap(_ g: UITapGestureRecognizer) {
            let p = g.location(in: g.view)
            let shift = g.modifierFlags.contains(.shift) || g.modifierFlags.contains(.command)
            if let o = pick(p) {
                if shift {
                    if model.selection.contains(o.id) { model.selection.remove(o.id) } else { model.selection.insert(o.id) }
                } else {
                    model.selection = [o.id]
                }
            } else if !shift {
                model.selection = []
            }
        }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            let p = g.location(in: g.view)
            switch g.state {
            case .began:
                model.hover(at: nil)    // dragging, not selecting
                lastPan = g.translation(in: g.view)
                let start = CGPoint(x: p.x - lastPan.x, y: p.y - lastPan.y)
                if let o = pick(start), model.selection.contains(o.id), !o.locked, o.type != .attachable {
                    dragIDs = model.selection
                    // Slide on a level plane through the point the finger grabbed, so the object
                    // stays under the finger (the floor can be far off when the feet are out of
                    // frame and the camera is nearly level). Lights and cameras use their height.
                    if o.type == .light || o.type == .camera {
                        dragHeight = Float(o.z)
                    } else {
                        dragHeight = viewport.surfacePoint(at: start)?.y ?? 0
                    }
                    dragLast = viewport.groundPoint(start, height: dragHeight) ?? viewport.groundPoint(start, height: Float(o.z))
                } else {
                    dragIDs = []
                }
            case .changed:
                let t = g.translation(in: g.view)
                if !dragIDs.isEmpty, let last = dragLast {
                    guard let now = viewport.groundPoint(p, height: dragHeight) else { return }
                    var d = now - last
                    // Near the horizon a few points can mean many metres; keep each step sane.
                    let maxStep: Float = 0.5
                    if simd_length(d) > maxStep { d = simd_normalize(d) * maxStep }
                    // Ground deltas in desktop coordinates: x → x, Y-up z → y.
                    model.move(dragIDs, by: SIMD2(Double(d.x), Double(d.z)), coalesce: "drag")
                    dragLast = now
                } else {
                    let dx = t.x - lastPan.x, dy = t.y - lastPan.y
                    // Grabbing the world: drag right turns the camera left, like moving a photo.
                    let perPoint = Double(viewport.liveFieldOfView) / Double(max(g.view?.bounds.height ?? 600, 1))
                    model.look(dYaw: Double(dx) * perPoint, dTilt: Double(dy) * perPoint)
                }
                lastPan = t
            default:
                dragIDs = []; dragLast = nil
                model.endCoalescing()
            }
        }

        @objc func pan2(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began:
                lastPan2 = g.translation(in: g.view)
            case .changed:
                let t = g.translation(in: g.view)
                let dx = Double(t.x - lastPan2.x), dy = Double(t.y - lastPan2.y)
                lastPan2 = t
                model.moveCamera(right: -dx * 0.008, up: dy * 0.008, forward: 0)
            default:
                model.endCoalescing()
            }
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began:
                lastScale = 1
            case .changed:
                let d = Double(g.scale / lastScale)
                lastScale = g.scale
                model.moveCamera(right: 0, up: 0, forward: (d - 1) * 4, coalesce: "dolly")
            default:
                model.endCoalescing()
            }
        }

        @objc func rotate(_ g: UIRotationGestureRecognizer) {
            switch g.state {
            case .began:
                lastRotation = 0
                if model.selection.isEmpty, let view = g.view {
                    let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
                    orbitCenter = viewport.groundPoint(center) ?? viewport.groundPoint(CGPoint(x: center.x, y: view.bounds.maxY - 10))
                }
            case .changed:
                let d = Double(g.rotation - lastRotation)
                lastRotation = g.rotation
                if !model.selection.isEmpty {
                    model.rotate(model.selection, by: -d)
                } else if let c = orbitCenter {
                    model.orbit(around: c, dYaw: -d)
                }
            default:
                orbitCenter = nil
                model.endCoalescing()
            }
        }

        /// Trackpad / mouse wheel: scroll dollies, like the desktop.
        @objc func scroll(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began: lastPan = .zero
            case .changed:
                let t = g.translation(in: g.view)
                let dy = Double(t.y - lastPan.y), dx = Double(t.x - lastPan.x)
                lastPan = t
                model.moveCamera(right: -dx * 0.006, up: 0, forward: dy * 0.01, coalesce: "dolly")
            default: model.endCoalescing()
            }
        }

        /// A trackpad or mouse pointer: outline what a click would select.
        @objc func hover(_ g: UIHoverGestureRecognizer) {
            switch g.state {
            case .began, .changed: model.hover(at: g.location(in: g.view))
            default: model.hover(at: nil)
            }
        }

        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
            let pairs: [(AnyClass, AnyClass)] = [
                (UIPinchGestureRecognizer.self, UIRotationGestureRecognizer.self),
                (UIPinchGestureRecognizer.self, UIPanGestureRecognizer.self),
                (UIRotationGestureRecognizer.self, UIPanGestureRecognizer.self),
            ]
            return pairs.contains { (a.isKind(of: $0.0) && b.isKind(of: $0.1)) || (a.isKind(of: $0.1) && b.isKind(of: $0.0)) }
                && !(a is UIPanGestureRecognizer && (a as! UIPanGestureRecognizer).maximumNumberOfTouches == 1)
                && !(b is UIPanGestureRecognizer && (b as! UIPanGestureRecognizer).maximumNumberOfTouches == 1)
        }
    }
}

#endif

extension ShotGeneratorModel {
    /// The object (or its group) a click at a point would select. Locked ones can't be picked
    /// in the view, only from the scene list.
    func pickable(at p: CGPoint) -> SGObject? {
        guard let id = viewport.object(at: p), let o = scene[id], !o.locked else { return nil }
        if let g = o.group, let group = scene[g] { return group.locked ? nil : group }
        return o
    }

    /// Outlines what a click at the pointer would select (a whole group together), or
    /// nothing with `nil`: the pointer left, or a press or drag began.
    func hover(at p: CGPoint?) {
        guard let p, let o = pickable(at: p) else { viewport.setHovered([]); return }
        var ids: Set<String> = [o.id]
        if o.type == .group { ids.formUnion(scene.all.filter { $0.group == o.id }.map(\.id)) }
        viewport.setHovered(ids)
    }
}

/// Draggable joint handles over the selected character (inverse kinematics), plus a tap to
/// pick a bone for fine rotation in the inspector.
struct SGPoseHandlesView: View {
    @Environment(ShotGeneratorModel.self) private var model
    @Environment(\.sgShotFrame) private var shotFrame
    @State private var active: String?
    /// The joint under a pointer: its knob darkens a touch to show it can be grabbed.
    @State private var hoveredJoint: String?
    @State private var plane: (point: SIMD3<Float>, normal: SIMD3<Float>)?

    var body: some View {
        let _ = model.frameRevision
        let _ = shotFrame
        if model.posing, let c = model.selected, c.type == .character, !c.locked {
            ZStack {
                // The rotation rings sit under the dots, so a joint's dot still drags it by IK.
                if let bone = model.selectedBone, active == nil {
                    SGBoneRings(character: c.id, bone: bone)
                }
                ForEach(SGPoseHandle.all) { handle in
                    if let world = model.jointWorld(handle.bone, of: c.id), let p = model.viewport.project(world) {
                        let isBone = model.selectedBone == handle.bone || active == handle.bone
                        Circle()
                            .fill(isBone ? Theme.tally : Color.white.opacity(0.9))
                            .overlay(Circle().stroke(Color.black.opacity(0.45), lineWidth: 1))
                            .frame(width: handleSize(handle), height: handleSize(handle))
                            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                            .brightness(hoveredJoint == handle.bone && active == nil ? -0.18 : 0)
                            .animation(.easeOut(duration: 0.12), value: hoveredJoint)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                            .onHover { inside in
                                if inside { hoveredJoint = handle.bone }
                                else if hoveredJoint == handle.bone { hoveredJoint = nil }
                            }
                            .position(p)
                            .onTapGesture { model.selectedBone = handle.bone }
                            .gesture(drag(handle, character: c.id, start: world))
                            .accessibilityLabel(handle.bone)
                    }
                }
            }
            .allowsHitTesting(true)
            // Moving only the camera re-runs this body but SwiftUI keeps the old dot positions;
            // a camera-keyed identity rebuilds the layer (the camera never moves mid IK drag).
            .id(cameraKey)
        }
    }

    private var cameraKey: String {
        guard let c = model.activeCamera else { return "" }
        let p = c.position
        return "\(c.id) \(p.x) \(p.y) \(p.z) \(c.yaw) \(c.tilt) \(c.roll) \(c.fov) \(shotFrame.width)"
    }

    private func handleSize(_ h: SGPoseHandle) -> CGFloat {
        h.bone.hasSuffix("Hand") || h.bone.hasSuffix("Foot") || h.bone == "Head" ? 16 : 12
    }

    private func drag(_ handle: SGPoseHandle, character: String, start: SIMD3<Float>) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                if active != handle.bone {
                    active = handle.bone
                    model.selectedBone = handle.bone
                    let cam = model.activeCamera?.orientation.act(SIMD3<Float>(0, 0, -1)) ?? [0, 0, -1]
                    plane = (start, cam)
                }
                guard let plane, let ray = model.viewport.ray(through: v.location) else { return }
                let denom = simd_dot(ray.direction, plane.normal)
                guard abs(denom) > 1e-5 else { return }
                let t = simd_dot(plane.point - ray.origin, plane.normal) / denom
                guard t > 0 else { return }
                model.dragJoint(handle, of: character, to: ray.origin + ray.direction * t)
            }
            .onEnded { _ in
                active = nil; plane = nil
                model.endCoalescing()
            }
    }
}

import SwiftUI
import simd
import ShotKit

/// The desktop's bone rotation gizmo: three rings around the selected joint, one per local
/// axis (X red, Y green, Z blue), and an outer grey ring that turns the bone about the line of
/// sight. Drag along a ring to turn the bone about that axis. The half of each ring facing
/// away from the camera is drawn faint, as on the desktop.
struct SGBoneRings: View {
    @Environment(ShotGeneratorModel.self) private var model
    @Environment(\.sgShotFrame) private var shotFrame
    var character: String
    var bone: String
    @State private var drag: Drag?

    /// Radius of the axis rings on screen, and of the view ring.
    static let radius: CGFloat = 62
    static let viewRadius: CGFloat = 78
    /// How close to a ring a touch must start to grab it.
    static let grab: CGFloat = 22

    enum Ring: Int, CaseIterable { case x, y, z, view
        var color: Color {
            switch self {
            case .x: Color(red: 0.95, green: 0.25, blue: 0.25)
            case .y: Color(red: 0.3, green: 0.85, blue: 0.3)
            case .z: Color(red: 0.25, green: 0.5, blue: 1)
            case .view: Color(white: 0.85)
            }
        }
    }

    struct Drag {
        var ring: Ring
        var start: SIMD3<Double>
        var axis: SIMD3<Float>
        /// The screen direction that turns the bone forward (axis rings).
        var tangent: CGVector
        var lastPhi: Double
        var angle: Double = 0
    }

    /// One ring as drawn: its world axis and its outline on screen, front or back facing.
    struct Outline {
        var ring: Ring
        var axis: SIMD3<Float>
        var points: [(point: CGPoint, world: SIMD3<Float>, front: Bool)]
    }

    struct Layout {
        var center: CGPoint
        var centerWorld: SIMD3<Float>
        var worldRadius: Float
        var toCamera: SIMD3<Float>
        var outlines: [Outline]
    }

    var body: some View {
        let _ = model.frameRevision
        let _ = shotFrame
        if let layout = layout() {
            Canvas { ctx, _ in draw(layout, in: &ctx) }
                .overlay {
                    if let drag {
                        Text(String(format: "%+.0f°", drag.angle * 180 / .pi))
                            .font(Theme.mono(12, weight: .semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .glassEffect(.regular, in: .capsule)
                            .position(x: layout.center.x, y: layout.center.y - Self.viewRadius - 22)
                    }
                }
                .contentShape(annulus(layout.center))
                .gesture(gesture(layout))
                .accessibilityHidden(true)
        }
    }

    // MARK: shared with the object gizmo

    /// Screen points per metre at a world point, across the view (for constant-size gizmos).
    static func pointsPerMetre(at c: SIMD3<Float>, camera: SGObject, viewport: SGViewport) -> Float? {
        guard let p = viewport.project(c) else { return nil }
        let right = camera.orientation.act(SIMD3<Float>(1, 0, 0))
        guard let edge = viewport.project(c + right * 0.1) else { return nil }
        let px = Float(hypot(edge.x - p.x, edge.y - p.y)) / 0.1
        return px > 0.01 ? px : nil
    }

    /// Screen outlines of rings about `axes[ring]` through `c`, split into front and back.
    static func outlines(center c: SIMD3<Float>, axes: [SIMD3<Float>], rings: [Ring], radius r: Float,
                         toCamera: SIMD3<Float>, viewport: SGViewport) -> [Outline] {
        rings.map { ring in
            let k = ring.rawValue
            let b1 = axes[(k + 1) % 3], b2 = axes[(k + 2) % 3]
            var pts: [(point: CGPoint, world: SIMD3<Float>, front: Bool)] = []
            let n = 72
            for i in 0 ... n {
                let t = Float(i) / Float(n) * 2 * .pi
                let w = c + r * (cos(t) * b1 + sin(t) * b2)
                guard let p = viewport.project(w) else { continue }
                pts.append((p, w, simd_dot(w - c, toCamera) >= 0))
            }
            return Outline(ring: ring, axis: axes[k], points: pts)
        }
    }

    /// Draws ring outlines: back halves faint, then front halves. While one ring is active,
    /// the others step back so it reads clearly.
    static func stroke(_ outlines: [Outline], active: Ring?, in ctx: inout GraphicsContext) {
        for front in [false, true] {
            for o in outlines {
                var path = Path()
                for i in o.points.indices.dropFirst() {
                    let a = o.points[i - 1], b = o.points[i]
                    guard (a.front || b.front) == front else { continue }
                    path.move(to: a.point)
                    path.addLine(to: b.point)
                }
                let width: CGFloat = active == o.ring ? 4 : 2.5
                let dimmed = active != nil && active != o.ring
                let alpha = (front ? 1.0 : 0.28) * (dimmed ? 0.3 : 1)
                // A dark under-stroke keeps the rings readable over light and dark scenes.
                if front && !dimmed {
                    ctx.stroke(path, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: width + 2, lineCap: .round))
                }
                ctx.stroke(path, with: .color((active == o.ring ? Color.yellow : o.ring.color).opacity(alpha)),
                           style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
        }
    }

    /// The ring nearest a screen point within `grab`, preferring front halves, and the world
    /// point grabbed on it.
    static func nearestRing(_ p: CGPoint, in outlines: [Outline], within grab: CGFloat) -> (ring: Ring, world: SIMD3<Float>, distance: CGFloat)? {
        var best: (Ring, SIMD3<Float>, CGFloat)?
        for o in outlines {
            for s in o.points {
                let d = hypot(s.point.x - p.x, s.point.y - p.y) + (s.front ? 0 : 8)
                if d < (best?.2 ?? .infinity) { best = (o.ring, s.world, d) }
            }
        }
        guard let best, best.2 < grab else { return nil }
        return best
    }

    /// The screen direction that turns a ring forward at a grabbed point: turning about the
    /// axis moves the point along axis × radius.
    static func tangent(axis: SIMD3<Float>, grabbed: SIMD3<Float>, center: SIMD3<Float>, radius: Float, viewport: SGViewport) -> CGVector {
        let t = simd_normalize(simd_cross(axis, grabbed - center))
        guard let a = viewport.project(grabbed), let b = viewport.project(grabbed + t * radius * 0.25) else { return CGVector(dx: 1, dy: 0) }
        let dx = b.x - a.x, dy = b.y - a.y, len = hypot(dx, dy)
        return len > 0.5 ? CGVector(dx: dx / len, dy: dy / len) : CGVector(dx: 1, dy: 0)
    }

    // MARK: geometry

    private func layout() -> Layout? {
        let viewport = model.viewport
        guard let m = viewport.boneWorld(character: character, bone: bone),
              let cam = model.activeCamera else { return nil }
        let c = m.columns.3.xyz
        guard let center = viewport.project(c) else { return nil }
        // Keep the rings a constant size on screen, like the desktop's gizmo.
        guard let pxPerMetre = Self.pointsPerMetre(at: c, camera: cam, viewport: viewport) else { return nil }
        let r = Float(Self.radius) / pxPerMetre
        let toCamera = simd_normalize(cam.position - c)
        let u = m.upper3x3
        let axes = [u.columns.0, u.columns.1, u.columns.2].map { simd_normalize($0) }
        let outlines = Self.outlines(center: c, axes: axes, rings: [.x, .y, .z], radius: r, toCamera: toCamera, viewport: viewport)
        return Layout(center: center, centerWorld: c, worldRadius: r, toCamera: toCamera, outlines: outlines)
    }

    private func annulus(_ c: CGPoint) -> Path {
        var p = Path()
        let outer = Self.viewRadius + Self.grab
        let inner = Self.radius * 0.4
        p.addEllipse(in: CGRect(x: c.x - outer, y: c.y - outer, width: 2 * outer, height: 2 * outer))
        p.addEllipse(in: CGRect(x: c.x - inner, y: c.y - inner, width: 2 * inner, height: 2 * inner))
        return p.normalized(eoFill: true)
    }

    // MARK: drawing

    private func draw(_ layout: Layout, in ctx: inout GraphicsContext) {
        let activeRing = drag?.ring
        func color(_ ring: Ring) -> Color { activeRing == ring ? .yellow : ring.color }
        func width(_ ring: Ring) -> CGFloat { activeRing == ring ? 4 : 2.5 }

        // The view ring.
        let v = Self.viewRadius
        let c = layout.center
        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - v, y: c.y - v, width: 2 * v, height: 2 * v)),
                   with: .color(color(.view).opacity(activeRing == nil || activeRing == .view ? 0.9 : 0.35)),
                   lineWidth: width(.view))

        Self.stroke(layout.outlines, active: activeRing, in: &ctx)
    }

    // MARK: interaction

    /// The ring a touch at `p` grabs, and for an axis ring the grabbed point on it.
    private func pick(_ p: CGPoint, in layout: Layout) -> (Ring, SIMD3<Float>?)? {
        let axis = Self.nearestRing(p, in: layout.outlines, within: Self.grab)
        let dv = abs(hypot(p.x - layout.center.x, p.y - layout.center.y) - Self.viewRadius)
        if dv < Self.grab, dv < (axis?.distance ?? .infinity) { return (.view, nil) }
        return axis.map { ($0.ring, $0.world) }
    }

    private func phi(_ p: CGPoint, _ c: CGPoint) -> Double { atan2(Double(c.y - p.y), Double(p.x - c.x)) }

    private func gesture(_ layout: Layout) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { g in
                if drag == nil {
                    guard let c = model.scene[character], let (ring, grabbed) = pick(g.startLocation, in: layout) else { return }
                    let start = model.boneRotation(bone, of: c)
                    if ring == .view {
                        drag = Drag(ring: ring, start: start, axis: layout.toCamera, tangent: .zero,
                                    lastPhi: phi(g.startLocation, layout.center))
                    } else if let grabbed, let o = layout.outlines.first(where: { $0.ring == ring }) {
                        let tangent = Self.tangent(axis: o.axis, grabbed: grabbed, center: layout.centerWorld,
                                                   radius: layout.worldRadius, viewport: model.viewport)
                        drag = Drag(ring: ring, start: start, axis: o.axis, tangent: tangent, lastPhi: 0)
                    }
                    model.selectedBone = bone
                }
                guard var d = drag else { return }
                if d.ring == .view {
                    let now = phi(g.location, layout.center)
                    var delta = now - d.lastPhi
                    if delta > .pi { delta -= 2 * .pi } else if delta < -.pi { delta += 2 * .pi }
                    d.angle += delta
                    d.lastPhi = now
                } else {
                    let along = Double(g.translation.width * d.tangent.dx + g.translation.height * d.tangent.dy)
                    d.angle = along / Double(Self.radius)
                }
                drag = d
                model.turnBone(bone, of: character, from: d.start, worldAxis: d.axis, angle: Float(d.angle))
            }
            .onEnded { _ in
                drag = nil
                model.endCoalescing()
            }
    }
}

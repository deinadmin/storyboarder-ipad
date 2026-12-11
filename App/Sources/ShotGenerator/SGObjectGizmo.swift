import SwiftUI
import simd
import ShotKit

/// Move and rotate handles on the selected object, in the style of the joint rings: three
/// arrows along the world axes (X red, height green, depth blue) slide it, and three rings
/// about its own axes turn it. Characters and volumes only turn about the vertical, so they
/// get just the green ring. An arrow pointing almost straight at the camera is hidden, as on
/// the desktop, since it can't be dragged with any precision.
struct SGObjectGizmo: View {
    @Environment(ShotGeneratorModel.self) private var model
    @Environment(\.sgShotFrame) private var shotFrame
    @State private var drag: Drag?
    /// The ring or arrow under a pointer, drawn a little fainter to show it can be grabbed.
    @State private var hover: Handle?

    static let ringRadius: CGFloat = 64
    /// Arrows start just outside the rings and run to here.
    static let arrowStart: CGFloat = 76
    static let arrowEnd: CGFloat = 132
    static let grab: CGFloat = 22

    typealias Ring = SGBoneRings.Ring

    enum Handle: Equatable {
        case arrow(Int)
        case ring(Ring)
    }

    struct Arrow {
        var axis: Int
        var world: SIMD3<Float>
        var from: CGPoint
        var to: CGPoint
        /// Screen points per metre along the axis.
        var perMetre: CGVector
    }

    struct Drag {
        var handle: Handle
        var start: SGObject
        var axis: SIMD3<Float>
        var perMetre: CGVector = .zero
        var tangent: CGVector = .zero
        /// Metres moved so far, or radians turned.
        var amount: Double = 0
    }

    struct Layout {
        var id: String
        var center: CGPoint
        var centerWorld: SIMD3<Float>
        var worldRadius: Float
        var arrows: [Arrow]
        var outlines: [SGBoneRings.Outline]
    }

    static let axisColors: [Color] = [Ring.x.color, Ring.y.color, Ring.z.color]

    var body: some View {
        let _ = model.frameRevision
        let _ = shotFrame
        if let layout = layout() {
            Canvas { ctx, _ in draw(layout, in: &ctx) }
                .overlay {
                    if let drag {
                        Text(readout(drag))
                            .font(Theme.mono(12, weight: .semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .glassEffect(.regular, in: .capsule)
                            .position(x: layout.center.x, y: layout.center.y - Self.arrowEnd - 24)
                    }
                }
                .contentShape(hitShape(layout))
                .onContinuousHover { phase in
                    if case .active(let p) = phase, drag == nil { hover = pick(p, in: layout)?.0 } else { hover = nil }
                }
                .gesture(gesture(layout))
                .accessibilityHidden(true)
        }
    }

    private func readout(_ d: Drag) -> String {
        switch d.handle {
        case .arrow: String(format: "%+.2f m", d.amount)
        case .ring: String(format: "%+.0f°", d.amount * 180 / .pi)
        }
    }

    // MARK: geometry

    /// The object the gizmo is on: one unlocked object, not the camera being looked through,
    /// not a group or a prop riding on a character, and not a character whose joint is being
    /// turned (its joint rings take over).
    private var target: SGObject? {
        guard let o = model.selected, !o.locked, o.visible else { return nil }
        switch o.type {
        case .group, .attachable: return nil
        case .camera where o.id == model.scene.activeCamera: return nil
        case .character where model.posing && model.selectedBone != nil: return nil
        default: return o
        }
    }

    private func layout() -> Layout? {
        let viewport = model.viewport
        guard let o = target, let cam = model.activeCamera,
              let c = viewport.gizmoCenter(o.id), let center = viewport.project(c),
              let pxPerMetre = SGBoneRings.pointsPerMetre(at: c, camera: cam, viewport: viewport) else { return nil }
        let r = Float(Self.ringRadius) / pxPerMetre
        let toCamera = simd_normalize(cam.position - c)

        let arrows = Self.arrows(at: c, screen: center, pxPerMetre: pxPerMetre,
                                 from: Self.arrowStart, to: Self.arrowEnd, viewport: viewport)

        // Rings about the object's own axes.
        let q = o.orientation
        let axes = Self.worldAxes.map { q.act($0) }
        let rings: [Ring] = o.type == .character || o.type == .volume ? [.y] : [.x, .y, .z]
        let outlines = SGBoneRings.outlines(center: c, axes: axes, rings: rings, radius: r, toCamera: toCamera, viewport: viewport)
        return Layout(id: o.id, center: center, centerWorld: c, worldRadius: r, arrows: arrows, outlines: outlines)
    }

    /// Touches land only near the drawn rings and arrows; everywhere else, the middle of the
    /// object included, goes on to the viewport, so dragging the object still slides it across
    /// the floor. (A ring seen edge-on runs through the middle, so no fixed hole would do.)
    private func hitShape(_ layout: Layout) -> Path {
        var lines = Path()
        for o in layout.outlines {
            lines.addLines(o.points.map(\.point))
        }
        for a in layout.arrows {
            lines.move(to: a.from)
            lines.addLine(to: a.to)
        }
        return lines.strokedPath(StrokeStyle(lineWidth: 2 * Self.grab, lineCap: .round, lineJoin: .round))
    }

    static let worldAxes: [SIMD3<Float>] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]

    /// Arrows along the world axes from `start` to `end` points out from a world point,
    /// foreshortened like the desktop's. Shared with the joint rings.
    static func arrows(at c: SIMD3<Float>, screen center: CGPoint, pxPerMetre: Float,
                       from start: CGFloat, to end: CGFloat, viewport: SGViewport) -> [Arrow] {
        var arrows: [Arrow] = []
        for (k, a) in worldAxes.enumerated() {
            let lenWorld = Float(end) / pxPerMetre
            guard let tip = viewport.project(c + a * lenWorld) else { continue }
            let v = CGVector(dx: tip.x - center.x, dy: tip.y - center.y)
            let len = hypot(v.dx, v.dy)
            // Pointing at (or away from) the camera: too short to drag.
            guard len > end * 0.3 else { continue }
            let u = CGVector(dx: v.dx / len, dy: v.dy / len)
            let startLen = min(start, len * 0.6)
            arrows.append(Arrow(axis: k, world: a,
                                from: CGPoint(x: center.x + u.dx * startLen, y: center.y + u.dy * startLen),
                                to: tip,
                                perMetre: CGVector(dx: v.dx / CGFloat(lenWorld), dy: v.dy / CGFloat(lenWorld))))
        }
        return arrows
    }

    // MARK: drawing

    private func draw(_ layout: Layout, in ctx: inout GraphicsContext) {
        let active = drag?.handle
        var activeRing: Ring?
        if case .ring(let r) = active { activeRing = r }
        // Rings recede while an arrow is dragged, and the other way round.
        if case .arrow = active {
            for o in layout.outlines {
                Self.dim(o, in: &ctx)
            }
        } else {
            var hoverRing: Ring?
            if case .ring(let r) = hover { hoverRing = r }
            SGBoneRings.stroke(layout.outlines, active: activeRing, hovered: hoverRing, in: &ctx)
        }
        for a in layout.arrows {
            let isActive = active == .arrow(a.axis)
            let dimmed = active != nil && !isActive
            let color = isActive ? Color.yellow : Self.axisColors[a.axis]
            let hovered = active == nil && hover == .arrow(a.axis)
            Self.drawArrow(a, color: color.opacity(dimmed ? 0.3 : hovered ? SGBoneRings.hoverOpacity : 1),
                           width: isActive ? 4.5 : 3, shadow: !dimmed, in: &ctx)
        }
    }

    static func dim(_ o: SGBoneRings.Outline, in ctx: inout GraphicsContext) {
        var path = Path()
        path.addLines(o.points.map(\.point))
        ctx.stroke(path, with: .color(o.ring.color.opacity(0.2)), lineWidth: 2)
    }

    static func drawArrow(_ a: Arrow, color: Color, width: CGFloat, shadow: Bool, in ctx: inout GraphicsContext) {
        let dx = a.to.x - a.from.x, dy = a.to.y - a.from.y
        let len = max(hypot(dx, dy), 1)
        let u = CGVector(dx: dx / len, dy: dy / len), n = CGVector(dx: -u.dy, dy: u.dx)
        let head: CGFloat = 16, half: CGFloat = 7
        let base = CGPoint(x: a.to.x - u.dx * head, y: a.to.y - u.dy * head)
        var shaft = Path()
        shaft.move(to: a.from)
        shaft.addLine(to: base)
        var tip = Path()
        tip.move(to: a.to)
        tip.addLine(to: CGPoint(x: base.x + n.dx * half, y: base.y + n.dy * half))
        tip.addLine(to: CGPoint(x: base.x - n.dx * half, y: base.y - n.dy * half))
        tip.closeSubpath()
        if shadow {
            ctx.stroke(shaft, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: width + 2, lineCap: .round))
            ctx.stroke(tip, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        }
        ctx.stroke(shaft, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
        ctx.fill(tip, with: .color(color))
    }

    // MARK: interaction

    private func pick(_ p: CGPoint, in layout: Layout) -> (Handle, SIMD3<Float>?)? {
        var best: (Handle, SIMD3<Float>?, CGFloat)?
        for a in layout.arrows {
            let d = Self.distance(p, segment: a.from, a.to)
            if d < Self.grab, d < (best?.2 ?? .infinity) { best = (.arrow(a.axis), nil, d) }
        }
        if let r = SGBoneRings.nearestRing(p, in: layout.outlines, within: Self.grab), r.distance < (best?.2 ?? .infinity) {
            best = (.ring(r.ring), r.world, r.distance)
        }
        return best.map { ($0.0, $0.1) }
    }

    static func distance(_ p: CGPoint, segment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let l2 = dx * dx + dy * dy
        let t = l2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2)) : 0
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// A drag's share along an arrow, in metres.
    static func metres(_ translation: CGSize, perMetre v: CGVector) -> Double? {
        let l2 = Double(v.dx * v.dx + v.dy * v.dy)
        guard l2 > 1e-6 else { return nil }
        return Double(translation.width * v.dx + translation.height * v.dy) / l2
    }

    private func gesture(_ layout: Layout) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { g in
                hover = nil
                if drag == nil {
                    guard let o = model.scene[layout.id], let (handle, grabbed) = pick(g.startLocation, in: layout) else { return }
                    switch handle {
                    case .arrow(let k):
                        guard let a = layout.arrows.first(where: { $0.axis == k }) else { return }
                        drag = Drag(handle: handle, start: o, axis: a.world, perMetre: a.perMetre)
                    case .ring(let ring):
                        guard let grabbed, let outline = layout.outlines.first(where: { $0.ring == ring }) else { return }
                        let t = SGBoneRings.tangent(axis: outline.axis, grabbed: grabbed, center: layout.centerWorld,
                                                    radius: layout.worldRadius, viewport: model.viewport)
                        drag = Drag(handle: handle, start: o, axis: outline.axis, tangent: t)
                    }
                }
                guard var d = drag else { return }
                switch d.handle {
                case .arrow:
                    guard let metres = Self.metres(g.translation, perMetre: d.perMetre) else { return }
                    let step = metres - d.amount
                    d.amount = metres
                    drag = d
                    model.translate(layout.id, by: d.axis * Float(step))
                case .ring:
                    d.amount = Double(g.translation.width * d.tangent.dx + g.translation.height * d.tangent.dy) / Double(Self.ringRadius)
                    drag = d
                    model.turn(layout.id, from: d.start, worldAxis: d.axis, angle: Float(d.amount))
                }
            }
            .onEnded { _ in
                drag = nil
                model.endCoalescing()
            }
    }
}

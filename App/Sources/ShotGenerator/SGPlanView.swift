import SwiftUI
import simd
import ShotKit

/// Maps between the scene's ground plane (desktop x/y, metres) and a 2D view.
struct SGPlanMapping {
    var center: SIMD2<Double>
    /// Points per metre.
    var scale: Double
    var size: CGSize

    func point(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: size.width / 2 + (x - center.x) * scale, y: size.height / 2 + (y - center.y) * scale)
    }

    func ground(_ p: CGPoint) -> SIMD2<Double> {
        SIMD2(center.x + (p.x - size.width / 2) / scale, center.y + (p.y - size.height / 2) / scale)
    }

    /// Fits all objects (and the active camera) with a margin.
    static func fit(_ scene: SGScene, size: CGSize) -> SGPlanMapping {
        let pts = scene.all.filter { $0.type != .attachable && $0.type != .group }.map { SIMD2($0.x, $0.y) }
        guard let first = pts.first else { return SGPlanMapping(center: .zero, scale: 30, size: size) }
        var lo = first, hi = first
        for p in pts { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let span = max(hi.x - lo.x, hi.y - lo.y, 4) * 1.35
        return SGPlanMapping(center: (lo + hi) / 2, scale: min(size.width, size.height) / span, size: size)
    }
}

/// Draws the plan: grid, objects, characters with facing, lights and camera frusta.
enum SGPlanDrawing {
    static func draw(_ ctx: inout GraphicsContext, scene: SGScene, map: SGPlanMapping, selection: Set<String>,
                     names: (SGObject) -> String, dark: Bool, aspect: Double, labels: Bool) {
        let ink = dark ? Color.white : Color.black
        // Grid every metre, darker every 5.
        let size = map.size
        let topLeft = map.ground(.zero), bottomRight = map.ground(CGPoint(x: size.width, y: size.height))
        var grid = Path(), major = Path()
        for x in Int(floor(topLeft.x)) ... Int(ceil(bottomRight.x)) {
            let p = map.point(Double(x), 0).x
            let line = [CGPoint(x: p, y: 0), CGPoint(x: p, y: size.height)]
            if x % 5 == 0 { major.addLines(line) } else { grid.addLines(line) }
        }
        for y in Int(floor(topLeft.y)) ... Int(ceil(bottomRight.y)) {
            let p = map.point(0, Double(y)).y
            let line = [CGPoint(x: 0, y: p), CGPoint(x: size.width, y: p)]
            if y % 5 == 0 { major.addLines(line) } else { grid.addLines(line) }
        }
        if map.scale > 6 { ctx.stroke(grid, with: .color(ink.opacity(0.06)), lineWidth: 0.5) }
        ctx.stroke(major, with: .color(ink.opacity(0.14)), lineWidth: 0.75)

        if scene.world.roomVisible {
            let w = scene.world.roomWidth, l = scene.world.roomLength
            let r = CGRect(origin: map.point(-w / 2, -l / 2), size: CGSize(width: w * map.scale, height: l * map.scale))
            ctx.stroke(Path(r), with: .color(ink.opacity(0.4)), lineWidth: 1.5)
        }

        for o in scene.all where o.visible {
            let sel = selection.contains(o.id)
            let accent = sel ? Theme.tally : ink
            let c = map.point(o.x, o.y)
            // Desktop yaw turns counter-clockwise seen from above; screen y points to +y.
            func rotated(_ dx: Double, _ dy: Double) -> CGPoint {
                let a = -o.yaw
                return CGPoint(x: c.x + (dx * cos(a) - dy * sin(a)) * map.scale, y: c.y + (dx * sin(a) + dy * cos(a)) * map.scale)
            }
            switch o.type {
            case .camera:
                let active = o.id == scene.activeCamera
                let hfov = 2 * atan(tan(o.fov * .pi / 360) * aspect)
                let reach = 3.0
                var wedge = Path()
                wedge.move(to: c)
                wedge.addLine(to: rotated(-sin(hfov / 2) * reach, -cos(hfov / 2) * reach))
                wedge.addLine(to: rotated(sin(hfov / 2) * reach, -cos(hfov / 2) * reach))
                wedge.closeSubpath()
                let color = active ? Theme.tally : ink.opacity(0.6)
                ctx.fill(wedge, with: .color(color.opacity(active ? 0.16 : 0.06)))
                ctx.stroke(wedge, with: .color(color.opacity(0.8)), lineWidth: active ? 1.5 : 1)
                var body = Path()
                body.addLines([rotated(-0.12, -0.05), rotated(0.12, -0.05), rotated(0.12, 0.2), rotated(-0.12, 0.2)])
                body.closeSubpath()
                ctx.fill(body, with: .color(sel ? Theme.tally : color))
            case .character:
                let r = max(0.22 * map.scale, 5)
                let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                ctx.fill(circle, with: .color(sel ? Theme.tally : ink.opacity(0.75)))
                // Characters face +y (toward a default camera).
                var nose = Path()
                nose.move(to: rotated(-0.12, 0.12)); nose.addLine(to: rotated(0, 0.4)); nose.addLine(to: rotated(0.12, 0.12))
                ctx.stroke(nose, with: .color(sel ? Theme.tally : ink.opacity(0.75)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            case .object, .volume:
                let w = o.width / 2, d = o.depth / 2
                var rect = Path()
                rect.addLines([rotated(-w, -d), rotated(w, -d), rotated(w, d), rotated(-w, d)])
                rect.closeSubpath()
                ctx.fill(rect, with: .color(accent.opacity(o.type == .volume ? 0.06 : 0.18)))
                ctx.stroke(rect, with: .color(accent.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: o.type == .volume ? [3, 3] : []))
            case .image:
                let w = o.height / 2
                var line = Path()
                line.move(to: rotated(-w, 0)); line.addLine(to: rotated(w, 0))
                ctx.stroke(line, with: .color(accent.opacity(0.8)), lineWidth: 3)
            case .light:
                let r = 6.0
                let purple = Color(red: 0.55, green: 0.47, blue: 0.95)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(sel ? Theme.tally : purple))
                var beam = Path()
                beam.move(to: c); beam.addLine(to: rotated(0, -0.6 * max(0.2, sin(o.tilt + .pi / 2))))
                ctx.stroke(beam, with: .color(purple.opacity(0.7)), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
            case .group, .attachable:
                continue
            }
            if labels && (o.type == .character || sel) {
                ctx.draw(Text(names(o)).font(.system(size: 10, weight: .medium)).foregroundStyle(ink.opacity(0.65)),
                         at: CGPoint(x: c.x, y: c.y + max(0.22 * map.scale, 5) + 9))
            }
        }
    }
}

/// The interactive top-down map: drag objects and the camera, pan and zoom the map.
struct SGPlanView: View {
    @Environment(ShotGeneratorModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var map: SGPlanMapping?
    @State private var dragging: (ids: Set<String>, last: SIMD2<Double>)?
    @State private var panStart: SIMD2<Double>?
    @State private var zoomStart: Double?

    var body: some View {
        GeometryReader { geo in
            let mapping = currentMap(geo.size)
            Canvas { ctx, _ in
                SGPlanDrawing.draw(&ctx, scene: model.scene, map: mapping, selection: model.selection,
                                   names: model.displayName, dark: scheme == .dark, aspect: model.aspect, labels: true)
            }
            .contentShape(Rectangle())
            .gesture(drag(mapping))
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { v in
                        if zoomStart == nil { zoomStart = mapping.scale }
                        map = SGPlanMapping(center: mapping.center, scale: max(4, min(200, zoomStart! * v.magnification)), size: geo.size)
                    }
                    .onEnded { _ in zoomStart = nil }
            )
            .onTapGesture { location in
                if let id = hit(location, mapping) {
                    model.selection = [id]
                } else {
                    model.selection = []
                }
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    withAnimation(Theme.snap) { map = SGPlanMapping.fit(model.scene, size: geo.size) }
                } label: {
                    Image(systemName: "scope").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(8)
                .accessibilityLabel("Fit Map")
            }
        }
    }

    private func currentMap(_ size: CGSize) -> SGPlanMapping {
        var m = map ?? SGPlanMapping.fit(model.scene, size: size)
        m.size = size
        return m
    }

    private func hit(_ p: CGPoint, _ map: SGPlanMapping) -> String? {
        // Locked objects (or ones in a locked group) are picked only from the scene list.
        let candidates = model.scene.all.filter {
            $0.visible && !$0.locked && $0.type != .group && $0.type != .attachable
                && !($0.group.flatMap { model.scene[$0]?.locked } ?? false)
        }
        let g = map.ground(p)
        let tolerance = max(0.35, 14 / map.scale)
        return candidates
            .map { o -> (String, Double) in
                let local = SIMD2(g.x - o.x, g.y - o.y)
                if o.type == .object || o.type == .volume,
                   abs(local.x) <= o.width / 2 + 0.1, abs(local.y) <= o.depth / 2 + 0.1 { return (o.id, 0) }
                return (o.id, simd_length(local))
            }
            .filter { $0.1 <= tolerance }
            .min { $0.1 < $1.1 }?.0
    }

    private func drag(_ mapping: SGPlanMapping) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                let g = mapping.ground(v.location)
                if dragging == nil && panStart == nil {
                    if let id = hit(v.startLocation, mapping) {
                        let ids = model.selection.contains(id) ? model.selection : [id]
                        if !model.selection.contains(id) { model.selection = [id] }
                        dragging = (ids, mapping.ground(v.startLocation))
                    } else {
                        panStart = mapping.center
                    }
                }
                if let d = dragging {
                    model.move(d.ids, by: g - d.last, coalesce: "plan-move")
                    dragging = (d.ids, g)
                } else if let start = panStart {
                    let dx = v.translation.width / mapping.scale, dy = v.translation.height / mapping.scale
                    map = SGPlanMapping(center: start - SIMD2(dx, dy), scale: mapping.scale, size: mapping.size)
                }
            }
            .onEnded { _ in
                dragging = nil; panStart = nil
                model.endCoalescing()
            }
    }
}

/// Renders the camera plot saved next to each Shot Generator board (900 × 900, like the desktop).
@MainActor
enum SGPlanRenderer {
    static func image(scene: SGScene, model: ShotGeneratorModel, size: Int) -> CGImage? {
        let s = CGSize(width: size, height: size)
        let map = SGPlanMapping.fit(scene, size: s)
        let view = Canvas { ctx, _ in
            ctx.fill(Path(CGRect(origin: .zero, size: s)), with: .color(.white))
            SGPlanDrawing.draw(&ctx, scene: scene, map: map, selection: [], names: model.displayName,
                               dark: false, aspect: model.aspect, labels: true)
        }
        .frame(width: s.width, height: s.height)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return renderer.cgImage
    }
}

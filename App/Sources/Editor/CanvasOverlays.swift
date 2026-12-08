import SwiftUI
import StoryboardKit
import BrushEngine

/// Composition guides, following the canvas through pan, zoom and rotation.
struct GuidesOverlay: View {
    let hover: HoverState
    let guides: Set<Guide>
    let canvasSize: CGSize

    static let ink = Color(red: 0.16, green: 0.5, blue: 1)

    var body: some View {
        Canvas { ctx, _ in
            let t = hover.canvasToView
            let w = canvasSize.width, h = canvasSize.height
            func line(_ a: CGPoint, _ b: CGPoint, into path: inout Path) {
                path.move(to: a.applying(t))
                path.addLine(to: b.applying(t))
            }
            if guides.contains(.grid) {
                var p = Path()
                let cell = h / 8
                var x = w / 2 - (w / 2 / cell).rounded(.down) * cell
                while x < w { line(CGPoint(x: x, y: 0), CGPoint(x: x, y: h), into: &p); x += cell }
                var y = cell
                while y < h { line(CGPoint(x: 0, y: y), CGPoint(x: w, y: y), into: &p); y += cell }
                ctx.stroke(p, with: .color(Self.ink.opacity(0.22)), lineWidth: 0.75)
            }
            if guides.contains(.thirds) {
                var p = Path()
                for i in 1...2 {
                    let f = CGFloat(i) / 3
                    line(CGPoint(x: w * f, y: 0), CGPoint(x: w * f, y: h), into: &p)
                    line(CGPoint(x: 0, y: h * f), CGPoint(x: w, y: h * f), into: &p)
                }
                ctx.stroke(p, with: .color(Self.ink.opacity(0.55)), lineWidth: 1)
                // Power points where the thirds cross.
                for i in 1...2 { for j in 1...2 {
                    let c = CGPoint(x: w * CGFloat(i) / 3, y: h * CGFloat(j) / 3).applying(t)
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(Self.ink.opacity(0.7)))
                } }
            }
            if guides.contains(.center) {
                var p = Path()
                line(CGPoint(x: w / 2, y: 0), CGPoint(x: w / 2, y: h), into: &p)
                line(CGPoint(x: 0, y: h / 2), CGPoint(x: w, y: h / 2), into: &p)
                ctx.stroke(p, with: .color(Self.ink.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
                let c = CGPoint(x: w / 2, y: h / 2).applying(t)
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)), with: .color(Self.ink.opacity(0.7)), lineWidth: 1.25)
            }
            if guides.contains(.perspective) {
                // One-point perspective: rays from a vanishing point on the horizon.
                var p = Path()
                let vp = CGPoint(x: w / 2, y: h * 0.42)
                line(CGPoint(x: 0, y: vp.y), CGPoint(x: w, y: vp.y), into: &p)
                let reach = max(w, h) * 1.5
                for i in 0..<24 {
                    let a = Double(i) / 24 * 2 * .pi
                    let end = CGPoint(x: vp.x + cos(a) * reach, y: vp.y + sin(a) * reach)
                    line(vp, end, into: &p)
                }
                var clipped = ctx
                clipped.clip(to: Path(CGRect(x: 0, y: 0, width: w, height: h)).applying(t))
                clipped.stroke(p, with: .color(Self.ink.opacity(0.3)), lineWidth: 0.75)
            }
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

/// The lasso as it's drawn, and the selection with marching ants.
struct SelectionOverlay: View {
    let hover: HoverState
    let selection: SelectionState?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
            let phase = CGFloat(timeline.date.timeIntervalSinceReferenceDate * 24).truncatingRemainder(dividingBy: 16)
            Canvas { ctx, _ in
                let t = hover.canvasToView
                if let lasso = hover.lasso, lasso.count > 1 {
                    let path = Path { $0.addLines(lasso.map { $0.applying(t) }) }
                    ctx.stroke(path, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    ctx.stroke(path, with: .color(Theme.tally), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: [6, 6], dashPhase: -phase))
                }
                if let selection {
                    let m = selection.transform.concatenating(t)
                    var path = Path { $0.addLines(selection.polygon.map { $0.applying(m) }) }
                    path.closeSubpath()
                    ctx.fill(path, with: .color(Theme.tally.opacity(selection.floating ? 0.04 : 0.08)))
                    ctx.stroke(path, with: .color(.white), lineWidth: 1.5)
                    ctx.stroke(path, with: .color(.black.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, dash: [6, 6], dashPhase: phase))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Glass actions that float just above the selection.
struct SelectionActionBar: View {
    @Environment(ProjectSession.self) private var session
    let hover: HoverState
    let selection: SelectionState
    let bounds: CGSize

    var body: some View {
        let rect = viewBounds
        let x = min(max(rect.midX, 200), bounds.width - 200)
        let above = rect.minY - 38
        let y = above > 110 ? above : min(rect.maxY + 38, bounds.height - 160)
        HStack(spacing: 2) {
            action("drop.fill", "Fill", tint: Color(session.settings.color)) { session.fillSelection() }
            action("eraser", "Erase") { session.eraseSelection() }
                .keyboardShortcut(.delete, modifiers: [])
            action("arrow.left.and.right.righttriangle.left.righttriangle.right", "Flip Horizontal") { session.flip(horizontal: true) }
            action("arrow.up.and.down.righttriangle.up.righttriangle.down", "Flip Vertical") { session.flip(horizontal: false) }
            Divider().frame(height: 22).padding(.horizontal, 4)
            action("xmark", "Cancel") { session.cancelSelection() }
            action("checkmark", "Done", tint: Theme.tally) { session.finishSelection() }
                .keyboardShortcut(.return, modifiers: [])
        }
        .padding(.horizontal, 6)
        .glassEffect(.regular.interactive(), in: .capsule)
        .position(x: x, y: y)
        .animation(Theme.snap, value: selection.floating)
    }

    private var viewBounds: CGRect {
        let m = selection.transform.concatenating(hover.canvasToView)
        let pts = selection.polygon.map { $0.applying(m) }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .zero }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private func action(_ symbol: String, _ label: String, tint: Color? = nil, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint ?? .primary)
                .frame(width: 42, height: 42)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The board's dialogue as a subtitle at the bottom of the frame.
struct CaptionOverlay: View {
    let hover: HoverState
    let text: String
    let canvasSize: CGSize

    var body: some View {
        if !text.isEmpty {
            let anchor = CGPoint(x: canvasSize.width / 2, y: canvasSize.height * 0.9).applying(hover.canvasToView)
            let width = canvasSize.width * 0.8 * hover.canvasScale
            Text(text)
                .font(.system(size: max(12, 34 * hover.canvasScale), weight: .semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.black.opacity(0.45), in: .rect(cornerRadius: 6))
                .frame(width: max(120, width))
                .position(anchor)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

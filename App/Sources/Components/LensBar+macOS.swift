#if os(macOS)
import SwiftUI

enum LensBarShape { case capsule, rounded(CGFloat) }

/// The Mac's take on the iPad's liquid-lens bar: the same glass, a selection pill that glides to
/// the choice clicked (or dragged over), with the choice under it tinted. Click to choose; drag
/// along the bar to scrub through the choices.
struct LensBar<Content: View>: View {
    var axis: Axis
    var shape: LensBarShape
    var slots: [CGRect]
    var selected: Int
    @ViewBuilder var content: (_ tinted: Bool) -> Content
    var onEnd: (_ index: Int, _ moved: Bool) -> Void

    @State private var dragging: Int?
    @State private var moved = false
    @State private var hovered: Int?
    @Environment(\.colorScheme) private var scheme

    private var shown: Int { dragging ?? selected }

    var body: some View {
        let rect = slots.indices.contains(shown) ? slots[shown] : nil
        content(false)
            .overlay(alignment: .topLeading) {
                if let rect {
                    content(true)
                        .mask(alignment: .topLeading) { pill(rect) }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    // A hover plate in every slot, each fading in and out on its own: the hover
                    // never slides between choices (only the selection does).
                    ForEach(slots.indices, id: \.self) { i in
                        pill(slots[i])
                            .foregroundStyle((scheme == .dark ? Color.white : Color.black).opacity(0.06))
                            .opacity(hovered == i && i != shown ? 1 : 0)
                            .animation(.easeOut(duration: 0.12), value: hovered)
                    }
                    if let rect {
                        // The selection's grey: a shade lighter than a plain 12% (less black in light mode, more
                        // white in dark mode), a touch stronger while dragged.
                        pill(rect).foregroundStyle(scheme == .dark
                            ? Color.white.opacity(dragging == nil ? 0.16 : 0.22)
                            : Color.black.opacity(dragging == nil ? 0.08 : 0.13))
                    }
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.82), value: shown)
            .contentShape(.rect)
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hovered = index(at: p)
                case .ended: hovered = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let i = index(at: g.location)
                        if dragging == nil { moved = false }
                        if let d = dragging, d != i { moved = true }
                        dragging = i
                    }
                    .onEnded { g in
                        let i = index(at: g.location)
                        dragging = nil
                        onEnd(i, moved)
                    }
            )
            .glassEffect(.regular.interactive(), in: glassShape)
    }

    private var glassShape: AnyShape {
        switch shape {
        case .capsule: AnyShape(.capsule)
        case .rounded(let r): AnyShape(.rect(cornerRadius: r))
        }
    }

    private func pill(_ rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: min(rect.width, rect.height) / 2, style: .continuous)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }

    private func index(at p: CGPoint) -> Int {
        guard !slots.isEmpty else { return selected }
        let key: (CGRect) -> CGFloat = { axis == .horizontal ? abs($0.midX - p.x) : abs($0.midY - p.y) }
        return slots.indices.min { key(slots[$0]) < key(slots[$1]) } ?? selected
    }
}
#endif

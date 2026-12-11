import SwiftUI
import BrushEngine

extension Color {
    init(_ rgb: RGB) { self.init(red: rgb.r, green: rgb.g, blue: rgb.b) }
}

extension RGB {
    init(_ color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        PlatformColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(r: min(1, max(0, r)), g: min(1, max(0, g)), b: min(1, max(0, b)))
    }
}

/// The rail's scale: the iPad's touch-sized rail, at Mac control size on the Mac (in points, so
/// it follows the display's scaling setting like the rest of the window's controls).
private let k: CGFloat = Chrome.isMac ? 0.76 : 1

extension Tool {
    var symbol: String {
        switch self {
        case .lightPencil: "pencil.line"
        case .brush: "paintbrush.pointed.fill"
        case .tone: "paintbrush.fill"
        case .pencil: "pencil"
        case .pen: "applepencil.tip"
        case .notePen: "highlighter"
        case .eraser: "eraser.fill"
        }
    }

    var shortcut: KeyEquivalent {
        KeyEquivalent(Character("\((Tool.allCases.firstIndex(of: self) ?? 0) + 1)"))
    }
}

/// The floating glass tool rail: tools, a size and an opacity slider, and the tool's palette.
/// It recedes while you draw so the drawing stays in front.
///
/// Its layout is the same for every tool (the palette only dims for the eraser), so switching
/// never rebuilds the sliders or interrupts a drag along the tool column.
struct ToolRail: View {
    @Environment(ProjectSession.self) private var session
    /// The height the rail may use, and its own height with the full and with the folded palette.
    @State private var available: CGFloat = .infinity
    @State private var fullHeight: CGFloat = 0
    @State private var compactHeight: CGFloat = 0

    private enum Fit { case full, compact, scroll }

    /// Short screens: fold the palette into one swatch first, scroll only as a last resort.
    private var fit: Fit {
        if fullHeight == 0 || available >= fullHeight { return .full }
        if compactHeight == 0 || available >= compactHeight { return .compact }
        return .scroll
    }

    var body: some View {
        let fit = fit
        Group {
            if fit == .scroll {
                ScrollView(.vertical) { rail(compact: true).padding(.vertical, 4) }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                                 .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
            } else {
                rail(compact: fit == .compact)
            }
        }
        .opacity(session.isStroking ? 0.12 : 1)
        .scaleEffect(session.isStroking ? 0.97 : 1, anchor: .topLeading)
        .animation(session.isStroking ? .easeOut(duration: 0.2) : .easeOut(duration: 0.45).delay(0.35), value: session.isStroking)
        // minHeight 0: report the space we're offered even when the rail is taller than it.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { available = $0 }
        .sensoryFeedback(.selection, trigger: session.tool)
        .sensoryFeedback(.selection, trigger: session.selecting)
    }

    private func rail(compact: Bool) -> some View {
        let settings = session.settings
        let erasing = session.tool == .eraser
        let current = session.selecting ? ToolColumn.lasso : (Tool.allCases.firstIndex(of: session.tool) ?? 0)

        return VStack(spacing: 12 * k) {
            ToolColumn(current: current)
                .equatable()

            VStack(spacing: 14 * k) {
                RailSlider(value: sizeBinding, range: 0...1, label: sizeLabel(settings.size)) { _ in
                    SizeDot(size: settings.size, color: erasing ? .gray : Color(settings.color), opacity: settings.opacity)
                }
                RailSlider(value: opacityBinding, range: 0.05...1, label: "\(Int(settings.opacity * 100))%") { v in
                    Circle()
                        .fill(Color(settings.color).opacity(v))
                        .overlay(Circle().strokeBorder(.primary.opacity(0.15)))
                        .frame(width: 14 * k, height: 14 * k)
                }
                .allowsHitTesting(!erasing)
                .opacity(erasing ? 0.35 : 1)
            }
            .padding(.vertical, 12 * k)
            .padding(.horizontal, 6 * k)
            // Only the thumbs react to touch; the panel stays still under them.
            .glassEffect(.regular, in: .rect(cornerRadius: 28 * k))

            Group {
                if compact {
                    CompactPalette(color: settings.color, palette: settings.palette)
                        .equatable()
                } else {
                    PaletteColumn(color: settings.color, palette: settings.palette)
                        .equatable()
                        .padding(8 * k)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 28 * k))
                }
            }
            // The eraser has no color: dim the palette rather than remove it, so nothing moves.
            .opacity(erasing ? 0.3 : 1)
            .allowsHitTesting(!erasing)
            .accessibilityHidden(erasing)
        }
        .animation(.snappy(duration: 0.2), value: erasing)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
            if compact { compactHeight = h } else { fullHeight = h }
        }
    }

    // Size uses a log scale so small pencils and big tones are both easy to dial in.
    private var sizeBinding: Binding<Double> {
        Binding(
            get: { log(session.settings.size) / log(Tool.sizeRange.upperBound) },
            set: { t in session.updateSettings { $0.size = min(max(exp(t * log(Tool.sizeRange.upperBound)), 1), 256) } }
        )
    }

    private var opacityBinding: Binding<Double> {
        Binding(get: { session.settings.opacity }, set: { v in session.updateSettings { $0.opacity = v } })
    }

    private func sizeLabel(_ s: Double) -> String {
        s < 10 ? String(format: "%.1f", s) : "\(Int(s.rounded()))"
    }
}

/// The tools and the lasso in one glass column, with the system tab bar's selection: tap a
/// tool, or slide along the column and the selection lifts off as UIKit's liquid lens, riding
/// the finger and tinting what it is over; the tool under it is taken when the finger lifts.
private struct ToolColumn: View, Equatable {
    @Environment(ProjectSession.self) private var session
    /// The selected row: a tool's index, or `lasso`.
    let current: Int
    @Environment(\.colorScheme) private var scheme

    private static let row: CGFloat = 48 * k
    private static let gap: CGFloat = 11 * k
    private static let pad: CGFloat = 5 * k
    private static let width: CGFloat = 46 * k
    /// Above the first row and below the lasso: rows are taller than the lens, so this is
    /// trimmed by the difference to leave the lens the same margin there as at its sides,
    /// concentric with the column's rounded ends.
    private static let endPad = pad - (row - width) / 2
    private static let tools = Tool.allCases
    static var lasso: Int { tools.count }

    static func == (a: Self, b: Self) -> Bool { a.current == b.current }

    private static func center(_ i: Int) -> CGFloat {
        CGFloat(i) * row + row / 2 + (i >= lasso ? gap : 0)
    }

    /// Where the lens rests on each row, in the padded column's coordinates.
    private static let slots: [CGRect] = (0...lasso).map { i in
        CGRect(x: pad, y: endPad + center(i) - width / 2, width: width, height: width)
    }

    var body: some View {
        LensBar(axis: .vertical, shape: .rounded(28 * k), slots: Self.slots, selected: current,
                content: { glyphs(tinted: $0) },
                onEnd: { target, moved in
                    // A plain tap on the lasso while it's on puts the pencil back in hand.
                    if target == Self.lasso, session.selecting, !moved {
                        session.setSelecting(false)
                    } else if target != current {
                        pick(target)
                    }
                })
    }

    /// The column of glyphs, plain or tinted: `LensBar` stacks the two and masks the tinted one
    /// to the lens, so whatever is inside it is tinted and the rest plain.
    private func glyphs(tinted: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(Self.tools.enumerated()), id: \.element) { i, tool in
                ToolGlyph(symbol: tool.symbol, tinted: tinted)
                    .equatable()
                    .frame(height: Self.row)
                    .help(tool.displayName)
                    .accessibilityElement()
                    .accessibilityLabel(tool.displayName)
                    .accessibilityAddTraits(i == current ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { pick(i) }
            }
            Capsule().fill((scheme == .dark ? Color.white : Color.black).opacity(0.14))
                .frame(width: 26 * k, height: 1).frame(height: Self.gap)
            ToolGlyph(symbol: "lasso", tinted: tinted)
                .equatable()
                .frame(height: Self.row)
                .help("Lasso (L)")
                .accessibilityElement()
                .accessibilityLabel("Lasso")
                .accessibilityAddTraits(current == Self.lasso ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { session.setSelecting(!session.selecting) }
        }
        .frame(width: Self.width)
        .padding(.horizontal, Self.pad)
        .padding(.vertical, Self.endPad)
    }

    private func pick(_ i: Int) {
        if i == Self.lasso {
            if !session.selecting { session.setSelecting(true) }
        } else {
            session.selectTool(Self.tools[i])
        }
    }
}

/// One tool's icon. Plain values only, so a slider tick or another tool's change
/// doesn't redraw it.
private struct ToolGlyph: View, Equatable {
    let symbol: String
    /// The copy drawn inside the selection lens.
    let tinted: Bool
    /// A fixed ink rather than `.primary`: masked, the glass's vibrant `.primary` comes out blank.
    @Environment(\.colorScheme) private var scheme

    static func == (a: Self, b: Self) -> Bool { a.symbol == b.symbol && a.tinted == b.tinted }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 19 * k, weight: .medium))
            .foregroundStyle(tinted ? Theme.tally : scheme == .dark ? Color.white : Color.black)
            .frame(width: 46 * k, height: 46 * k)
        .contentShape(.circle)
        .pointerHighlight()
    }
}

/// A short vertical slider with a live preview in its thumb and a readout while dragging.
private struct RailSlider<Thumb: View>: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var label: String
    @ViewBuilder var thumb: (Double) -> Thumb
    @State private var dragging = false
    @State private var dragStart: Double?

    private let height: CGFloat = 118 * k
    private let knob: CGFloat = 34 * k

    var body: some View {
        let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        ZStack(alignment: .bottom) {
            Capsule().fill(.primary.opacity(0.08)).frame(width: 8 * k)
            Capsule().fill(.primary.opacity(0.3)).frame(width: 8 * k, height: max(8 * k, height * t))
            thumb(value)
                .frame(width: knob, height: knob)
                .glassEffect(.regular.tint(.white.opacity(0.12)).interactive(), in: .circle)
                .scaleEffect(dragging ? 1.22 : 1)
                .offset(y: -(height - knob) * t)
        }
        .frame(width: 40 * k, height: height)
        .contentShape(.rect)
        .overlay(alignment: .leading) {
            if dragging {
                Text(label)
                    .font(Theme.mono(13, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                    .fixedSize()
                    .offset(x: 56 * k, y: height / 2 - knob / 2 - (height - knob) * t)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if dragStart == nil { dragStart = value; withAnimation(Theme.snap) { dragging = true } }
                    let delta = -g.translation.height / (height - knob) * (range.upperBound - range.lowerBound)
                    value = min(max((dragStart ?? value) + delta, range.lowerBound), range.upperBound)
                }
                .onEnded { _ in
                    dragStart = nil
                    withAnimation(Theme.snap) { dragging = false }
                }
        )
        .sensoryFeedback(.selection, trigger: Int(t * 12))
        .accessibilityElement()
        .accessibilityValue(label)
        .accessibilityAdjustableAction { dir in
            let step = (range.upperBound - range.lowerBound) / 12
            value = min(max(value + (dir == .increment ? step : -step), range.lowerBound), range.upperBound)
        }
    }
}

private struct SizeDot: View {
    var size: Double
    var color: Color
    var opacity: Double

    var body: some View {
        Circle()
            .fill(color.opacity(max(0.35, opacity)))
            .frame(width: min(26 * k, max(3, sqrt(size) * 2.6 * k)), height: min(26 * k, max(3, sqrt(size) * 2.6 * k)))
    }
}

/// The tool's three palette colors plus a custom color. Long-press a swatch to store the current color in it.
private struct PaletteColumn: View, Equatable {
    @Environment(ProjectSession.self) private var session
    let color: RGB
    let palette: [RGB]

    static func == (a: Self, b: Self) -> Bool { a.color == b.color && a.palette == b.palette }

    var body: some View {
        VStack(spacing: 8 * k) {
            ForEach(Array(palette.enumerated()), id: \.offset) { i, rgb in
                let selected = rgb == color
                Circle()
                    .fill(Color(rgb))
                    .overlay(Circle().strokeBorder(.white, lineWidth: selected ? 2.5 : 1))
                    .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                    .frame(width: 28 * k, height: 28 * k)
                    .scaleEffect(selected ? 1.12 : 1)
                    .shadow(color: selected ? Color(rgb).opacity(0.6) : .clear, radius: 6)
                    .contentShape(.circle)
                    .onTapGesture { withAnimation(.snappy(duration: 0.2)) { session.updateSettings { $0.color = rgb } } }
                    .onLongPressGesture {
                        session.updateSettings { $0.palette[i] = $0.color }
                    }
                    .sensoryFeedback(.impact(weight: .light), trigger: palette[i])
                    .accessibilityLabel("Palette color \(i + 1)")
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
            #if os(macOS)
            // The Mac's color well is a wide capsule; a round button opening the Colors panel
            // keeps the column of circles.
            Button {
                ColorPanel.show(color: Color(color)) { c in session.updateSettings { $0.color = RGB(c) } }
            } label: {
                Circle()
                    .fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                    .overlay(Circle().fill(Color(color)).padding(6 * k))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                    .frame(width: 28 * k, height: 28 * k)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .padding(3 * k)
            .glassEffect(.regular.interactive(), in: .circle)
            .help("Custom Color…")
            .accessibilityLabel("Custom color")
            #else
            ColorPicker("Custom color", selection: Binding(
                get: { Color(color) },
                set: { c in session.updateSettings { $0.color = RGB(c) } }
            ), supportsOpacity: false)
            .labelsHidden()
            .frame(width: 28 * k, height: 28 * k)
            .padding(3 * k)
            .glassEffect(.regular.interactive(), in: .circle)
            #endif
        }
    }
}

/// The palette folded into the current color: tap to pick one of the three swatches or a custom color.
private struct CompactPalette: View, Equatable {
    @Environment(ProjectSession.self) private var session
    let color: RGB
    let palette: [RGB]
    @State private var open = false

    static func == (a: Self, b: Self) -> Bool { a.color == b.color && a.palette == b.palette }

    var body: some View {
        Button { open = true } label: {
            Circle()
                .fill(Color(color))
                .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                .frame(width: 32 * k, height: 32 * k)
                .padding(7 * k)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .sensoryFeedback(.impact(weight: .light), trigger: open)
        .accessibilityLabel("Color palette")
        .popover(isPresented: $open, arrowEdge: .leading) {
            PaletteColumn(color: color, palette: palette)
                .padding(12 * k)
                .environment(session)
                .presentationCompactAdaptation(.popover)
        }
    }
}

#if os(macOS)
import AppKit

/// The shared Colors panel, reporting to whichever swatch opened it last.
@MainActor
enum ColorPanel {
    private final class Target: NSObject {
        var onChange: ((Color) -> Void)?
        @objc func changed(_ panel: NSColorPanel) { onChange?(Color(nsColor: panel.color)) }
    }
    private static let target = Target()

    static func show(color: Color, onChange: @escaping (Color) -> Void) {
        let panel = NSColorPanel.shared
        target.onChange = nil
        panel.showsAlpha = false
        panel.color = NSColor(color)
        target.onChange = onChange
        panel.setTarget(target)
        panel.setAction(#selector(Target.changed(_:)))
        panel.isContinuous = true
        panel.orderFront(nil)
    }
}
#endif

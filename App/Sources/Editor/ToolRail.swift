import SwiftUI
import BrushEngine

extension Color {
    init(_ rgb: RGB) { self.init(red: rgb.r, green: rgb.g, blue: rgb.b) }
}

extension RGB {
    init(_ color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(r: min(1, max(0, r)), g: min(1, max(0, g)), b: min(1, max(0, b)))
    }
}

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
struct ToolRail: View {
    @Environment(ProjectSession.self) private var session
    @Namespace private var pill

    var body: some View {
        // Short screens: fold the palette into one swatch first, scroll only as a last resort.
        ViewThatFits(in: .vertical) {
            rail(compact: false)
            rail(compact: true)
            ScrollView(.vertical) { rail(compact: true).padding(.vertical, 4) }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                             .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
        }
        .opacity(session.isStroking ? 0.12 : 1)
        .scaleEffect(session.isStroking ? 0.97 : 1, anchor: .leading)
        .animation(session.isStroking ? .easeOut(duration: 0.2) : .easeOut(duration: 0.45).delay(0.35), value: session.isStroking)
        .animation(Theme.snap, value: session.tool)
        .sensoryFeedback(.selection, trigger: session.tool)
        .background { shortcuts }
    }

    private func rail(compact: Bool) -> some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 12) {
                VStack(spacing: 2) {
                    ForEach(Tool.allCases) { tool in
                        ToolButton(tool: tool, selected: session.tool == tool && !session.selecting, pill: pill)
                    }
                    Divider().frame(width: 28).padding(.vertical, 3)
                    LassoButton(selected: session.selecting, pill: pill)
                }
                .padding(5)
                .glassEffect(.regular, in: .rect(cornerRadius: 28))

                VStack(spacing: 14) {
                    RailSlider(value: sizeBinding, range: 0...1, label: sizeLabel) { _ in
                        SizeDot(size: session.settings.size, color: session.tool == .eraser ? .gray : Color(session.settings.color),
                                opacity: session.settings.opacity)
                    }
                    RailSlider(value: opacityBinding, range: 0.05...1, label: "\(Int(session.settings.opacity * 100))%") { v in
                        Circle()
                            .fill(Color(session.settings.color).opacity(v))
                            .overlay(Circle().strokeBorder(.primary.opacity(0.15)))
                            .frame(width: 14, height: 14)
                    }
                    .disabled(session.tool == .eraser)
                    .opacity(session.tool == .eraser ? 0.35 : 1)
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 6)
                .glassEffect(.regular, in: .rect(cornerRadius: 28))

                if session.tool != .eraser {
                    Group { if compact { CompactPalette() } else { PaletteColumn() } }
                        .padding(8)
                        .glassEffect(.regular, in: .rect(cornerRadius: 28))
                        .transition(.blurReplace)
                }
            }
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

    private var sizeLabel: String {
        let s = session.settings.size
        return s < 10 ? String(format: "%.1f", s) : "\(Int(s.rounded()))"
    }

    /// Desktop shortcuts: 1–7 tools, 8/9/0 palette, [ ] size.
    private var shortcuts: some View {
        Group {
            ForEach(Tool.allCases) { tool in
                Button("") { session.selectTool(tool) }.keyboardShortcut(tool.shortcut, modifiers: [])
            }
            ForEach(Array(["8", "9", "0"].enumerated()), id: \.offset) { i, key in
                Button("") {
                    if session.settings.palette.indices.contains(i) { session.updateSettings { $0.color = $0.palette[i] } }
                }
                .keyboardShortcut(KeyEquivalent(Character(key)), modifiers: [])
            }
            Button("") { session.updateSettings { $0.size = Tool.stepSize($0.size, up: true) } }.keyboardShortcut("]", modifiers: [])
            Button("") { session.updateSettings { $0.size = Tool.stepSize($0.size, up: false) } }.keyboardShortcut("[", modifiers: [])
            Button("") { withAnimation(Theme.snap) { session.setSelecting(!session.selecting) } }.keyboardShortcut("l", modifiers: [])
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

private struct ToolButton: View {
    @Environment(ProjectSession.self) private var session
    let tool: Tool
    var selected: Bool
    var pill: Namespace.ID

    var body: some View {
        Button {
            session.selectTool(tool)
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: tool.symbol)
                    .font(.system(size: 19, weight: selected ? .semibold : .regular))
                    .frame(width: 46, height: 46)
                    .symbolEffect(.bounce, value: selected)
                if tool != .eraser {
                    Circle()
                        .fill(Color(session.toolSettings[tool]?.color ?? tool.defaults.color))
                        .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1))
                        .frame(width: 9, height: 9)
                        .offset(x: -7, y: -7)
                }
            }
            .background {
                if selected {
                    Circle()
                        .fill(.primary.opacity(0.13))
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Theme.tally : .primary)
        .hoverEffect(.highlight)
        .help(tool.displayName)
        .accessibilityLabel(tool.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The lasso: select, then fill, erase, move, scale, rotate or flip what's inside.
private struct LassoButton: View {
    @Environment(ProjectSession.self) private var session
    var selected: Bool
    var pill: Namespace.ID

    var body: some View {
        Button {
            withAnimation(Theme.snap) { session.setSelecting(!selected) }
        } label: {
            Image(systemName: "lasso")
                .font(.system(size: 19, weight: selected ? .semibold : .regular))
                .frame(width: 46, height: 46)
                .symbolEffect(.bounce, value: selected)
                .background {
                    if selected {
                        Circle()
                            .fill(.primary.opacity(0.13))
                            .matchedGeometryEffect(id: "pill", in: pill)
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Theme.tally : .primary)
        .hoverEffect(.highlight)
        .help("Lasso (L)")
        .accessibilityLabel("Lasso")
        .accessibilityAddTraits(selected ? .isSelected : [])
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

    private let height: CGFloat = 118

    var body: some View {
        let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        ZStack(alignment: .bottom) {
            Capsule().fill(.primary.opacity(0.08)).frame(width: 8)
            Capsule().fill(.primary.opacity(0.3)).frame(width: 8, height: max(8, height * t))
            thumb(value)
                .frame(width: 34, height: 34)
                .background(Circle().fill(.background).shadow(color: .black.opacity(0.18), radius: 4, y: 2))
                .scaleEffect(dragging ? 1.18 : 1)
                .offset(y: -(height - 34) * t)
        }
        .frame(width: 40, height: height)
        .contentShape(.rect)
        .overlay(alignment: .leading) {
            if dragging {
                Text(label)
                    .font(Theme.mono(13, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                    .fixedSize()
                    .offset(x: 56, y: height / 2 - 17 - (height - 34) * t)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if dragStart == nil { dragStart = value; withAnimation(Theme.snap) { dragging = true } }
                    let delta = -g.translation.height / (height - 34) * (range.upperBound - range.lowerBound)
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
            .frame(width: min(26, max(3, sqrt(size) * 2.6)), height: min(26, max(3, sqrt(size) * 2.6)))
    }
}

/// The tool's three palette colors plus a custom color. Long-press a swatch to store the current color in it.
private struct PaletteColumn: View {
    @Environment(ProjectSession.self) private var session

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Array(session.settings.palette.enumerated()), id: \.offset) { i, rgb in
                let selected = rgb == session.settings.color
                Circle()
                    .fill(Color(rgb))
                    .overlay(Circle().strokeBorder(.white, lineWidth: selected ? 2.5 : 1))
                    .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                    .frame(width: 28, height: 28)
                    .scaleEffect(selected ? 1.12 : 1)
                    .shadow(color: selected ? Color(rgb).opacity(0.6) : .clear, radius: 6)
                    .contentShape(.circle)
                    .onTapGesture { withAnimation(Theme.snap) { session.updateSettings { $0.color = rgb } } }
                    .onLongPressGesture {
                        session.updateSettings { $0.palette[i] = $0.color }
                    }
                    .sensoryFeedback(.impact(weight: .light), trigger: session.settings.palette[i])
                    .accessibilityLabel("Palette color \(i + 1)")
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
            ColorPicker("Custom color", selection: Binding(
                get: { Color(session.settings.color) },
                set: { c in session.updateSettings { $0.color = RGB(c) } }
            ), supportsOpacity: false)
            .labelsHidden()
            .frame(width: 28, height: 28)
        }
    }
}

/// The palette folded into the current color: tap to pick one of the three swatches or a custom color.
private struct CompactPalette: View {
    @Environment(ProjectSession.self) private var session
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Circle()
                .fill(Color(session.settings.color))
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Color palette")
        .popover(isPresented: $open, arrowEdge: .leading) {
            PaletteColumn()
                .padding(12)
                .environment(session)
                .presentationCompactAdaptation(.popover)
        }
    }
}

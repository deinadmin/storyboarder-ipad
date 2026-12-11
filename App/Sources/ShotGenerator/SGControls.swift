import SwiftUI

/// How an inspector value is shown, typed and nudged.
enum SGUnit {
    case metres, degrees, percent, millimetres, count, plain

    /// Stored value → the number shown and typed.
    var scale: Double {
        switch self {
        case .degrees: 180 / .pi
        case .percent: 100
        default: 1
        }
    }

    /// One nudge of the − / + buttons, in stored units.
    var step: Double {
        switch self {
        case .metres: 0.01
        case .degrees: .pi / 180
        case .percent: 0.01
        case .millimetres, .count: 1
        case .plain: 0.01
        }
    }

    var suffix: String {
        switch self {
        case .metres: " m"
        case .degrees: "°"
        case .percent: "%"
        case .millimetres: " mm"
        case .count, .plain: ""
        }
    }

    func format(_ v: Double) -> String {
        switch self {
        case .metres: String(format: "%.2f m", v)
        case .degrees: String(format: "%.1f°", v * scale)
        case .percent: String(format: "%.0f%%", v * scale)
        case .millimetres: String(format: "%.0f mm", v)
        case .count: "\(Int(v.rounded()))"
        case .plain: String(format: "%.2f", v)
        }
    }

    /// The editable number, without its unit.
    func editText(_ v: Double) -> String {
        let shown = v * scale
        switch self {
        case .count, .millimetres: return String(format: "%.0f", shown)
        case .degrees: return String(format: "%.1f", shown)
        case .percent: return String(format: "%.0f", shown)
        default: return String(format: "%.3f", shown)
        }
    }
}

/// A precise inspector slider.
///
/// - Drag anywhere on the track: the value moves *relative* to where the finger went down, so
///   grabbing never makes it jump. Slide the finger up or down away from the track to scrub
///   finer (½, ¼, ⅒ speed), like scrubbing in a media player.
/// - Tap the value to type an exact number.
/// - − / + nudge by one step (a centimetre, a degree, a percent); hold to repeat.
///
/// With no `range` the slider is a jog wheel (a ruler that scrolls under a centre mark) for
/// values that have no natural bounds, such as a position on the floor.
struct SGSlider: View {
    var title: String
    var value: Double
    var range: ClosedRange<Double>?
    var unit: SGUnit = .plain
    /// A custom label for the value (else the unit's).
    var format: ((Double) -> String)? = nil
    var step: Double? = nil
    /// Metres (stored units) per point of drag for a jog slider.
    var jogRate: Double = 0.01
    var set: (Double) -> Void

    @State private var dragStart: Double?
    @State private var fine: Double = 1
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    init(title: String, value: Double, range: ClosedRange<Double>?, unit: SGUnit = .plain,
         format: ((Double) -> String)? = nil, step: Double? = nil, jogRate: Double = 0.01,
         set: @escaping (Double) -> Void) {
        self.title = title; self.value = value; self.range = range; self.unit = unit
        self.format = format; self.step = step; self.jogRate = jogRate; self.set = set
    }

    private var nudge: Double { step ?? unit.step }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13))
                if dragStart != nil, fine < 1 {
                    Text(fineLabel)
                        .font(Theme.mono(10, weight: .semibold))
                        .foregroundStyle(Theme.tally)
                        .transition(.opacity)
                }
                Spacer(minLength: 4)
                valueField
            }
            // One container per slider, so its two glass buttons render in a single pass.
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    nudgeButton("minus", -1)
                    track
                    nudgeButton("plus", 1)
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: fine)
    }

    private var fineLabel: String {
        switch fine {
        case 0.5: "½×"
        case 0.25: "¼×"
        default: "⅒×"
        }
    }

    // MARK: value field

    /// The value, or the field it is typed in: one plate, one height, so tapping it only
    /// widens it a little to show it takes typing. No second background, no bezel.
    private var valueField: some View {
        HStack(spacing: 2) {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .numericKeyboard()
                    .multilineTextAlignment(.trailing)
                    .focused($focused)
                    .focusEffectDisabled()
                    .onSubmit(commit)
                    .frame(width: 64)
                Text(unit.suffix.trimmingCharacters(in: .whitespaces))
                    .foregroundStyle(.secondary)
            } else {
                Text(format?(value) ?? unit.format(value))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .font(Theme.mono(12))
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(.rect)
        .onTapGesture {
            guard !editing else { return }
            text = unit.editText(value)
            editing = true
            focused = true
        }
        .onChange(of: focused) { _, f in if !f, editing { commit() } }
        .animation(.snappy(duration: 0.18), value: editing)
        .accessibilityElement(children: editing ? .contain : .ignore)
        .accessibilityLabel(editing ? "" : "\(title), \(format?(value) ?? unit.format(value)). Edit")
        .accessibilityAddTraits(editing ? [] : .isButton)
    }

    private func commit() {
        defer { editing = false }
        let cleaned = text.replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.-+").inverted)
        guard let typed = Double(cleaned) else { return }
        apply(typed / unit.scale)
    }

    private func apply(_ v: Double) {
        var v = v
        if unit == .count { v = v.rounded() }
        if let range { v = min(max(v, range.lowerBound), range.upperBound) }
        if v != value { set(v) }
    }

    private func nudgeButton(_ icon: String, _ sign: Double) -> some View {
        Button {
            // Snap to the step grid so repeated nudges land on round numbers.
            let next = ((value + sign * nudge) / nudge).rounded() * nudge
            apply(next)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 10, height: 10)
        }
        // The system's Liquid Glass button, as a true circle (a glass effect on a plain button
        // stretched into an oval as it flexed).
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.regular)
        .tint(.primary)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(sign < 0 ? "Decrease \(title)" : "Increase \(title)")
    }

    // MARK: track

    private var track: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            ZStack(alignment: .leading) {
                if let range {
                    let f = (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound)
                        / max(range.upperBound - range.lowerBound, 1e-9)
                    Capsule().fill(.quaternary)
                        .frame(height: 6)
                    Capsule().fill(Theme.tally)
                        .frame(width: max(6, w * f), height: 6)
                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .frame(width: dragStart != nil ? 24 : 20, height: dragStart != nil ? 24 : 20)
                        .offset(x: (w - 20) * f - (dragStart != nil ? 2 : 0))
                } else {
                    SGJogRuler(value: value, pointsPerUnit: 1 / jogRate, active: dragStart != nil)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let start = dragStart ?? value
                        if dragStart == nil { dragStart = value }
                        // Further from the track, finer.
                        let away = abs(g.location.y - geo.size.height / 2)
                        let rate: Double = away < 44 ? 1 : away < 96 ? 0.5 : away < 150 ? 0.25 : 0.1
                        if rate != fine {
                            // Re-anchor so changing speed never jumps the value.
                            fine = rate
                            dragStart = value - Double(g.translation.width) * perPoint(w) * rate
                            return
                        }
                        apply(start + Double(g.translation.width) * perPoint(w) * rate)
                    }
                    .onEnded { _ in
                        dragStart = nil
                        fine = 1
                    }
            )
        }
        .frame(height: 28)
        .sensoryFeedback(.selection, trigger: fine)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(format?(value) ?? unit.format(value))
        .accessibilityAdjustableAction { dir in
            apply(value + (dir == .increment ? nudge : -nudge))
        }
    }

    /// Stored units per point of horizontal drag at full speed. A jog ruler is grabbed like a
    /// tape: it travels with the finger, so the value under the centre mark runs the other way
    /// (drag right, the ruler slides right, the value falls), which also moves the object the
    /// way the finger went.
    private func perPoint(_ width: CGFloat) -> Double {
        if let range { return (range.upperBound - range.lowerBound) / Double(width) }
        return -jogRate
    }
}

/// A ruler that scrolls under a fixed centre mark: the track of a jog slider.
private struct SGJogRuler: View {
    var value: Double
    var pointsPerUnit: Double
    var active: Bool

    var body: some View {
        Canvas { ctx, size in
            let mid = size.width / 2
            // A minor tick every 10 cm (or tenth of a unit), a major one every unit.
            let minor = 0.1
            let px = minor * pointsPerUnit
            let first = ((value - Double(mid) / pointsPerUnit) / minor).rounded(.down)
            var i = first
            while true {
                let x = mid + CGFloat((i * minor - value) * pointsPerUnit)
                if x > size.width { break }
                if x >= 0 {
                    let major = Int(i.rounded()) % 10 == 0
                    let h: CGFloat = major ? 14 : 7
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: size.height / 2 - h / 2))
                    p.addLine(to: CGPoint(x: x, y: size.height / 2 + h / 2))
                    // Fade toward the ends.
                    let fade = 1 - abs(x - mid) / mid
                    ctx.stroke(p, with: .color(.secondary.opacity(Double(fade) * (major ? 0.9 : 0.5))), lineWidth: major ? 1.5 : 1)
                }
                i += 1
                if px < 2 { i += 4 }    // keep the ruler sparse when zoomed far out
            }
            var c = Path()
            c.addRoundedRect(in: CGRect(x: mid - 1.5, y: 1, width: 3, height: size.height - 2), cornerSize: CGSize(width: 1.5, height: 1.5))
            ctx.fill(c, with: .color(Theme.tally))
        }
        .background(.quaternary.opacity(active ? 0.9 : 0.5), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

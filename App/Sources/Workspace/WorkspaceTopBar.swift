import SwiftUI
import StoryboardKit

/// Floating glass chrome: back, title + position, and the Draw / Boards / Play switch.
struct WorkspaceTopBar: View {
    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    @Environment(\.dismiss) private var dismiss
    var dim: Double
    /// The mode whose chrome is in. It follows the tap once the board starts flying, so the
    /// icons change together with the rest of the room rather than while Boards is being built.
    var mode: WorkspaceMode
    @State private var width: CGFloat = 0

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Projects")

            VStack(alignment: .leading, spacing: 2) {
                Text(script?.script.title ?? session.name)
                    .font(Theme.title(19))
                    .lineLimit(1)
                Text(positionLine)
                    .font(Theme.mono(11))
                    .opacity(0.55)
                    .contentTransition(.numericText())
            }
            .roomForeground(dim)

            Spacer(minLength: 20)

            // Narrow windows (smaller iPads, portrait, Split View): icons only, so the title keeps its room.
            ModeSwitcher(iconsOnly: width < 1100)

            Spacer(minLength: 20)

            EditorActions(mode: mode)
                .frame(minWidth: 320, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var positionLine: String {
        guard let b = session.currentBoard else { return "" }
        let scene = script.map { "SCENE \($0.sceneIndex + 1) · " } ?? ""
        return "\(scene)BOARD \(b.number)/\(session.boards.count) · SHOT \(b.shot) · \(Timing.format(ms: b.time))"
    }
}

/// Draw / Boards / Play. Tap a mode, or slide along the switcher: like the tab bar, the grey
/// pill lifts off as a see-through glass lens that rides the finger, and on lift glides onto
/// the mode under it and settles back into the pill.
struct ModeSwitcher: View {
    @Environment(ProjectSession.self) private var session
    var iconsOnly = false
    /// Each mode's frame in the switcher: where the lens rests on it.
    @State private var frames: [WorkspaceMode: CGRect] = [:]
    @Environment(\.colorScheme) private var scheme

    private static let space = "modeSwitcher"
    private static let height: CGFloat = 38

    private let items: [(WorkspaceMode, String, String)] = [
        (.draw, "Draw", "pencil.tip"),
        (.overview, "Boards", "square.grid.2x2"),
        (.screening, "Play", "play.fill"),
    ]

    var body: some View {
        let slots = items.compactMap { frames[$0.0] }
        LensBar(axis: .horizontal, shape: .capsule,
                slots: slots.count == items.count ? slots : [],
                selected: items.firstIndex { $0.0 == session.mode } ?? 0,
                content: { labels(tinted: $0) },
                onEnd: { target, _ in
                    let mode = items[target].0
                    if mode != session.mode { session.mode = mode }
                })
    }

    /// The row of labels, plain or tinted: `LensBar` stacks the two and masks the tinted one to
    /// the lens, so whatever is inside it is tinted and the rest plain.
    private func labels(tinted: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { mode, title, icon in
                Label(title, systemImage: icon)
                    .labelStyle(iconsOnly ? AnyLabelStyle(.iconOnly) : AnyLabelStyle(.titleAndIcon))
                    .font(.system(size: 14, weight: .semibold))
                    // A fixed ink rather than `.primary`, which reads as blank once masked.
                    .foregroundStyle(tinted ? Theme.tally : scheme == .dark ? Color.white : Color.black)
                    .padding(.horizontal, iconsOnly ? 13 : 14)
                    .frame(height: Self.height)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
                        if !tinted { frames[mode] = $0 }
                    }
                    .help(title)
                    .accessibilityRepresentation {
                        Button(title) { session.mode = mode }
                            .accessibilityAddTraits(session.mode == mode ? .isSelected : [])
                    }
            }
        }
        .padding(3)
        .coordinateSpace(.named(Self.space))
    }
}

/// Undo/redo and canvas toggles.
struct EditorActions: View {
    @Environment(ProjectSession.self) private var session
    var mode: WorkspaceMode
    @Environment(ScriptSession.self) private var script: ScriptSession?
    @State private var showLayers = false
    /// The room's appearance, read outside the glass (see `iconButton`).
    @Environment(\.colorScheme) private var scheme
    private var ink: Color { scheme == .dark ? .white : .black }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    iconButton("arrow.uturn.backward", "Undo", enabled: session.history.canUndo) { session.undo() }
                    iconButton("arrow.uturn.forward", "Redo", enabled: session.history.canRedo) { session.redo() }
                }
                .glassEffect(.regular.interactive(), in: .capsule)

                if mode == .draw {
                    iconButton(session.onionSkin ? "circle.lefthalf.filled.righthalf.striped.horizontal" : "circle.lefthalf.striped.horizontal",
                               "Onion Skin", enabled: true, active: session.onionSkin) {
                        withAnimation(Theme.snap) { session.onionSkin.toggle() }
                    }
                    .modeGlass()

                    GuidesMenu(ink: ink)
                        .modeGlass()

                    ImportMenu()
                        .foregroundStyle(ink)
                        .modeGlass()

                    iconButton("cube.transparent", "Shot Generator", enabled: session.currentBoard != nil,
                               active: session.currentBoard?.shotGeneratorData != nil) {
                        session.openShotGenerator()
                    }
                    .modeGlass()

                    iconButton("square.3.layers.3d", "Layers", enabled: true, active: showLayers || !session.hiddenLayers.isEmpty) {
                        showLayers.toggle()
                    }
                    .popover(isPresented: $showLayers, arrowEdge: .top) {
                        LayersPanel().environment(session)
                    }
                    .modeGlass()

                    if let script {
                        iconButton("text.page", "Script", enabled: true, active: script.showPanel && !session.showInspector) {
                            withAnimation(Theme.morph) {
                                script.showPanel = !(script.showPanel && !session.showInspector)
                                if script.showPanel { session.showInspector = false }
                            }
                        }
                        .modeGlass()
                    }

                    iconButton("sidebar.right", "Inspector", enabled: true, active: session.showInspector) {
                        withAnimation(Theme.morph) {
                            session.showInspector.toggle()
                            if session.showInspector { script?.showPanel = false }
                        }
                    }
                    .modeGlass()
                }
                if mode == .overview {
                    iconButton("printer", "Print or Export to PDF", enabled: !session.boards.isEmpty) {
                        session.pdfExportRequested = true
                    }
                    .modeGlass()
                }
            }
        }
        .animation(.smooth(duration: 0.28), value: mode)
    }

    private func iconButton(_ symbol: String, _ label: String, enabled: Bool, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                // The room's own ink, not `.primary`: glass re-adapts `.primary` as it
                // dematerializes, which blanked every icon the moment a mode change began,
                // leaving empty glass behind until it had faded.
                .foregroundStyle(active ? Theme.tally : ink)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
        .help(label)
    }
}

private extension View {
    /// A toolbar button that comes and goes with the mode. Its glass materializes and
    /// dematerializes in place while the icon fades: the container's default morph shrank each
    /// circle towards its neighbours, and with a scale transition on top the shrunk glass was
    /// left behind for a few frames after its icon had gone.
    func modeGlass() -> some View {
        glassEffect(.regular.interactive(), in: .circle)
            .glassEffectTransition(.materialize)
            .transition(.opacity)
    }
}

/// Lets one Label switch between icon-only and title-and-icon without changing view identity.
private struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView
    init<S: LabelStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

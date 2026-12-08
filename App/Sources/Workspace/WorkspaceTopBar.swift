import SwiftUI
import StoryboardKit

/// Floating glass chrome: back, title + position, and the Draw / Boards / Play switch.
struct WorkspaceTopBar: View {
    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    @Environment(\.dismiss) private var dismiss
    var dim: Double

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

            ModeSwitcher()

            Spacer(minLength: 20)

            EditorActions()
                .frame(minWidth: 320, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
    }

    private var positionLine: String {
        guard let b = session.currentBoard else { return "" }
        let scene = script.map { "SCENE \($0.sceneIndex + 1) · " } ?? ""
        return "\(scene)BOARD \(b.number)/\(session.boards.count) · SHOT \(b.shot) · \(Timing.format(ms: b.time))"
    }
}

struct ModeSwitcher: View {
    @Environment(ProjectSession.self) private var session
    @Namespace private var pill

    private let items: [(WorkspaceMode, String, String)] = [
        (.draw, "Draw", "pencil.tip"),
        (.overview, "Boards", "square.grid.2x2"),
        (.screening, "Play", "play.fill"),
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { mode, title, icon in
                let selected = session.mode == mode
                Button {
                    session.mode = mode
                } label: {
                    Label(title, systemImage: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(.primary.opacity(0.12))
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .keyboardShortcut(KeyEquivalent(Character("\(index(of: mode) + 1)")), modifiers: .command)
            }
        }
        .padding(3)
        .glassEffect(.regular.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: session.mode)
    }

    private func index(of mode: WorkspaceMode) -> Int { items.firstIndex { $0.0 == mode } ?? 0 }
}

/// Undo/redo and canvas toggles.
struct EditorActions: View {
    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    @State private var showLayers = false

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    iconButton("arrow.uturn.backward", "Undo", enabled: session.history.canUndo) { session.undo() }
                        .keyboardShortcut("z", modifiers: .command)
                    iconButton("arrow.uturn.forward", "Redo", enabled: session.history.canRedo) { session.redo() }
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                }
                .glassEffect(.regular.interactive(), in: .capsule)

                if session.mode == .draw {
                    iconButton(session.onionSkin ? "circle.lefthalf.filled.righthalf.striped.horizontal" : "circle.lefthalf.striped.horizontal",
                               "Onion Skin", enabled: true, active: session.onionSkin) {
                        withAnimation(Theme.snap) { session.onionSkin.toggle() }
                    }
                    .keyboardShortcut("o", modifiers: [])
                    .glassEffect(.regular.interactive(), in: .circle)
                    .transition(.scale.combined(with: .opacity))

                    GuidesMenu()
                        .glassEffect(.regular.interactive(), in: .circle)
                        .transition(.scale.combined(with: .opacity))

                    ImportMenu()
                        .glassEffect(.regular.interactive(), in: .circle)
                        .transition(.scale.combined(with: .opacity))

                    iconButton("square.3.layers.3d", "Layers", enabled: true, active: showLayers || !session.hiddenLayers.isEmpty) {
                        showLayers.toggle()
                    }
                    .popover(isPresented: $showLayers, arrowEdge: .top) {
                        LayersPanel().environment(session)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .transition(.scale.combined(with: .opacity))

                    if let script {
                        iconButton("text.page", "Script", enabled: true, active: script.showPanel && !session.showInspector) {
                            withAnimation(Theme.morph) {
                                script.showPanel = !(script.showPanel && !session.showInspector)
                                if script.showPanel { session.showInspector = false }
                            }
                        }
                        .keyboardShortcut("s", modifiers: [.command, .shift])
                        .glassEffect(.regular.interactive(), in: .circle)
                        .transition(.scale.combined(with: .opacity))
                    }

                    iconButton("sidebar.right", "Inspector", enabled: true, active: session.showInspector) {
                        withAnimation(Theme.morph) {
                            session.showInspector.toggle()
                            if session.showInspector { script?.showPanel = false }
                        }
                    }
                    .keyboardShortcut("i", modifiers: .command)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .animation(Theme.snap, value: session.mode)
    }

    private func iconButton(_ symbol: String, _ label: String, enabled: Bool, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .foregroundStyle(active ? Theme.tally : .primary)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
        .help(label)
    }
}

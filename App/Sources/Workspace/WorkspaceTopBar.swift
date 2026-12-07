import SwiftUI
import StoryboardKit

/// Floating glass chrome: back, title + position, and the Draw / Boards / Play switch.
struct WorkspaceTopBar: View {
    @Environment(ProjectSession.self) private var session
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
                Text(session.name)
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

            // Right side is filled by editor tools in later milestones; keep balance.
            Color.clear.frame(width: 160, height: 1)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
    }

    private var positionLine: String {
        guard let b = session.currentBoard else { return "" }
        return "BOARD \(b.number)/\(session.boards.count) · SHOT \(b.shot) · \(Timing.format(ms: b.time))"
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

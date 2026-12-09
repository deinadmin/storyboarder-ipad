import SwiftUI
import StoryboardKit

/// All boards on a dim stage, grouped into shots under sticky glass headers.
struct OverviewGrid: View {
    @Environment(ProjectSession.self) private var session
    var namespace: Namespace.ID

    struct ShotGroup: Identifiable {
        var id: Int { shot }
        var shot: Int
        var indices: [Int]
    }

    private var groups: [ShotGroup] {
        var result: [ShotGroup] = []
        for (i, board) in session.boards.enumerated() {
            let shot = Timing.shotNumber(board.shot)
            if result.last?.shot == shot { result[result.count - 1].indices.append(i) }
            else { result.append(ShotGroup(shot: shot, indices: [i])) }
        }
        return result
    }

    private var hasShots: Bool { session.boards.contains { $0.newShot } }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: 26, alignment: .top)],
                      spacing: 30, pinnedViews: hasShots ? [.sectionHeaders] : []) {
                if hasShots {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.indices, id: \.self) { card($0) }
                        } header: {
                            ShotHeader(group: group)
                        }
                    }
                } else {
                    ForEach(session.boards.indices, id: \.self) { card($0) }
                }
            }
            .padding(.horizontal, 40)
            .padding(.top, 92)
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
    }

    private func card(_ index: Int) -> some View {
        let board = session.boards[index]
        return OverviewCard(board: board, isCurrent: index == session.currentIndex, namespace: namespace)
            .onTapGesture {
                session.select(index)
                session.mode = .draw
            }
            .id(board.uid)
    }
}

private struct ShotHeader: View {
    @Environment(ProjectSession.self) private var session
    let group: OverviewGrid.ShotGroup

    var body: some View {
        let duration = group.indices.reduce(0.0) { $0 + session.file.duration(of: session.boards[$1]) }
        HStack {
            Text("SHOT \(group.shot)")
                .font(Theme.mono(12, weight: .bold))
                .tracking(1.5)
            Text("\(group.indices.count) \(group.indices.count == 1 ? "board" : "boards") · \(Timing.shortSeconds(ms: duration))")
                .font(Theme.mono(11))
                .opacity(0.55)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}

private struct OverviewCard: View {
    let board: Board
    var isCurrent: Bool
    var namespace: Namespace.ID
    @Environment(ProjectSession.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            BoardImage(board: board, maxPixel: 640)
                .clipShape(.rect(cornerRadius: 4))
                .matchedGeometryEffect(id: board.uid, in: namespace)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Theme.tally, lineWidth: 2.5)
                        .padding(-4)
                        .opacity(isCurrent ? 1 : 0)
                }
                .shadow(color: .white.opacity(isCurrent ? 0.22 : 0.08), radius: isCurrent ? 34 : 20)

            HStack(alignment: .firstTextBaseline) {
                Text(board.shot)
                    .font(Theme.mono(13, weight: .bold))
                Spacer()
                Text(Timing.shortSeconds(ms: session.file.duration(of: board)))
                    .font(Theme.mono(11))
                    .opacity(0.5)
                if board.audio != nil {
                    Image(systemName: "waveform").font(.caption2).opacity(0.6)
                }
            }
            .foregroundStyle(.primary)

            if !board.dialogue.isEmpty || !board.action.isEmpty {
                Text(board.dialogue.isEmpty ? board.action : board.dialogue)
                    .font(.system(size: 13, design: .serif).italic())
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .lineLimit(2)
            }
        }
        .contentShape(.rect)
        .hoverEffect(.lift)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Play mode — a darkened screening room. (Timed playback with audio arrives in M7.)
struct ScreeningView: View {
    @Environment(ProjectSession.self) private var session
    var namespace: Namespace.ID

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            if let board = session.currentBoard {
                VStack(spacing: 28) {
                    BoardImage(board: board, maxPixel: 2048)
                        .matchedGeometryEffect(id: board.uid, in: namespace)
                        .shadow(color: .white.opacity(0.18), radius: 60)
                        .padding(.horizontal, 60)
                    Text(board.dialogue)
                        .font(.system(size: 22, weight: .medium, design: .serif))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .frame(minHeight: 60)
                        .contentTransition(.opacity)
                }
                .padding(.vertical, 50)
            }
        }
        .contentShape(.rect)
        .onTapGesture { session.mode = .draw }
    }
}

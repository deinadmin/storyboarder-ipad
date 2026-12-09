import SwiftUI
import StoryboardKit

/// All boards on a dim stage, grouped into shots under sticky glass headers.
struct OverviewGrid: View {
    @Environment(ProjectSession.self) private var session
    /// Boards is the mode on screen; when it isn't, the cards gather under the flying board.
    var active: Bool
    /// The current board is in flight, so its card waits empty for it to land.
    var flying: Bool
    /// Where the cards gather (the other mode's board rect).
    var focus: CGRect
    var frames: CardFrames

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
        ScrollViewReader { proxy in
            grid
                .onAppear {
                    if let uid = session.currentBoard?.uid { proxy.scrollTo(uid, anchor: .center) }
                }
        }
        .onPreferenceChange(CardFramesKey.self) { frames.value = $0 }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: 26, alignment: .top)],
                      spacing: 30, pinnedViews: hasShots ? [.sectionHeaders] : []) {
                if hasShots {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.indices, id: \.self) { card($0) }
                        } header: {
                            ShotHeader(group: group).opacity(active ? 1 : 0)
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
        .allowsHitTesting(active)
    }

    private func card(_ index: Int) -> some View {
        let board = session.boards[index]
        let isCurrent = index == session.currentIndex
        let focus = focus, active = active
        let aspect = max(session.aspectRatio, 0.1)
        return OverviewCard(board: board, isCurrent: isCurrent, active: active, hidePicture: isCurrent && flying)
            .onTapGesture {
                session.select(index)
                session.mode = .draw
            }
            // Gathered: every card stacks under the flying board, then fans out to the grid.
            .visualEffect { content, proxy in
                let f = proxy.frame(in: .named(BoardLayout.coordinateSpace))
                return content
                    .scaleEffect(active ? 1 : focus.width / max(f.width, 1), anchor: .top)
                    .offset(x: active ? 0 : focus.midX - f.midX, y: active ? 0 : focus.minY - f.minY)
            }
            // The card's real layout slot, measured outside the gather effect: its picture sits
            // at the top, full width, at the board's aspect.
            .background(
                GeometryReader { g in
                    let f = g.frame(in: .named(BoardLayout.coordinateSpace))
                    Color.clear.preference(key: CardFramesKey.self,
                                           value: [board.uid: CGRect(x: f.minX, y: f.minY, width: f.width, height: f.width / aspect)])
                }
            )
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
    var active: Bool
    var hidePicture: Bool
    @Environment(ProjectSession.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            BoardImage(board: board, maxPixel: 640)
                .clipShape(.rect(cornerRadius: 4))
                .opacity(hidePicture ? 0 : 1)
                .animation(nil, value: hidePicture)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Theme.tally, lineWidth: 2.5)
                        .padding(-4)
                        .opacity(isCurrent && active && !hidePicture ? 1 : 0)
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
            .opacity(active ? 1 : 0)
            .animation(.easeOut(duration: 0.12), value: active)

            if !board.dialogue.isEmpty || !board.action.isEmpty {
                Text(board.dialogue.isEmpty ? board.action : board.dialogue)
                    .font(.system(size: 13, design: .serif).italic())
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .lineLimit(2)
                    .opacity(active ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: active)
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
    var active: Bool
    var flying: Bool

    var body: some View {
        GeometryReader { geo in
            let rect = BoardLayout.screening(in: geo.size, aspect: session.aspectRatio)
            ZStack {
                Color.black.opacity(active ? 0.6 : 0).ignoresSafeArea()
                if let board = session.currentBoard {
                    BoardImage(board: board, maxPixel: 2048)
                        .frame(width: rect.width, height: rect.height)
                        .shadow(color: .white.opacity(0.18), radius: 60)
                        .position(x: rect.midX, y: rect.midY)
                        .opacity(flying ? 0 : 1)
                        .animation(nil, value: flying)
                    Text(board.dialogue)
                        .font(.system(size: 22, weight: .medium, design: .serif))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .frame(width: rect.width)
                        .position(x: rect.midX, y: rect.maxY + 64)
                        .opacity(active ? 1 : 0)
                        .contentTransition(.opacity)
                }
            }
        }
        .contentShape(.rect)
        .onTapGesture { session.mode = .draw }
    }
}

import SwiftUI
import StoryboardKit

/// The bottom film strip: a dark band with sprocket holes, a cut marker at every new shot,
/// and the current board lit. In a script project, pulling it well past either end and letting
/// go opens the scene before or after.
struct FilmStrip: View {
    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    /// Live horizontal content offset, so the sprocket holes travel with the frames like one tape.
    @State private var tapeOffset: CGFloat = 0
    /// True while the last board is current: the strip stays pinned to its end as it grows.
    @State private var pinnedToEnd = false
    @State private var dragging: String?
    @State private var pull = ScenePull()

    private let frameHeight: CGFloat = 56
    private static let addButtonID = "film-strip-add"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(session.boards.enumerated()), id: \.element.uid) { index, board in
                        HStack(spacing: 8) {
                            if board.newShot && index > 0 { CutMarker(height: frameHeight) }
                            StripFrame(board: board, isCurrent: index == session.currentIndex, height: frameHeight)
                                .opacity(dragging == board.uid ? 0.35 : 1)
                                .onTapGesture {
                                    withAnimation(Theme.snap) { session.select(index) }
                                }
                                .contextMenu { menu(index) }
                                .onDrag {
                                    session.beginReorder()
                                    dragging = board.uid
                                    return NSItemProvider(object: board.uid as NSString)
                                }
                                .onDrop(of: [.text], delegate: ReorderDrop(target: board.uid, session: session, dragging: $dragging))
                        }
                        .id(board.uid)
                    }
                    AddBoardButton(height: frameHeight)
                        .id(Self.addButtonID)
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.hidden)
            // Bounces even when the boards don't fill the strip, so a short scene can still be pulled.
            .scrollBounceBehavior(.always, axes: .horizontal)
            .overlay { leader }
            // While parked at the end, growth keeps the trailing edge in place, so a new frame
            // pushes the strip along with it instead of sliding off screen.
            .defaultScrollAnchor(pinnedToEnd ? .trailing : .leading, for: .sizeChanges)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in tapeOffset = x }
            .onScrollGeometryChange(for: CGFloat.self, of: ScenePull.overscroll) { _, o in pull.overscroll = o }
            .onScrollPhaseChange { old, phase in
                if phase == .interacting { pinnedToEnd = false }
                let released = old == .interacting && phase != .interacting && armed
                pull.interacting = phase == .interacting
                if released { switchScene(pull.direction) }
                if phase == .idle { pull.committed = nil }
            }
            .onChange(of: session.currentIndex, initial: true) { _, _ in follow(proxy) }
            .onChange(of: session.boards.count) { _, _ in follow(proxy) }
        }
        .frame(height: frameHeight + 22)
        .padding(.vertical, 10)
        .overlay {
            VStack(spacing: 0) {
                SprocketEdge(color: .white.opacity(0.16), phase: tapeOffset)
                Spacer(minLength: 0)
                SprocketEdge(color: .white.opacity(0.16), phase: tapeOffset)
            }
            .padding(.vertical, 2)
            .clipShape(.rect(cornerRadius: 24))
        }
        .glassEffect(.regular.tint(.black.opacity(0.62)), in: .rect(cornerRadius: 24))
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
        .sensoryFeedback(.selection, trigger: session.currentIndex)
        .sensoryFeedback(.impact(weight: .medium), trigger: armed) { _, now in now }
        .onChange(of: session.store.sceneURL) { _, _ in pull.committed = nil }
    }

    /// The scene a pull in the current direction leads to.
    private var pullTarget: Script.Scene? { pull.committed?.scene ?? script?.neighbor(pull.direction) }

    /// Letting go now would switch scenes.
    private var armed: Bool { pull.armed && pullTarget != nil && script?.isSwitching == false }

    private func switchScene(_ direction: Int) {
        guard let scene = pullTarget else { return }
        pull.committed = (direction, scene)
        script?.step(direction, continuous: true)
    }

    /// The neighbouring scene's leader frame, glued one gap outside the first (or last) board so
    /// it comes in with the tape, then held at the strip's end once the pull is far enough.
    @ViewBuilder
    private var leader: some View {
        let showing = pull.committed != nil || (pull.interacting && pull.overscroll != 0)
        ZStack(alignment: pull.direction < 0 ? .leading : .trailing) {
            Color.clear
            if showing, let scene = pullTarget, let script {
                // Glued to the tape; held at the strip's end while pulled past it, then let ride
                // back out with the tape once the switch is committed.
                let glued = 10 + abs(pull.overscroll) - ScenePull.threshold
                let x = pull.committed != nil ? glued : min(10, glued)
                SceneLeader(scene: scene, locationIndex: script.locationIndex(of: scene), direction: pull.direction,
                            progress: pull.committed != nil ? 1 : pull.progress,
                            lit: armed || pull.committed != nil, height: frameHeight)
                    .offset(x: pull.direction < 0 ? x : -x)
                    .transition(.opacity)
            }
        }
        .clipShape(.rect)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: showing)
    }

    /// Keeps the current board in view. On the last board, run to the very end so the "+" stays
    /// under the finger and new boards can be added in quick succession.
    private func follow(_ proxy: ScrollViewProxy) {
        let isLast = session.currentIndex == session.boards.count - 1
        pinnedToEnd = isLast
        if isLast {
            scrollToEnd(proxy)
        } else if let uid = session.currentBoard?.uid {
            withAnimation(Theme.snap) { proxy.scrollTo(uid, anchor: .center) }
        }
    }

    /// Rides the same spring as the board insertion, so the strip and the new frame move as one.
    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(Theme.morph) { proxy.scrollTo(Self.addButtonID, anchor: .trailing) }
    }
}

extension FilmStrip {
    @ViewBuilder
    private func menu(_ index: Int) -> some View {
        Button("New Board After", systemImage: "plus.rectangle") { session.select(index); session.newBoard() }
        Button("New Board Before", systemImage: "plus.rectangle.on.rectangle") { session.select(index); session.newBoard(before: true) }
        Button("Duplicate", systemImage: "plus.square.on.square") { session.select(index); Task { await session.duplicateBoard() } }
        Button(session.boards[index].newShot ? "Continue Previous Shot" : "Start New Shot", systemImage: "scissors") {
            session.toggleNewShot(index)
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { session.deleteBoards([index]) }
            .disabled(session.boards.count < 2)
    }
}

/// Reorders live as a dragged frame passes over its neighbours; one undo step per drag.
private struct ReorderDrop: DropDelegate {
    let target: String
    let session: ProjectSession
    @Binding var dragging: String?

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        session.liveMove(uid: dragging, toIndexOf: target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        session.endReorder()
        return true
    }

    func dropExited(info: DropInfo) {}
}

/// The "+" at the end of the strip: a blank frame waiting to be drawn.
private struct AddBoardButton: View {
    @Environment(ProjectSession.self) private var session
    var height: CGFloat

    var body: some View {
        Button {
            session.select(session.boards.count - 1)
            session.newBoard()
        } label: {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                .foregroundStyle(.white.opacity(0.35))
                .aspectRatio(session.aspectRatio, contentMode: .fit)
                .frame(height: height)
                .overlay(Image(systemName: "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white.opacity(0.7)))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .accessibilityLabel("New board")
    }
}

private struct StripFrame: View {
    let board: Board
    var isCurrent: Bool
    var height: CGFloat

    var body: some View {
        BoardImage(board: board, maxPixel: 256)
            .frame(height: height)
            .clipShape(.rect(cornerRadius: 4))
            .overlay(alignment: .bottomLeading) {
                Text(board.shot)
                    .font(Theme.mono(9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.black.opacity(0.55), in: .rect(cornerRadius: 3))
                    .padding(3)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isCurrent ? Theme.tally : .white.opacity(0.1), lineWidth: isCurrent ? 2 : 0.5)
                    .padding(-1.5)
            }
            .shadow(color: isCurrent ? Theme.tally.opacity(0.55) : .clear, radius: 10)
            .zIndex(isCurrent ? 1 : 0)
            .animation(Theme.snap, value: isCurrent)
            .hoverEffect(.lift)
            .accessibilityElement()
            .accessibilityLabel(accessibilityText)
            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }

    private var accessibilityText: String {
        var s = "Board \(board.number), shot \(board.shot)"
        if !board.dialogue.isEmpty { s += ", dialogue: \(board.dialogue)" }
        return s
    }
}

/// A splice mark between shots.
private struct CutMarker: View {
    var height: CGFloat
    var body: some View {
        Capsule()
            .fill(Theme.tally.opacity(0.85))
            .frame(width: 2, height: height + 10)
            .padding(.horizontal, 3)
            .accessibilityHidden(true)
    }
}

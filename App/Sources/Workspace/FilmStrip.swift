import SwiftUI
import StoryboardKit

/// The bottom film strip: a dark band with sprocket holes, a cut marker at every new shot,
/// and the current board raised and lit.
struct FilmStrip: View {
    @Environment(ProjectSession.self) private var session
    @State private var scrolledID: String?
    @State private var dragging: String?

    private let frameHeight: CGFloat = 56

    var body: some View {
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
            }
            .padding(.horizontal, 22)
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollPosition(id: $scrolledID, anchor: .center)
        .frame(height: frameHeight + 22)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { SprocketEdge(color: .white.opacity(0.16)).padding(.horizontal, 18).padding(.top, 2) }
        .overlay(alignment: .bottom) { SprocketEdge(color: .white.opacity(0.16)).padding(.horizontal, 18).padding(.bottom, 2) }
        .glassEffect(.regular.tint(.black.opacity(0.62)), in: .rect(cornerRadius: 24))
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
        .sensoryFeedback(.selection, trigger: session.currentIndex)
        .onChange(of: session.currentIndex, initial: true) { _, _ in
            withAnimation(Theme.snap) { scrolledID = session.currentBoard?.uid }
        }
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
        .keyboardShortcut("n", modifiers: [])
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
            .scaleEffect(isCurrent ? 1.14 : 1)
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

import SwiftUI
import StoryboardKit

/// The bottom film strip: a dark band with sprocket holes, a cut marker at every new shot,
/// and the current board lit. In a script project, pulling it well past either end and letting
/// go rolls the tape on to the scene before or after.
struct FilmStrip: View {
    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    /// Live horizontal content offset, so the sprocket holes travel with the frames like one tape.
    @State private var tapeOffset: CGFloat = 0
    @State private var geometry: ScrollGeometry?
    /// Added to the sprocket phase so the holes carry on from where a scene roll left them.
    @State private var sprocketBias: CGFloat = 0
    /// True while the last board is current: the strip stays pinned to its end as it grows.
    @State private var pinnedToEnd = false
    @State private var dragging: String?
    @State private var pull = ScenePull()
    @State private var roll: TapeRoll?
    /// Sets the live strip's offset exactly, to hand over from a scene roll without a jump.
    @State private var position = ScrollPosition(edge: .leading)

    private let frameHeight: CGFloat = 56
    /// Space before the first board and after the "+": the strip runs edge to edge, the boards
    /// stay clear of the screen's edges.
    static let inset: CGFloat = 34
    private static let addButtonID = "film-strip-add"

    var body: some View {
        TimelineView(.animation(paused: roll == nil)) { timeline in
            strip(at: timeline.date)
        }
        // A band of tape running the full width of the screen, off both edges.
        .glassEffect(.regular.tint(.black.opacity(0.62)), in: .rect)
        .padding(.bottom, 10)
        .sensoryFeedback(.selection, trigger: session.currentIndex)
        .sensoryFeedback(.impact(weight: .medium), trigger: armed) { _, now in now }
    }

    private func strip(at date: Date) -> some View {
        let phase = roll?.sprocketPhase(at: date) ?? tapeOffset + sprocketBias
        return ZStack {
            ScrollViewReader { proxy in
                live(proxy)
            }
            // Hidden through a scene roll; it takes over from the still tapes at rest.
            .opacity(roll == nil ? 1 : 0)
            .allowsHitTesting(roll == nil)
            if let roll {
                rollingTape(roll, at: date)
            }
        }
        .clipShape(.rect)
        // The workspace animates a scene change; the strip's own roll is the only motion here.
        .transaction { if roll != nil { $0.animation = nil } }
        .frame(height: frameHeight + 22)
        .padding(.vertical, 10)
        .overlay {
            VStack(spacing: 0) {
                SprocketEdge(color: .white.opacity(0.16), phase: phase)
                Spacer(minLength: 0)
                SprocketEdge(color: .white.opacity(0.16), phase: phase)
            }
            .padding(.vertical, 2)
        }
    }

    private func live(_ proxy: ScrollViewProxy) -> some View {
        ScrollView(.horizontal) {
            // Eager: a lazy stack could fail to draw any frames after a scene roll swapped its
            // contents under it, leaving the strip blank. Scenes hold tens of boards, not thousands.
            HStack(spacing: 8) {
                ForEach(Array(session.boards.enumerated()), id: \.element.uid) { index, board in
                    HStack(spacing: 8) {
                        if board.newShot && index > 0 { CutMarker(height: frameHeight) }
                        StripFrame(board: board, isCurrent: index == session.currentIndex, height: frameHeight)
                            .opacity(dragging == board.uid ? 0.35 : 1)
                            .onTapGesture {
                                withAnimation(Theme.snap) { session.select(index) }
                            }
                            .contextMenu { BoardMenu(index: index) }
                            .onDrag {
                                session.beginReorder()
                                dragging = board.uid
                                return NSItemProvider(object: board.uid as NSString)
                            }
                            .onDrop(of: [.text], delegate: ReorderDrop(target: board.uid, session: session, dragging: $dragging))
                    }
                    .id(board.uid)
                }
                // The end margin belongs to the + itself, so scrolling it to the trailing edge
                // keeps that margin instead of parking the button flush against the edge.
                AddBoardButton(height: frameHeight)
                    .padding(.trailing, Self.inset)
                    .id(Self.addButtonID)
            }
            .padding(.leading, Self.inset)
            // As tall as the strip, as the lazy stack was, so the scroll view doesn't shrink to
            // the frames and clip the selection's outline and glow or the leader's border.
            .frame(maxHeight: .infinity)
        }
        .scrollPosition($position)
        .scrollIndicators(.hidden)
        // Bounces even when the boards don't fill the strip, so a short scene can still be pulled.
        .scrollBounceBehavior(.always, axes: .horizontal)
        .overlay { leader }
        // While parked at the end, growth keeps the trailing edge in place, so a new frame
        // pushes the strip along with it instead of sliding off screen.
        .defaultScrollAnchor(pinnedToEnd ? .trailing : .leading, for: .sizeChanges)
        .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, g in
            geometry = g
            tapeOffset = g.contentOffset.x
            pull.overscroll = ScenePull.overscroll(g)
        }
        .onScrollPhaseChange { old, phase in
            if phase == .interacting { pinnedToEnd = false }
            let released = old == .interacting && phase != .interacting && armed
            pull.interacting = phase == .interacting
            if released { rollToScene(pull.direction) }
        }
        // Halfway to a switch, start opening the scene, so its frames are ready to follow the
        // old ones on when the pull is let go.
        .onChange(of: pull.progress >= 0.5 && pull.interacting) { _, near in
            if near, roll == nil, pullTarget != nil { script?.prefetch(pull.direction, continuous: true) }
        }
        .onChange(of: script?.opening) { _, opening in
            if let opening { rollToJump(opening) }
        }
        .onChange(of: session.currentIndex, initial: true) { _, _ in follow(proxy) }
        .onChange(of: session.boards.count) { _, _ in follow(proxy) }
    }

    /// The scene a pull in the current direction leads to.
    private var pullTarget: Script.Scene? { script?.neighbor(pull.direction) }

    /// Letting go now would switch scenes.
    private var armed: Bool { roll == nil && pull.armed && pullTarget != nil && script?.isSwitching == false }

    /// Where the leader sits when the pull is `overscroll` long: just off the screen's edge at
    /// rest, then drawn in with the tape, a gap ahead of the first (or last) board, until it
    /// reaches the boards' inset at the threshold. There it stays, however far the pull goes.
    private static func leaderInset(_ overscroll: CGFloat) -> CGFloat {
        min(inset, inset + abs(overscroll) - ScenePull.threshold)
    }

    /// Let go past the threshold: the old tape and the leader roll on the way they were pulled
    /// while the neighbouring scene opens, then its frames follow them on.
    private func rollToScene(_ direction: Int) {
        guard let script, let scene = pullTarget, let width = geometry?.containerSize.width else { return }
        let next = TapeRoll(sign: direction < 0 ? 1 : -1, leader: scene,
                            locationIndex: script.locationIndex(of: scene), old: session,
                            oldOffset: tapeOffset, leaderInset: Self.leaderInset(pull.overscroll),
                            sprocketPhase: tapeOffset + sprocketBias, width: width, start: .now,
                            landsAtEnd: direction < 0)
        roll = next
        script.step(direction, continuous: true)
        Task {
            // The scene didn't open (an error is shown): bring the strip back.
            try? await Task.sleep(for: .seconds(4))
            if roll?.id == next.id, roll?.arrival == nil { roll = nil }
        }
    }

    /// Where a strip whose content is `contentWidth` wide rests: at its start for a scene
    /// opened on its first board, run to its end for one opened on its last.
    /// A switch asked for some other way (the scene list, a menu, a key) rolls the tape the
    /// same way, as if the scene were the next one along: only what is on the strip rolls
    /// off, the leader right behind it, and the new scene rolls on from the far side.
    private func rollToJump(_ opening: ScriptSession.Opening) {
        guard roll == nil, let script, opening.index != script.sceneIndex,
              script.script.scenes.indices.contains(opening.index),
              let width = geometry?.containerSize.width else { return }
        let scene = script.script.scenes[opening.index]
        let sign: CGFloat = opening.index < script.sceneIndex ? 1 : -1
        let items = Self.tapeItems(session, height: frameHeight)
        guard let shown = Self.shown(items, in: tapeOffset...(tapeOffset + width)) else { return }
        // A frame gap ahead of the first (or behind the last) frame on the strip, as at the end of
        // a pull, and never on the strip before it starts to move.
        let leaderInset = sign > 0
            ? items[shown.lowerBound].lowerBound - tapeOffset - ScenePull.threshold
            : width - (items[shown.upperBound].upperBound - tapeOffset) - ScenePull.threshold
        roll = TapeRoll(sign: sign, leader: scene, locationIndex: script.locationIndex(of: scene), old: session,
                        oldOffset: tapeOffset, leaderInset: min(leaderInset, Self.inset - ScenePull.threshold),
                        sprocketPhase: tapeOffset + sprocketBias, width: width, start: .now,
                        oldShown: shown, landsAtEnd: opening.atEnd)
        let id = roll?.id
        Task {
            try? await Task.sleep(for: .seconds(4))
            if roll?.id == id, roll?.arrival == nil { roll = nil }
        }
    }

    /// Where each of a tape's items (every frame with its cut marker, then the "+") sits in its
    /// content, laid out as `StillTape` and the live strip lay them out.
    private static func tapeItems(_ session: ProjectSession, height: CGFloat) -> [ClosedRange<CGFloat>] {
        let frame = height * session.aspectRatio, marker: CGFloat = 8, gap: CGFloat = 8
        var x = inset
        var items: [ClosedRange<CGFloat>] = []
        for (index, board) in session.boards.enumerated() {
            let start = x
            if board.newShot && index > 0 { x += marker + gap }
            items.append(start...(x + frame))
            x += frame + gap
        }
        items.append(x...(x + frame))
        return items
    }

    /// The items that show at least in part through `window` (content coordinates).
    private static func shown(_ items: [ClosedRange<CGFloat>], in window: ClosedRange<CGFloat>) -> ClosedRange<Int>? {
        guard let first = items.firstIndex(where: { $0.upperBound > window.lowerBound }),
              let last = items.lastIndex(where: { $0.lowerBound < window.upperBound }), first <= last else { return nil }
        return first...last
    }

    private func restLeading(contentWidth: CGFloat, atEnd: Bool, width: CGFloat) -> CGFloat {
        atEnd ? min(0, width - contentWidth) : 0
    }

    /// The new scene's frames are laid out: roll them on from just off the strip, on the side the
    /// tape is coming from, timed to come to rest just as the last of the old tape leaves.
    private func arrive(contentWidth: CGFloat) {
        guard var r = roll, r.arrival == nil else { return }
        let rest = restLeading(contentWidth: contentWidth, atEnd: r.landsAtEnd, width: r.width)
        // Only what will be on the strip at rest rolls on, so a long scene's far end doesn't stream past.
        let items = Self.tapeItems(session, height: frameHeight)
        let shown = Self.shown(items, in: -rest...(r.width - rest)) ?? 0...(items.count - 1)
        // Starting off the strip: its leading item clear of the edge it comes in from.
        let distance = r.sign > 0
            ? max(0, rest + items[shown.upperBound].upperBound)
            : max(0, r.width - rest - items[shown.lowerBound].lowerBound)
        let now = Date.now
        // A beat after the old tape has gone, so the new one is clearly the last thing to land.
        let start = max(now, r.outEnd.addingTimeInterval(0.08 - TapeRoll.settleDuration(distance)))
        r.arrival = TapeRoll.Arrival(time: start, from: r.outRun(at: start), distance: distance, restLeading: rest,
                                     shown: shown)
        roll = r
        // Meanwhile the live strip goes straight to the same resting place, out of sight.
        position.scrollTo(x: -rest)
        let end = max(r.settleEnd ?? now, r.outEnd)
        Task {
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            await handOver(r.id, offset: -rest)
        }
    }

    /// Both tapes are at rest: give the strip back to the live scroll view once it is exactly
    /// where the still tape shows it, so the swap can't be seen.
    private func handOver(_ id: UUID, offset: CGFloat) async {
        for _ in 0..<20 {
            guard roll?.id == id else { return }
            if abs(tapeOffset - offset) < 0.5 { break }
            position.scrollTo(x: offset)
            try? await Task.sleep(for: .milliseconds(16))
        }
        guard let r = roll, r.id == id else { return }
        sprocketBias = r.sprocketPhase(at: .distantFuture) - tapeOffset
        pinnedToEnd = session.currentIndex == session.boards.count - 1
        roll = nil
    }

    /// The old scene's frames and the leader, running on the way the tape was pulled, and the
    /// new scene's frames following them on.
    private func rollingTape(_ roll: TapeRoll, at date: Date) -> some View {
        let out = roll.outRun(at: date)
        let arrived = roll.old !== session
        return ZStack {
            // Each piece hangs off a strip-sized frame, so a tape longer than the strip overflows
            // it instead of widening (and so re-centring) the whole strip.
            if date < roll.outEnd {
                pinned(.leading) {
                    StillTape(session: roll.old, height: frameHeight, shown: roll.oldShown)
                        .offset(x: -roll.oldOffset + roll.sign * out)
                }
                pinned(roll.sign > 0 ? .leading : .trailing) {
                    SceneLeader(scene: roll.leader, locationIndex: roll.locationIndex, direction: roll.sign > 0 ? -1 : 1,
                                progress: 1, lit: true, height: frameHeight)
                        .offset(x: roll.sign * (roll.leaderInset + out))
                }
            }
            if arrived {
                // Measured off the strip first, then rolled on from the side the tape comes from.
                pinned(.leading) {
                    StillTape(session: session, height: frameHeight, shown: roll.arrival?.shown)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { arrive(contentWidth: $0) }
                        .offset(x: roll.incomingLeading(at: date) ?? -10_000)
                        .opacity(roll.arrival == nil ? 0 : 1)
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// The neighbouring scene's leader frame while the strip is pulled past its end: drawn in
    /// from off the screen's edge, held at the boards' inset once the pull is far enough.
    @ViewBuilder
    private var leader: some View {
        // Follows the overscroll all the way, so letting go short of the threshold draws it back
        // off the screen with the tape. Let go past it, the rolling tape takes over in place.
        ZStack(alignment: pull.direction < 0 ? .leading : .trailing) {
            Color.clear
            if roll == nil, pull.overscroll != 0, let scene = pullTarget, let script {
                let x = Self.leaderInset(pull.overscroll)
                SceneLeader(scene: scene, locationIndex: script.locationIndex(of: scene), direction: pull.direction,
                            progress: pull.progress, lit: armed, height: frameHeight)
                    .offset(x: pull.direction < 0 ? x : -x)
            }
        }
        .clipShape(.rect)
        .allowsHitTesting(false)
    }

    /// Keeps the current board in view. On the last board, run to the very end so the "+" stays
    /// under the finger and new boards can be added in quick succession.
    /// `content` at its own size against one edge of the strip, overflowing past the other.
    private func pinned(_ alignment: Alignment, @ViewBuilder _ content: () -> some View) -> some View {
        Color.clear.overlay(alignment: alignment, content: content)
    }

    private func follow(_ proxy: ScrollViewProxy) {
        // A scene roll places the strip itself.
        guard roll == nil else { return }
        let isLast = session.currentIndex == session.boards.count - 1
        pinnedToEnd = isLast
        if isLast {
            // Rides the same spring as the board insertion, so the strip and the new frame move as one.
            // Rides the same spring as the board insertion, so the strip and the new frame move as one.
            withAnimation(Theme.morph) { proxy.scrollTo(Self.addButtonID, anchor: .trailing) }
        } else if let uid = session.currentBoard?.uid {
            withAnimation(Theme.snap) { proxy.scrollTo(uid, anchor: .center) }
        }
    }
}

/// A still copy of a scene's frames, laid out like the live strip, for rolling its tape off the
/// strip once the live strip has moved on to the next scene.
private struct StillTape: View {
    let session: ProjectSession
    var height: CGFloat
    /// The items drawn (frames, then the "+" at `boards.count`); the others keep their place unseen.
    var shown: ClosedRange<Int>? = nil

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(session.boards.enumerated()), id: \.element.uid) { index, board in
                HStack(spacing: 8) {
                    if board.newShot && index > 0 { CutMarker(height: height) }
                    StripFrame(board: board, isCurrent: index == session.currentIndex, height: height)
                }
                .opacity(shows(index) ? 1 : 0)
            }
            AddBoardButton(height: height)
                .opacity(shows(session.boards.count) ? 1 : 0)
        }
        .padding(.horizontal, FilmStrip.inset)
        .fixedSize()
        .environment(session)
    }

    private func shows(_ item: Int) -> Bool { shown?.contains(item) ?? true }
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
        .pointerLift()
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
            .pointerLift()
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

/// The actions on one board, shared by the film strip and the boards overview.
struct BoardMenu: View {
    @Environment(ProjectSession.self) private var session
    let index: Int

    var body: some View {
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

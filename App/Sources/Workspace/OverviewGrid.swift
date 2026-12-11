import SwiftUI
import StoryboardKit

/// All boards on a dim stage, grouped into shots under sticky glass headers.
struct OverviewGrid: View {
    @Environment(ProjectSession.self) private var session
    /// Boards is the mode on screen. When it isn't, the cards are faded out where they lie:
    /// only the current board moves (it flies), the rest fade in and out in place.
    var active: Bool
    /// The current board is in flight, so its card waits empty for it to land.
    var flying: Bool
    var frames: CardFrames
    /// The board being dragged to a new place, by uid.
    @State private var dragging: String?

    /// A card's slot, keyed by its board (not its position) so a moved board glides to its place.
    private struct Slot: Identifiable {
        var index: Int
        var id: String
    }

    private func slots(_ indices: some Sequence<Int>) -> [Slot] {
        indices.map { Slot(index: $0, id: session.boards[$0].uid) }
    }

    /// How the cards (and shot headers) fade as Boards comes in and goes.
    static func fade(_ active: Bool) -> Animation {
        active ? .easeOut(duration: 0.3) : .easeOut(duration: 0.16)
    }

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
                            ForEach(slots(group.indices)) { card($0.index) }
                        } header: {
                            ShotHeader(group: group)
                                .opacity(active ? 1 : 0)
                                .animation(Self.fade(active), value: active)
                        }
                    }
                } else {
                    ForEach(slots(session.boards.indices)) { card($0.index) }
                }
            }
            .padding(.horizontal, 40)
            .padding(.top, Chrome.top(92))
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        // A board let go between cards still lands (and ends the drag's undo step).
        .onDrop(of: [.text], delegate: ReorderEnd(session: session, dragging: $dragging))
        .allowsHitTesting(active)
        .onChange(of: active) { _, a in if !a { dragging = nil } }
    }

    private func card(_ index: Int) -> some View {
        let board = session.boards[index]
        let isCurrent = index == session.currentIndex
        let aspect = max(session.aspectRatio, 0.1)
        return OverviewCard(board: board, isCurrent: isCurrent, active: active, hidePicture: isCurrent && flying)
            .onTapGesture {
                session.select(index)
                session.mode = .draw
            }
            .contextMenu { BoardMenu(index: index) }
            .opacity(dragging == board.uid ? 0.35 : 1)
            // Drag a card (long-press first on the iPad) and the others make room as it passes;
            // one undo step per drag.
            .onDrag {
                session.beginReorder()
                dragging = board.uid
                return NSItemProvider(object: board.uid as NSString)
            }
            .onDrop(of: [.text], delegate: ReorderDrop(target: board.uid, session: session, dragging: $dragging))
            // The card's layout slot: its picture sits at the top, full width, at the board's aspect.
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

/// Ends a board drag dropped on the grid but not on a card.
private struct ReorderEnd: DropDelegate {
    let session: ProjectSession
    @Binding var dragging: String?

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        guard dragging != nil else { return false }
        dragging = nil
        session.endReorder()
        return true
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
                // Lit from a plain shape behind the picture: a shadow on the image itself would
                // mean an offscreen pass over every picture while the cards fade.
                .background {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.white)
                        .shadow(color: .white.opacity(isCurrent ? 0.22 : 0.08), radius: isCurrent ? 34 : 20)
                        .opacity(hidePicture ? 0 : 1)
                        .animation(nil, value: hidePicture)
                }
                // The selection ring comes in as soon as Boards does, around the card the board
                // is flying into, rather than waiting for it to land.
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Theme.tally, lineWidth: 2.5)
                        .padding(-4)
                        .opacity(isCurrent && active ? 1 : 0)
                        .scaleEffect(isCurrent && active ? 1 : 1.04)
                        .animation(.snappy(duration: 0.28).delay(isCurrent && active ? 0.08 : 0), value: active)
                }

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
        // Every card fades where it lies; nothing but the flying board moves.
        .opacity(active ? 1 : 0)
        .animation(OverviewGrid.fade(active), value: active)
        .contentShape(.rect)
        .pointerLift()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Play mode — a darkened screening room with timed playback, board sound and a transport.
struct ScreeningView: View {
    @Environment(ProjectSession.self) private var session
    var active: Bool
    var flying: Bool
    /// Pulled away far enough: leave Play, flying the board from `CGRect` (where the finger let
    /// go of it, in workspace coordinates) back to the canvas.
    var close: (CGRect) -> Void = { _ in }
    /// The icon briefly shown where a tap landed (previous / play-pause / next).
    @State private var flash: TapFlash?
    /// How far the board has been pulled, while a finger drags it (or after letting go far
    /// enough, until the flight takes over from right there).
    @State private var pull: CGSize = .zero
    @State private var closing = false

    struct TapFlash: Equatable {
        var symbol: String
        var zone: Int   // 0 left, 1 middle, 2 right
        var id = UUID()
    }

    /// How far a pull must go (or be flung) to close Play.
    private static let closeDistance: CGFloat = 140
    private static let closeFling: CGFloat = 520

    /// How far the board can be pulled at most, however far the finger goes.
    private static let pullReach: CGFloat = 340

    /// Friction: the board lags the finger from the start (8 pt for every 10) and slows more
    /// and more the further it has been pulled, easing towards `pullReach` (keeping the direction).
    static func withFriction(_ t: CGSize) -> CGSize {
        let d = hypot(t.width, t.height)
        guard d > 0 else { return .zero }
        let eased = pullReach * (1 - exp(-0.8 * d / pullReach))
        return CGSize(width: t.width * eased / d, height: t.height * eased / d)
    }

    /// 0 at rest, 1 as the board nears the end of its reach.
    private func progress(_ pull: CGSize, in size: CGSize) -> CGFloat {
        min(hypot(pull.width, pull.height) / (Self.pullReach * 0.9), 1)
    }

    /// The board's rect when pulled: following the finger and shrinking with distance.
    private func pulledRect(_ rect: CGRect, pull: CGSize, in size: CGSize) -> CGRect {
        let scale = 1 - 0.5 * progress(pull, in: size)
        let w = rect.width * scale, h = rect.height * scale
        return CGRect(x: rect.midX + pull.width - w / 2, y: rect.midY + pull.height - h / 2, width: w, height: h)
    }

    /// The transport and a margin round it: not a tap zone, nor a place to start pulling.
    private func transportArea(in size: CGSize) -> CGRect {
        CGRect(x: size.width / 2 - 400, y: size.height - 52 - 50, width: 800, height: 100)
    }

    var body: some View {
        GeometryReader { geo in
            let rect = BoardLayout.screening(in: geo.size, aspect: session.aspectRatio)
            let p = progress(pull, in: geo.size)
            let pulled = pulledRect(rect, pull: pull, in: geo.size)
            let origin = geo.frame(in: .named(BoardLayout.coordinateSpace)).origin
            ZStack {
              // The room: its thirds are the tap zones. The transport sits beside it, not in
              // it, so the scrub bar's drag never competes with these taps.
              ZStack {
                Color.black.opacity(active ? 0.6 * (1 - p) : 0).ignoresSafeArea()
                if let board = session.currentBoard {
                    // While scrubbing, a board only renders once the scrub rests on it.
                    BoardImage(board: board, maxPixel: 2048,
                               settle: session.screening.scrubbing ? .milliseconds(90) : .zero)
                        .frame(width: rect.width, height: rect.height)
                        // Lit the same way as the flying picture (a shape behind it, not the
                        // image itself), so the hand-over at landing matches to the pixel.
                        .background {
                            Rectangle().fill(.white)
                                .shadow(color: .white.opacity(BoardShadow.screen.white), radius: BoardShadow.screen.radius)
                        }
                        // Pulled: it follows the finger, shrinking the further it goes.
                        .scaleEffect(pulled.width / max(rect.width, 1))
                        .position(x: pulled.midX, y: pulled.midY)
                        .opacity(flying ? 0 : 1)
                        .animation(nil, value: flying)
                    Text(board.dialogue)
                        .font(.system(size: 22, weight: .medium, design: .serif))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .frame(width: rect.width)
                        .position(x: rect.midX, y: rect.maxY + 64)
                        .opacity(active ? 1 - min(p * 3, 1) : 0)
                        .contentTransition(.opacity)
                }
                if let flash {
                    TapFlashIcon(symbol: flash.symbol)
                        .position(x: geo.size.width * (CGFloat(flash.zone) * 2 + 1) / 6, y: rect.midY)
                        .transition(.opacity)
                        .id(flash.id)
                        .allowsHitTesting(false)
                }
              }
              .contentShape(.rect)
              // Drag the board away to close Play (like dismissing a photo).
              .gesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { value in
                        guard active, !closing, !transportArea(in: geo.size).contains(value.startLocation) else { return }
                        var t = Transaction(); t.disablesAnimations = true
                        withTransaction(t) { pull = Self.withFriction(value.translation) }
                    }
                    .onEnded { value in
                        guard active, !closing, pull != .zero else { return }
                        let flung = hypot(value.predictedEndTranslation.width, value.predictedEndTranslation.height)
                        let dragged = hypot(value.translation.width, value.translation.height)
                        if dragged > Self.closeDistance || flung > Self.closeFling {
                            // Stay where the finger let go; the flight to the canvas starts there.
                            closing = true
                            close(pulledRect(rect, pull: pull, in: geo.size).offsetBy(dx: origin.x, dy: origin.y))
                        } else {
                            withAnimation(.snappy(duration: 0.3)) { pull = .zero }
                        }
                    }
              )
              // Thirds of the room: left steps back a board, right forward, middle plays/pauses.
              .onTapGesture { location in
                  // The transport (and a margin round it) is not a tap zone: a touch meant for
                  // its scrub bar must never also step or pause the room.
                  guard !active || !transportArea(in: geo.size).contains(location) else { return }
                  tapped(at: location.x, width: geo.size.width)
              }
                ScreeningTransport()
                    .frame(maxWidth: 760)
                    .position(x: geo.size.width / 2, y: geo.size.height - 52)
                    .opacity(active && !flying ? 1 - min(p * 2.5, 1) : 0)
                    .allowsHitTesting(pull == .zero)
                    .animation(.easeOut(duration: 0.2), value: active)
            }
        }
        // Playing on, the next boards are rendered ahead so each cut lands on a sharp picture.
        .onChange(of: session.currentIndex) { _, index in
            guard session.screening.isPlaying else { return }
            let upcoming = session.boards.dropFirst(index + 1).prefix(2)
            Task { for board in upcoming { _ = await session.preview(for: board, maxPixel: 2048) } }
        }
    }

    private func tapped(at x: CGFloat, width: CGFloat) {
        let zone = x < width / 3 ? 0 : (x > width * 2 / 3 ? 2 : 1)
        let symbol: String
        switch zone {
        case 0:
            guard session.currentIndex > 0 else { return }
            withAnimation(nil) { session.step(-1) }
            symbol = "backward.end.fill"
        case 2:
            guard session.currentIndex < session.boards.count - 1 else { return }
            withAnimation(nil) { session.step(1) }
            symbol = "forward.end.fill"
        default:
            session.screening.toggle()
            symbol = session.screening.isPlaying ? "play.fill" : "pause.fill"
        }
        let shown = TapFlash(symbol: symbol, zone: zone)
        flash = shown
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            if flash?.id == shown.id { withAnimation(.easeOut(duration: 0.3)) { flash = nil } }
        }
    }
}

/// The glass circle shown where a Play-mode tap landed. It grows in place from its own center
/// (scaled before it is positioned), then the room fades it out.
private struct TapFlashIcon: View {
    var symbol: String
    @State private var shown = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 32, weight: .semibold))
            .foregroundStyle(.white)
            // The symbol carries its own soft shadow so it reads on white boards through the clear glass.
            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
            .frame(width: 84, height: 84)
            .glassEffect(.clear.tint(.black.opacity(0.32)), in: .circle)
            .environment(\.colorScheme, .dark)
            .scaleEffect(shown ? 1 : 0.6, anchor: .center)
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(.snappy(duration: 0.22)) { shown = true } }
    }
}

/// Behind the top bar in Boards: boards scrolled under the title fade into the room itself, so
/// the title and controls stay readable. The fade is the room background redrawn on top (its
/// paper grain in light mode, its glow and vignette in dark mode), so it has no colour of its own
/// to show as a band, and it eases out over a smooth curve rather than ending on an edge. A light
/// blur under it softens what shows through. Its tail only just reaches the first row at rest.
struct BoardsTopScrim: View {
    /// The room behind Boards, as `RoomBackground` draws it.
    var dim: Double
    var tint: Color
    /// From the top of the screen (status bar included) to where the fade has gone.
    /// On the Mac it only has the title bar to cover (no floating bar below it), so it ends just
    /// past the toolbar and stays faint, never reaching the first row of boards.
    var height: CGFloat = Chrome.isMac ? 64 : 132
    private var peak: (blur: Double, room: Double, hold: Double) {
        Chrome.isMac ? (0.7, 0.6, 0.35) : (1, 0.9, 0.3)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .frame(height: height)
                .mask(Self.fade(peak: peak.blur, hold: peak.hold))
            RoomBackground(dim: dim, tint: tint)
                .mask(alignment: .top) {
                    Self.fade(peak: peak.room, hold: Chrome.isMac ? peak.hold : 0.5).frame(height: height)
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A mask at `peak` from the top down to `hold` (a fraction of the height), then easing to
    /// nothing along a smoothstep, sampled finely enough that no step shows.
    private static func fade(peak: Double, hold: Double) -> LinearGradient {
        let steps = 12
        let stops = (0 ... steps).map { i -> Gradient.Stop in
            let t = Double(i) / Double(steps)
            let eased = t * t * (3 - 2 * t)
            return .init(color: .black.opacity(peak * (1 - eased)), location: hold + (1 - hold) * t)
        }
        return LinearGradient(stops: [.init(color: .black.opacity(peak), location: 0)] + stops,
                              startPoint: .top, endPoint: .bottom)
    }
}

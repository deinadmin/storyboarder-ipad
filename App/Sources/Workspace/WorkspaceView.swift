import SwiftUI
import StoryboardKit

/// Loads a project, then hands it to the workspace. The room starts dark (matching the library)
/// and the lights come up once the project is open.
struct ProjectWorkspace: View {
    let entry: ProjectLibrary.Entry
    @State private var session: ProjectSession?
    @State private var script: ScriptSession?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            if let script, let scene = script.scene {
                WorkspaceView(startLit: script.openedScenes > 1)
                    .environment(scene)
                    .environment(script)
                    .id(scene.store.sceneURL)
                    .transition(.opacity)
            } else if let session {
                WorkspaceView(startLit: false)
                    .environment(session)
            } else {
                RoomBackground(dim: RoomLevel.library)
                if let error {
                    ContentUnavailableView {
                        Label("Couldn’t Open “\(entry.name)”", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Back to Projects") { dismiss() }.buttonStyle(.glass)
                    }
                    .foregroundStyle(.primary)
                } else if let script, script.needsSetup {
                    ScriptSetupView(script: script) { dismiss() }
                } else {
                    ProgressView().controlSize(.large)
                }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: script?.scene?.store.sceneURL)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            do {
                if let info = entry.script {
                    script = try await ScriptSession.open(scriptURL: info.scriptURL)
                } else {
                    session = try await ProjectSession.open(entry)
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// First open of a screenplay: its scenes at a glance, and a frame for all of its storyboards.
struct ScriptSetupView: View {
    let script: ScriptSession
    var cancel: () -> Void
    @State private var ratio = 16.0 / 9.0
    @State private var working = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 6) {
                Text("SCRIPT").font(Theme.mono(11, weight: .semibold)).tracking(2).opacity(0.5)
                Text(script.script.title).font(Theme.title(40))
                Text("\(script.script.scenes.count) scenes · \(script.script.characters.count) characters · about \(Timing.format(ms: script.script.scenes.reduce(0) { $0 + $1.duration }))")
                    .font(Theme.mono(13)).opacity(0.6)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(script.script.scenes) { scene in
                        SceneCard(scene: scene, locationIndex: script.locationIndex(of: scene), boards: nil, current: false)
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
            Text("Choose a frame for this script’s storyboards").font(Theme.title(20))
            AspectPicker(ratio: $ratio, onDark: scheme == .dark)
            HStack {
                Button("Cancel", action: cancel).buttonStyle(.glass)
                Spacer()
                Button {
                    working = true
                    Task {
                        do { try await script.setUp(aspectRatio: ratio) } catch { script.lastError = error.localizedDescription }
                        working = false
                    }
                } label: {
                    Label("Start Storyboarding", systemImage: "film.stack").padding(.horizontal, 8)
                }
                .buttonStyle(.glassProminent)
                .disabled(working)
            }
            .controlSize(.large)
        }
        .foregroundStyle(.primary)
        .padding(44)
        .frame(maxWidth: 900)
    }
}

struct WorkspaceView: View {
    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    var startLit = false
    @State private var lit = false
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase

    // Mode changes fly the one board picture between its places (see BoardFlight.swift).
    /// The mode whose chrome is in. `session.mode` is the request; this follows it, animated.
    @State private var shown: WorkspaceMode = .draw
    @State private var mounted: Set<WorkspaceMode> = [.draw]
    @State private var flight: FlyingBoard?
    /// The mode being flown to, from the moment it starts mounting: its own picture stays
    /// hidden until the flying one lands, so it never shows at full size first.
    @State private var arriving: WorkspaceMode?
    @State private var focus: CGRect = .zero
    @State private var size: CGSize = .zero
    @State private var flightTask: Task<Void, Never>?
    @State private var cardFrames = CardFrames()
    @State private var flightID = 0

    private var dim: Double { lit ? shown.roomLevel : RoomLevel.library }
    private func hidden(_ mode: WorkspaceMode) -> Bool { flight != nil || arriving == mode }

    var body: some View {
        ZStack {
            RoomBackground(dim: dim, tint: session.ambientTint)

            if mounted.contains(.draw) {
                StageView(active: shown == .draw, flying: hidden(.draw))
            }
            if mounted.contains(.overview) {
                OverviewGrid(active: shown == .overview, flying: hidden(.overview), focus: focus, frames: cardFrames)
            }
            if mounted.contains(.screening) {
                ScreeningView(active: shown == .screening, flying: hidden(.screening))
            }

            if let flight, let board = session.currentBoard {
                BoardImage(board: board, maxPixel: 2048)
                    .frame(width: flight.rect.width, height: flight.rect.height)
                    .clipShape(.rect(cornerRadius: flight.radius))
                    .shadow(color: shown == .screening ? .white.opacity(0.18) : .black.opacity(0.18), radius: 24, y: 10)
                    .position(x: flight.rect.midX, y: flight.rect.midY)
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(.named(BoardLayout.coordinateSpace))
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .overlay(alignment: .top) {
            if shown != .screening {
                WorkspaceTopBar(dim: dim)
                    .transition(.move(edge: .top))
            }
        }
        .overlay(alignment: .bottom) {
            if shown == .draw {
                FilmStrip()
                    .transition(.move(edge: .bottom))
            }
        }
        .ignoresSafeArea(.keyboard)
        .preferredColorScheme(shown == .screening ? .dark : nil)
        .onChange(of: session.mode) { old, new in fly(to: new) }
        .animation(Theme.lights, value: lit)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.upArrow, phases: .down) { press in
            guard !session.editingText, press.modifiers.contains(.command), let script else { return .ignored }
            script.step(-1); return .handled
        }
        .onKeyPress(.downArrow, phases: .down) { press in
            guard !session.editingText, press.modifiers.contains(.command), let script else { return .ignored }
            script.step(1); return .handled
        }
        .onKeyPress(.leftArrow, phases: .down) { press in
            guard !session.editingText else { return .ignored }
            if press.modifiers.contains(.option) { session.moveCurrent(by: -1) } else { withAnimation(Theme.snap) { session.step(-1) } }
            return .handled
        }
        .onKeyPress(.rightArrow, phases: .down) { press in
            guard !session.editingText else { return .ignored }
            if press.modifiers.contains(.option) { session.moveCurrent(by: 1) } else { withAnimation(Theme.snap) { session.step(1) } }
            return .handled
        }
        .onKeyPress(characters: ["N"]) { _ in
            guard !session.editingText else { return .ignored }
            session.newBoard(before: true); return .handled
        }
        .onKeyPress(.space) {
            guard !session.editingText else { return .ignored }
            session.toggleScreening(); return .handled
        }
        .onKeyPress(.escape) {
            guard session.mode != .draw else { return .ignored }
            session.mode = .draw
            return .handled
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Task { await session.save() } }
        }
        .onDisappear { Task { await session.save() } }
        .onAppear {
            shown = session.mode
            mounted = [session.mode]
            focused = true
            if startLit { lit = true }
            Task {
                try? await Task.sleep(for: .milliseconds(250))
                lit = true
            }
        }
    }
}

// MARK: Board flights

extension WorkspaceView {
    private func rect(for mode: WorkspaceMode, board: Board) -> CGRect {
        switch mode {
        case .draw:
            BoardLayout.stage(in: size, aspect: session.aspectRatio, inspector: session.showInspector,
                              script: script?.showPanel == true && !session.showInspector)
        case .screening:
            BoardLayout.screening(in: size, aspect: session.aspectRatio)
        case .overview:
            cardFrames.value[board.uid] ?? CGRect(x: size.width / 2 - 100, y: size.height / 2 - 56, width: 200, height: 112)
        }
    }

    private func radius(_ mode: WorkspaceMode) -> CGFloat { mode == .overview ? 4 : 0 }

    /// Moves from the shown mode to `new` by flying the current board from its place in one to
    /// its place in the other: Draw's big frame shrinks into its card in Boards, and grows to the
    /// letterboxed player in Play. Chrome slides; nothing crossfades.
    func fly(to new: WorkspaceMode) {
        flightTask?.cancel()
        flightID += 1
        if flight != nil || arriving != nil { flight = nil; arriving = nil; mounted = [shown] }   // interrupted: settle where it was heading
        guard new != shown else { return }
        let old = shown
        guard let board = session.currentBoard, size != .zero else {
            shown = new; mounted = [new]
            return
        }
        let id = flightID
        let instant = { (body: () -> Void) in
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t, body)
        }
        flightTask = Task { @MainActor in
            await session.flushLivePreview()
            guard !Task.isCancelled else { return }
            // Boards gather their cards where the other mode's board sits.
            if new == .overview { focus = rect(for: old, board: board) }
            else if old == .overview { focus = rect(for: new, board: board) }
            instant { arriving = new; mounted.insert(new) }
            // Let the destination lay out: its cards report their frames, its chrome rests offstage.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            let from = rect(for: old, board: board), to = rect(for: new, board: board)
            instant { flight = FlyingBoard(rect: from, radius: radius(old)) }
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            withAnimation(.flight, completionCriteria: .logicallyComplete) {
                flight?.rect = to
                flight?.radius = radius(new)
                shown = new
            } completion: {
                guard flightID == id else { return }
                instant { flight = nil; arriving = nil; mounted = [new] }
            }
        }
    }
}

extension ProjectSession {
    func toggleScreening() {
        mode = mode == .screening ? .draw : .screening
    }
}

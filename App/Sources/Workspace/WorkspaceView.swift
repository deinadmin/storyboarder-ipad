import SwiftUI
import UniformTypeIdentifiers
import StoryboardKit

/// Loads a project, then hands it to the workspace. The room starts dark (matching the library)
/// and the lights come up once the project is open.
struct ProjectWorkspace: View {
    let entry: ProjectLibrary.Entry
    @State private var session: ProjectSession?
    @State private var script: ScriptSession?
    @State private var error: String?
    @State private var addScriptError: String?
    @Environment(\.dismiss) private var dismiss

    /// The storyboard on screen: the open scene's, or the project's own.
    private var activeSession: ProjectSession? { script?.scene ?? session }

    /// Add Script…: turns this boards project into a script project, its boards becoming the
    /// first scene's storyboard, then reopens it as one.
    private func addScript(_ text: String) async {
        guard let session else { return }
        guard Fountain.containsSceneHeadings(text) else {
            addScriptError = "Could not find any scenes in this Fountain script. Scene headings start with INT. or EXT."
            return
        }
        await session.saveForMove()
        let folder = session.store.folderURL
        do {
            let project = try await Task.detached(priority: .userInitiated) { try ScriptProject.adopt(folder: folder, script: text) }.value
            let opened = try await ScriptSession.open(scriptURL: project.scriptURL)
            withAnimation(.easeInOut(duration: 0.35)) {
                self.session = nil
                script = opened
            }
            opened.startWatching()
        } catch {
            addScriptError = error.localizedDescription
        }
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if let script, let scene = script.scene {
                WorkspaceView(startLit: script.openedScenes > 1)
                    .environment(scene)
                    .environment(script)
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
        // Desktop's notice when it writes scene IDs into a script, word for word in spirit.
        .alert("We added scene IDs to your Fountain script.", isPresented: Binding(
            get: { script?.addedSceneIDs == true }, set: { if !$0 { script?.addedSceneIDs = false } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Scene IDs are what Storyboarder uses to keep each scene’s storyboards in the right place. If you have your script open in an editor, reload it there. Change the script around as much as you like, but please don’t change the scene IDs.")
        }
        .alert("Script", isPresented: Binding(
            get: { script?.lastError != nil }, set: { if !$0 { script?.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(script?.lastError ?? "")
        }
        .alert("Script Updated", isPresented: Binding(
            get: { script?.updateSummary != nil }, set: { if !$0 { script?.updateSummary = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(script?.updateSummary ?? "")
        }
        .alert("Couldn’t Add the Script", isPresented: Binding(
            get: { addScriptError != nil }, set: { if !$0 { addScriptError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(addScriptError ?? "")
        }
        .fileImporter(isPresented: Binding(
            get: { activeSession?.scriptImportRequested == true },
            set: { if !$0 { activeSession?.scriptImportRequested = false } }),
            allowedContentTypes: UTType.screenplays) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                if let script { script.lastError = "Could not read “\(url.lastPathComponent)”." } else { addScriptError = "Could not read “\(url.lastPathComponent)”." }
                return
            }
            if let script { script.updateScript(with: text) } else { Task { await addScript(text) } }
        }
        .background {
            // Separate host view: one view can only carry one working fileImporter.
            Color.clear.fileImporter(isPresented: Binding(
                get: { activeSession?.audioImportRequested == true },
                set: { if !$0 { activeSession?.audioImportRequested = false } }),
                allowedContentTypes: BoardAudioSection.types) { result in
                if case .success(let url) = result, let s = activeSession { Task { await s.addAudioFile(url) } }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { script?.reload(force: false) }
        }
        .onDisappear { script?.stopWatching() }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            do {
                if let info = entry.script {
                    script = try await ScriptSession.open(scriptURL: info.scriptURL)
                    script?.startWatching()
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
    /// The screen's traits aren't touched by a window's color-scheme override.
    private static var deviceScheme: ColorScheme {
        UIScreen.main.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }

    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    var startLit = false
    @Environment(AppActions.self) private var actions
    @State private var lit = false
    /// The device's own appearance. Leaving Play hands the window this explicitly rather than
    /// clearing the override: a cleared override reads as light for a moment before iOS
    /// re-applies a dark system setting, which lit the room up mid-switch and then snapped it
    /// back dark just after the board had landed.
    @State private var systemScheme = Self.deviceScheme
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase

    // Mode changes fly the one board picture between its places (see BoardFlight.swift).
    /// The mode whose chrome is in. `session.mode` is the request; this follows it, animated.
    @State private var shown: WorkspaceMode = .draw
    @State private var mounted: Set<WorkspaceMode> = [.draw]
    @State private var flight: FlightSpec?
    /// The mode being flown to, from the moment it starts mounting: its own picture stays
    /// hidden until the flying one lands, so it never shows at full size first.
    @State private var arriving: WorkspaceMode?
    @State private var size: CGSize = .zero
    @State private var flightTask: Task<Void, Never>?
    @State private var cardFrames = CardFrames()
    @State private var flightID = 0
    /// Play was closed by pulling the board away: the flight back starts where it was let go.
    @State private var pulledFrom: CGRect?

    private var dim: Double { lit ? shown.roomLevel : RoomLevel.library }
    private func hidden(_ mode: WorkspaceMode) -> Bool { flight != nil || arriving == mode }
    /// The arriving mode lays out (so Boards can report its card frames) but stays invisible
    /// until the flying picture is up to cover the hand-over; otherwise Boards' gathered cards
    /// would sit on top of the still-live canvas for a few frames.
    private func opacity(_ mode: WorkspaceMode) -> Double { arriving == mode && flight == nil ? 0 : 1 }

    var body: some View {
        ZStack {
            RoomBackground(dim: dim, tint: session.ambientTint)

            if mounted.contains(.draw) {
                StageView(active: shown == .draw, flying: hidden(.draw))
                    .opacity(opacity(.draw))
            }
            if mounted.contains(.overview) {
                OverviewGrid(active: shown == .overview, flying: hidden(.overview), frames: cardFrames)
                    .opacity(opacity(.overview))
            }
            if shown == .overview {
                // Keeps the title readable over boards scrolled under the top bar.
                BoardsTopScrim()
                    .transition(.opacity.animation(.easeInOut(duration: 0.3)))
            }
            if mounted.contains(.screening) {
                ScreeningView(active: shown == .screening, flying: hidden(.screening)) { from in
                    pulledFrom = from
                    session.mode = .draw
                }
                    .opacity(opacity(.screening))
            }

            if let flight, let board = session.currentBoard {
                let mode = arriving
                FlyingBoardView(spec: flight, board: board,
                                target: { mode.map { rect(for: $0, board: board) } },
                                begin: { shown = arriving ?? shown }, land: { land(flight.id) })
                    .id(flight.id)
            }
        }
        .coordinateSpace(.named(BoardLayout.coordinateSpace))
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .overlay(alignment: .top) {
            if shown != .screening {
                WorkspaceTopBar(dim: dim, mode: shown)
                    .transition(SlideOff(edge: .top))
            }
        }
        .overlay(alignment: .bottom) {
            if shown == .draw {
                FilmStrip()
                    .transition(SlideOff(edge: .bottom))
            }
        }
        .ignoresSafeArea(.keyboard)
        .preferredColorScheme(shown == .screening ? .dark : systemScheme)
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
            systemScheme = Self.deviceScheme      // appearance toggled in Control Center or Settings
        }
        .onChange(of: session.mode) { old, new in
            fly(to: new)
            focused = true        // keep keys (space, arrows) with the workspace across mode switches
        }
        // A new scene stays in this workspace: its contents change in place and animate there.
        .onChange(of: session.store.sceneURL) { _, _ in
            flightTask?.cancel()
            flightTask = nil
            flight = nil
            arriving = nil
            actions.attach(session, script: script)
        }
        .modifier(ImportPresenter(session: session))
        .fullScreenCover(isPresented: Binding(get: { session.pdfExportRequested }, set: { session.pdfExportRequested = $0 }),
                         onDismiss: { focused = true }) {
            PDFExportView(session: session, script: script) { session.pdfExportRequested = false }
        }
        .modifier(ShotGeneratorPresenter(session: session, closed: { focused = true }))
        .animation(Theme.lights, value: lit)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        // Most keys are menu bar key commands (StoryboarderCommands). Bare arrows and space are kept
        // by iPadOS for its own keyboard navigation and never reach a menu item, so they're handled here.
        .onKeyPress(.leftArrow, phases: .down) { press in
            guard !session.editingText, press.modifiers.isEmpty else { return .ignored }
            withAnimation(Theme.snap) { session.step(-1) }; return .handled
        }
        .onKeyPress(.rightArrow, phases: .down) { press in
            guard !session.editingText, press.modifiers.isEmpty else { return .ignored }
            withAnimation(Theme.snap) { session.step(1) }; return .handled
        }
        .onKeyPress(.space) {
            guard !session.editingText else { return .ignored }
            session.togglePlayback(); return .handled
        }
        .onKeyPress(.escape) {
            // Desktop: Escape stops all board audio.
            if session.sounds.isPlayingAnything { session.sounds.stopAll() }
            guard session.mode != .draw else { return .ignored }
            session.mode = .draw
            return .handled
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                session.screening.stop()
                session.recorder.cancel()
                Task { await session.save() }
            }
            else { actions.attach(session, script: script) }     // the window in front drives the menu bar
        }
        .onDisappear {
            session.screening.stop()
            session.sounds.stopAll()
            session.recorder.cancel()
            actions.detach(session)
            Task { await session.save() }
        }
        .onAppear {
            actions.attach(session, script: script)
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

    /// The shadow each mode's own picture wears (in Draw, the same as the live canvas’s own).
    private func shadow(_ mode: WorkspaceMode) -> BoardShadow {
        switch mode {
        case .draw: .sheet
        case .overview: .card
        case .screening: .screen
        }
    }

    /// Moves from the shown mode to `new` by flying the current board from its place in one to
    /// its place in the other: Draw's big frame shrinks into its card in Boards, and grows to the
    /// letterboxed player in Play. In Boards the other cards fade in and out where they lie;
    /// chrome slides.
    func fly(to new: WorkspaceMode) {
        flightTask?.cancel()
        flightID += 1
        if flight != nil || arriving != nil { flight = nil; arriving = nil; mounted = [shown] }   // interrupted: settle where it was heading
        guard new != shown else { return }
        let old = shown
        let pulled = old == .screening ? pulledFrom : nil
        pulledFrom = nil
        guard let board = session.currentBoard, size != .zero else {
            shown = new; mounted = [new]
            return
        }
        let id = flightID
        flightTask = Task { @MainActor in
            await session.flushLivePreview()
            guard !Task.isCancelled else { return }
            // Frames left from an earlier visit to Boards are stale (other scroll, other board).
            if new == .overview { cardFrames.value = [:] }
            instant { arriving = new; mounted.insert(new) }
            // Let the destination lay out: one frame, or for Boards until the board's card has
            // reported a frame. The flight follows the card live after that, so there is no need
            // to wait for the grid to finish scrolling it into place.
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(4))
                if Task.isCancelled { return }
                if new != .overview || cardFrames.value[board.uid] != nil { break }
            }
            guard !Task.isCancelled else { return }
            let spec = FlightSpec(id: id, from: pulled ?? rect(for: old, board: board), to: rect(for: new, board: board),
                                  fromRadius: radius(old), toRadius: radius(new),
                                  fromShadow: shadow(old), toShadow: shadow(new))
            instant { flight = spec }
        }
    }

    /// The flying picture has landed: the new mode's own picture takes over, same frame.
    private func land(_ id: Int) {
        guard flight?.id == id else { return }
        instant { flight = nil; mounted = [shown]; arriving = nil }
    }

    private func instant(_ body: () -> Void) {
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t, body)
    }
}

/// Presents the Shot Generator full screen while the session has one open. The cover comes up
/// at once; the 3D view (a second or so of RealityKit set-up) is built behind a spinner.
struct ShotGeneratorPresenter: ViewModifier {
    let session: ProjectSession
    var closed: () -> Void

    func body(content: Content) -> some View {
        content
            // The workspace is hidden under the cover; don't keep animating its background.
            .environment(\.ambientPaused, session.shotGeneratorBoard != nil)
            .fullScreenCover(isPresented: Binding(get: { session.shotGeneratorBoard != nil },
                                                  set: { if !$0 { session.shotGeneratorBoard = nil } }),
                             onDismiss: {
                                 session.shotGenerator?.viewport.tearDown()
                                 session.shotGenerator = nil
                                 closed()
                             }) {
                ShotGeneratorLoader(session: session)
            }
    }
}

private struct ShotGeneratorLoader: View {
    let session: ProjectSession
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let model = session.shotGenerator {
            ShotGeneratorView(model: model)
                .transition(.opacity)
        } else {
            ZStack {
                (scheme == .dark ? Color(white: 0.09) : Color(white: 0.93)).ignoresSafeArea()
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text("Setting the stage…").font(Theme.mono(12)).foregroundStyle(.secondary)
                }
            }
            .task {
                // Let the cover finish presenting before RealityKit takes the main thread.
                try? await Task.sleep(for: .milliseconds(450))
                guard let uid = session.shotGeneratorBoard, session.shotGenerator == nil else { return }
                let model = ShotGeneratorModel(session: session, boardUID: uid)
                withAnimation(.easeOut(duration: 0.25)) { session.shotGenerator = model }
            }
        }
    }
}

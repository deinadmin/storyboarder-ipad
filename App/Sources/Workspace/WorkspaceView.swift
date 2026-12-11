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
        .hiddenNavigationBar()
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
        PlatformSystem.systemScheme
    }

    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    var startLit = false
    @Environment(AppActions.self) private var actions
    @State private var lit = false
    /// The device's own appearance. Leaving Play or the Shot Generator hands the window this explicitly rather than
    /// clearing the override: a cleared override reads as light for a moment before iOS
    /// re-applies a dark system setting, which lit the room up mid-switch and then snapped it
    /// back dark just after the board had landed.
    @State private var systemScheme = Self.deviceScheme
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(\.appearsActive) private var appearsActive
    @State private var showLayers = false

    /// Where you are, under the window title: "Scene 2 · Board 3 of 24 · Shot 2 · 0:12".
    private var windowSubtitle: String {
        guard let b = session.currentBoard else { return shown.macTitle }
        let scene = script.map { "Scene \($0.sceneIndex + 1) · " } ?? ""
        return "\(scene)Board \(b.number) of \(session.boards.count) · Shot \(b.shot) · \(Timing.format(ms: b.time))"
    }
    #endif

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
                // The 3D view renders every frame; the room's slow drift behind it can rest.
                .environment(\.ambientPaused, shown == .shotGenerator && flight == nil)

            if mounted.contains(.draw) {
                StageView(active: shown == .draw, flying: hidden(.draw))
                    .opacity(opacity(.draw))
            }
            if mounted.contains(.overview) {
                OverviewGrid(active: shown == .overview, flying: hidden(.overview), frames: cardFrames)
                    .opacity(opacity(.overview))
            }
            if mounted.contains(.shotGenerator) {
                ShotGeneratorStage(active: shown == .shotGenerator, flying: hidden(.shotGenerator))
                    .opacity(opacity(.shotGenerator))
            }
            // Keeps the title readable over boards scrolled under the top bar. Always mounted
            // and faded rather than inserted: a freshly made material draws its first frame
            // light before it takes the room's appearance, which flashed when entering Boards.
            // Faded through a mask, not `opacity`: a material drawn at partial opacity washes out
            // light mid-fade, while a mask (like the scrim's own gradient) blends it cleanly.
            BoardsTopScrim(dim: dim, tint: session.ambientTint)
                .environment(\.ambientPaused, shown != .overview)
                .mask {
                    Rectangle()
                        .opacity(shown == .overview ? 1 : 0)
                        .animation(.easeInOut(duration: 0.3), value: shown == .overview)
                        .ignoresSafeArea()
                }
            if mounted.contains(.screening) {
                ScreeningView(active: shown == .screening, flying: hidden(.screening)) { from in
                    pulledFrom = from
                    session.leavePlay()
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
        .overlay {
            ShotGeneratorChrome(visible: shown == .shotGenerator)
        }
        #if os(macOS)
        .toolbar {
            WorkspaceToolbar(session: session, script: script, mode: shown, showLayers: $showLayers,
                             title: script?.script.title ?? session.name, subtitle: windowSubtitle)
        }
        // The title is drawn by the toolbar itself (so its subtitle can be the Shot Generator's
        // board menu); the window keeps its name for the Window menu and Mission Control.
        .toolbar(removing: .title)
        .navigationTitle(script?.script.title ?? session.name)
        .navigationSubtitle(windowSubtitle)
        .confirmsCloseWithUnsavedShots { [session] in session.shotGenerator?.unsaved.isEmpty == false }
        .onChange(of: appearsActive) { _, active in
            // The key window drives the menu bar.
            if active { actions.attach(session, script: script) }
        }
        #else
        .overlay(alignment: .top) {
            if shown != .screening {
                WorkspaceTopBar(dim: dim, mode: shown)
                    .transition(SlideOff(edge: .top))
            }
        }
        #endif
        .overlay(alignment: .bottom) {
            if shown == .draw {
                FilmStrip()
                    .transition(SlideOff(edge: .bottom))
            }
        }
        .ignoresSafeArea(.keyboard)
        // Play and the Shot Generator are always dark: the 3D world around the camera's frame is
        // dimmed, and the glass over it reads best dark. Other modes follow the device.
        .preferredColorScheme(shown == .screening || shown == .shotGenerator ? .dark : systemScheme)
        // Appearance changed in Control Center or Settings: follow it at once, project open.
        .onSystemAppearanceChange { scheme in
            if systemScheme != scheme { systemScheme = scheme }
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
        .cover(isPresented: Binding(get: { session.pdfExportRequested }, set: { session.pdfExportRequested = $0 }),
                         onDismiss: { focused = true }) {
            PDFExportView(load: {
                await session.saveForMove()
                return PDFProjectSource.make(session: session, script: script)
            }) { session.pdfExportRequested = false }
        }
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
            switch session.mode {
            case .screening: session.leavePlay()
            case .overview: session.mode = .draw
            case .draw, .shotGenerator: return .ignored      // the Shot Generator's Esc deselects
            }
            return .handled
        }
        // The Shot Generator's camera keys (WASD, QE, IJKL), delete and deselect.
        .onKeyPress(phases: [.down, .repeat, .up]) { press in
            guard let shot = session.shotGenerator else { return .ignored }
            // A release always gets through, so a held key can't keep the camera gliding.
            if press.phase == .up { return shot.handleKey(press) }
            guard shown == .shotGenerator, session.mode == .shotGenerator, !session.editingText else { return .ignored }
            return shot.handleKey(press)
        }
        .onChange(of: session.mode) { _, _ in session.shotGenerator?.stopKeyMotion() }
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
            session.closeShotGenerator()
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
        case .shotGenerator:
            BoardLayout.shotGenerator(in: size, aspect: session.aspectRatio, sidebar: session.sgSidebar ? 1 : 0)
        case .overview:
            cardFrames.value[board.uid] ?? CGRect(x: size.width / 2 - 100, y: size.height / 2 - 56, width: 200, height: 112)
        }
    }

    private func radius(_ mode: WorkspaceMode) -> CGFloat {
        switch mode {
        case .overview: 4
        case .shotGenerator: ShotGeneratorStage.radius
        case .draw, .screening: 0
        }
    }

    /// The shadow each mode's own picture wears (in Draw, the same as the live canvas’s own).
    private func shadow(_ mode: WorkspaceMode) -> BoardShadow {
        switch mode {
        case .draw: .sheet
        case .overview: .card
        case .screening: .screen
        case .shotGenerator: .viewport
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

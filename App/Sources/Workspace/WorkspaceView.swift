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
    @Namespace private var boardSpace
    var startLit = false
    @State private var lit = false
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase

    private var dim: Double { lit ? session.mode.roomLevel : RoomLevel.library }

    var body: some View {
        ZStack {
            RoomBackground(dim: dim, tint: session.ambientTint)

            Group {
                switch session.mode {
                case .draw:
                    StageView(namespace: boardSpace)
                        .transition(.opacity)
                case .overview:
                    OverviewGrid(namespace: boardSpace)
                        .transition(.opacity)
                case .screening:
                    ScreeningView(namespace: boardSpace)
                        .transition(.opacity)
                }
            }
        }
        .overlay(alignment: .top) {
            if session.mode != .screening {
                WorkspaceTopBar(dim: dim)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            if session.mode == .draw {
                FilmStrip()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .ignoresSafeArea(.keyboard)
        .preferredColorScheme(session.mode == .screening ? .dark : nil)
        .animation(Theme.lights, value: session.mode)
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
            focused = true
            if startLit { lit = true }
            Task {
                try? await Task.sleep(for: .milliseconds(250))
                lit = true
            }
        }
    }
}

extension ProjectSession {
    func toggleScreening() {
        mode = mode == .screening ? .draw : .screening
    }
}

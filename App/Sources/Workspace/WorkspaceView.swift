import SwiftUI
import StoryboardKit

/// Loads a project, then hands it to the workspace. The room starts dark (matching the library)
/// and the lights come up once the project is open.
struct ProjectWorkspace: View {
    let entry: ProjectLibrary.Entry
    @State private var session: ProjectSession?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            if let session {
                WorkspaceView()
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
                    .foregroundStyle(.white)
                } else {
                    ProgressView().tint(.white).controlSize(.large)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            do { session = try await ProjectSession.open(entry) } catch { self.error = error.localizedDescription }
        }
    }
}

struct WorkspaceView: View {
    @Environment(ProjectSession.self) private var session
    @Namespace private var boardSpace
    @State private var lit = false
    @FocusState private var focused: Bool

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
        .preferredColorScheme(dim > 0.5 ? .dark : .light)
        .animation(Theme.lights, value: session.mode)
        .animation(Theme.lights, value: lit)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.leftArrow) { withAnimation(Theme.snap) { session.step(-1) }; return .handled }
        .onKeyPress(.rightArrow) { withAnimation(Theme.snap) { session.step(1) }; return .handled }
        .onKeyPress(.space) { session.toggleScreening(); return .handled }
        .onKeyPress(.escape) {
            guard session.mode != .draw else { return .ignored }
            session.mode = .draw
            return .handled
        }
        .onAppear {
            focused = true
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

/// Draw mode's board on the paper desk. (The live Metal canvas replaces the preview in M2.)
struct StageView: View {
    @Environment(ProjectSession.self) private var session
    var namespace: Namespace.ID

    var body: some View {
        if let board = session.currentBoard {
            BoardImage(board: board, maxPixel: 2048)
                .clipShape(.rect(cornerRadius: 3))
                .matchedGeometryEffect(id: board.uid, in: namespace)
                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                .shadow(color: .black.opacity(0.16), radius: 30, y: 18)
                .padding(EdgeInsets(top: 96, leading: 112, bottom: 136, trailing: 112))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

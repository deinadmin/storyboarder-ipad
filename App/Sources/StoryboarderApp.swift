import SwiftUI

@main
struct StoryboarderApp: App {
    @State private var library = ProjectLibrary()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
        }
    }
}

struct RootView: View {
    @Environment(ProjectLibrary.self) private var library
    @Namespace private var zoom
    @State private var openEntry: ProjectLibrary.Entry?

    var body: some View {
        NavigationStack {
            LibraryView(namespace: zoom) { entry in openEntry = entry }
                // A full-screen cover keeps the zoom but, unlike a pushed screen, can have its
                // drag-to-close gesture switched off, so strokes near the edges never dismiss it.
                .fullScreenCover(item: $openEntry) { entry in
                    ProjectWorkspace(entry: entry)
                        .navigationTransition(.zoom(sourceID: entry.id, in: zoom))
                        .interactiveDismissDisabled()
                }
        }
        .onAppear(perform: applyLaunchArguments)
    }

    /// `-open <name>` opens a project at launch (used by UI tests and screenshot runs).
    private func applyLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-open"), i + 1 < args.count else { return }
        let name = args[i + 1]
        Task {
            await library.refresh()
            if let entry = library.entries.first(where: { $0.name == name }) { openEntry = entry }
        }
    }
}

import SwiftUI

@main
struct StoryboarderApp: App {
    @State private var library = ProjectLibrary()
    @State private var actions = AppActions()
    #if os(macOS)
    @NSApplicationDelegateAdaptor(StoryboarderAppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        #if os(macOS)
        // The project browser: one window, like Final Cut's or Logic's, from which each project
        // opens in its own window.
        Window("Storyboarder", id: MacWindows.library) {
            MacLibraryWindow()
                .environment(library)
                .environment(actions)
        }
        .defaultSize(width: 1180, height: 780)
        .windowToolbarStyle(.unified(showsTitle: false))
        .windowResizability(.contentMinSize)
        .commands { StoryboarderCommands(actions: actions) }

        // One window per project, restored at relaunch by its folder.
        WindowGroup("Project", id: MacWindows.project, for: URL.self) { $url in
            MacProjectWindow(url: url)
                .environment(library)
                .environment(actions)
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unified(showsTitle: true))
        .windowResizability(.contentMinSize)
        // Files opened from Finder go to the browser, which imports them and opens their window.
        .handlesExternalEvents(matching: [])

        Settings {
            SettingsView()
                .environment(library)
        }
        #else
        WindowGroup {
            RootView()
                .environment(library)
                .environment(actions)
        }
        .commands { StoryboarderCommands(actions: actions) }
        #endif
    }
}

#if os(iOS)
struct RootView: View {
    @Environment(ProjectLibrary.self) private var library
    @Environment(AppActions.self) private var actions
    @Namespace private var zoom
    @State private var openEntry: ProjectLibrary.Entry?

    var body: some View {
        NavigationStack {
            LibraryView(namespace: zoom) { entry in openEntry = entry }
                // Hidden under an open project: stop its ambient animation.
                .environment(\.ambientPaused, openEntry != nil)
                // A full-screen cover keeps the zoom but, unlike a pushed screen, can have its
                // drag-to-close gesture switched off, so strokes near the edges never dismiss it.
                .fullScreenCover(item: $openEntry) { entry in
                    ProjectWorkspace(entry: entry)
                        .navigationTransition(.zoom(sourceID: entry.id, in: zoom))
                        .interactiveDismissDisabled()
                }
        }
        .onAppear(perform: applyLaunchArguments)
        .onChange(of: openEntry) { _, entry in
            if entry != nil { actions.projectDidOpen { openEntry = nil } } else { actions.projectDidClose(); Task { await library.refresh() } }
        }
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
#endif

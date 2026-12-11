#if os(macOS)
import SwiftUI
import AppKit
import StoryboardKit

enum MacWindows {
    static let library = "library"
    static let project = "project"
    static let minimumProjectSize = CGSize(width: 980, height: 640)

    /// A project folder's one identity, whatever the spelling (a trailing slash, `..`, a restored
    /// window's decoded URL), so each project gets exactly one window: two windows on one folder
    /// would each save over the other's edits.
    static func key(_ url: URL) -> URL {
        URL(filePath: url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false), directoryHint: .isDirectory)
    }
}

/// The project browser window. The room runs up under a transparent title bar; New and Open
/// live in the toolbar, search in its field, and Settings in the app menu (⌘,).
struct MacLibraryWindow: View {
    @Environment(ProjectLibrary.self) private var library
    @Environment(AppActions.self) private var actions
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appearsActive) private var appearsActive
    @Namespace private var zoom

    var body: some View {
        @Bindable var actions = actions
        LibraryView(namespace: zoom) { entry in openWindow(id: MacWindows.project, value: MacWindows.key(entry.folderURL)) }
            .environment(\.ambientPaused, !appearsActive)
            .frame(minWidth: 720, minHeight: 520)
            .navigationTitle("Storyboarder")
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .onAppear {
                actions.openLibrary = { openWindow(id: MacWindows.library) }
                actions.openProject = { url in openWindow(id: MacWindows.project, value: MacWindows.key(url)) }
                applyLaunchArguments()
            }
    }

    /// `-open <name>` opens a project at launch (used by UI tests and screenshot runs).
    private func applyLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-open"), i + 1 < args.count else { return }
        let name = args[i + 1]
        Task {
            await library.refresh()
            if let entry = library.entries.first(where: { $0.name == name }) {
                openWindow(id: MacWindows.project, value: MacWindows.key(entry.folderURL))
            }
        }
    }
}

/// A project in its own window, found in the library by its folder (also how the window is
/// restored at the next launch).
struct MacProjectWindow: View {
    let url: URL?
    @Environment(ProjectLibrary.self) private var library
    @Environment(AppActions.self) private var actions
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var entry: ProjectLibrary.Entry?
    @State private var missing = false

    var body: some View {
        Group {
            if let entry {
                ProjectWorkspace(entry: entry)
                    .navigationDocument(entry.script?.scriptURL ?? entry.folderURL)
            } else {
                ZStack {
                    RoomBackground(dim: RoomLevel.library)
                    if missing {
                        ContentUnavailableView {
                            Label("Project Not Found", systemImage: "questionmark.folder")
                        } description: {
                            Text("“\(url?.lastPathComponent ?? "This project")” was moved or deleted.")
                        } actions: {
                            Button("Close") { dismiss() }
                        }
                    } else {
                        ProgressView().controlSize(.large)
                    }
                }
                .navigationTitle(url?.deletingPathExtension().lastPathComponent ?? "Project")
            }
        }
        .frame(minWidth: MacWindows.minimumProjectSize.width, minHeight: MacWindows.minimumProjectSize.height)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onAppear {
            actions.openLibrary = { openWindow(id: MacWindows.library) }
            actions.openProject = { url in openWindow(id: MacWindows.project, value: MacWindows.key(url)) }
        }
        .task(id: url) {
            guard let url else { missing = true; return }
            let key = MacWindows.key(url)
            if !library.entries.contains(where: { MacWindows.key($0.folderURL) == key }) { await library.refresh() }
            if let found = library.entries.first(where: { MacWindows.key($0.folderURL) == key }) {
                entry = found
            } else {
                missing = true
            }
        }
    }
}

// MARK: - The workspace's title bar

/// Everything the iPad's floating top bar holds, in the window's own toolbar beside the
/// traffic lights: the project (title and proxy icon) and where you are in it (subtitle), the
/// scene or board picker, the Draw / Boards / Shot Generator switch in the middle, and the
/// mode's actions on the right, panel toggles last, as in Xcode, Pages and Final Cut.
struct WorkspaceToolbar: ToolbarContent {
    let session: ProjectSession
    let script: ScriptSession?
    /// The mode whose chrome is in (it follows the request once the board starts flying).
    let mode: WorkspaceMode
    @Binding var showLayers: Bool
    let title: String
    let subtitle: String

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            MacWindowTitle(session: session, title: title, subtitle: subtitle, boardMenu: mode == .shotGenerator,
                           sceneMenu: mode == .overview ? script : nil)
        }
        .sharedBackgroundVisibility(.hidden)

        ToolbarItem(placement: .principal) {
            ModePicker(session: session)
        }

        ToolbarItem(placement: .automatic) {
            Button {
                session.togglePlayback()
            } label: {
                Label(session.screening.isPlaying ? "Pause" : "Play",
                      systemImage: session.screening.isPlaying ? "pause.fill" : "play.fill")
            }
            .disabled(session.boards.isEmpty)
            .help("Play (Space)")
        }

        switch mode {
        case .draw, .screening:
            ToolbarSpacer(.fixed, placement: .automatic)
            ToolbarItemGroup(placement: .automatic) {
                GuidesMenu()
                    .environment(session)
                    .help("Overlays: guides, captions, onion skin")
                Button {
                    showLayers.toggle()
                } label: {
                    ToolbarGlyph(title: "Layers", symbol: "square.3.layers.3d",
                                 active: !session.hiddenLayers.isEmpty)
                }
                .help("Layers")
                .popover(isPresented: $showLayers, arrowEdge: .bottom) {
                    LayersPanel().environment(session)
                }
                ImportMenu()
                    .environment(session)
                    .help("Import images, a script, or boards")
            }
            ToolbarSpacer(.fixed, placement: .automatic)
            ToolbarItemGroup(placement: .automatic) {
                if let script {
                    Button {
                        let on = !(script.showPanel && !session.showInspector)
                        withAnimation(Theme.panel) {
                            script.showPanel = on
                            if on { session.showInspector = false }
                        }
                    } label: {
                        Label("Script", systemImage: "text.page")
                    }
                    .help("Show the Script (⇧⌘S)")
                }
                Button {
                    let on = !session.showInspector
                    withAnimation(Theme.panel) {
                        session.showInspector = on
                        if on { script?.showPanel = false }
                    }
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help("Show the Inspector (⌘I)")
            }
        case .overview:
            ToolbarSpacer(.fixed, placement: .automatic)
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    session.pdfExportRequested = true
                } label: {
                    Label("Print or Export PDF", systemImage: "printer")
                }
                .disabled(session.boards.isEmpty)
                .help("Print or Export to PDF (⌘P)")
                Button {
                    session.appendBoard()
                    session.mode = .draw
                } label: {
                    Label("New Board", systemImage: "plus")
                }
                .help("New Board (N)")
            }
        case .shotGenerator:
            ToolbarSpacer(.fixed, placement: .automatic)
            ToolbarItem(placement: .automatic) {
                SGMoreMenu(ink: .primary)
                    .environment(session)
            }
            ToolbarSpacer(.fixed, placement: .automatic)
            ToolbarItemGroup(placement: .automatic) {
                let shot = session.shotGenerator
                let ready = shot != nil && shot?.saving == false
                Button {
                    Task { await shot?.insertAsNewBoard() }
                } label: {
                    Label("Insert as New Board", systemImage: "rectangle.stack.badge.plus")
                }
                .disabled(!ready)
                .help("Insert the Shot as a New Board (⇧⌘S)")
                Button {
                    Task { await shot?.saveToBoard() }
                } label: {
                    Label("Save to Board", systemImage: "square.and.arrow.down")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.tally)
                .disabled(!ready)
                .help("Save the Shot to This Board (⌘S)")
            }
            ToolbarSpacer(.fixed, placement: .automatic)
            ToolbarItem(placement: .automatic) {
                // A plain button, as Apple's own sidebar buttons are: the panel shows its state.
                Button {
                    withAnimation(Theme.panel) { session.sgSidebar.toggle() }
                } label: {
                    Label("Sidebar", systemImage: "sidebar.trailing")
                }
                .help(session.sgSidebar ? "Hide the Sidebar" : "Show the Sidebar")
            }
        }
    }
}

/// The window's title, drawn in the toolbar: the project, and under it where you are. In the
/// Shot Generator that line is the board menu, as on the iPad: click it to switch boards, with
/// a dot while the shot has changes not yet saved to its board.
private struct MacWindowTitle: View {
    let session: ProjectSession
    let title: String
    let subtitle: String
    let boardMenu: Bool
    /// In Boards, a script's scenes: the second line becomes the scene menu.
    var sceneMenu: ScriptSession? = nil
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(appearsActive ? .primary : .secondary)
            if boardMenu {
                SGBoardPicker().environment(session)
            } else if let sceneMenu {
                MacScenePicker(script: sceneMenu, subtitle: subtitle)
            } else {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.leading, 4)
        .accessibilityElement(children: .contain)
    }
}

/// Draw / Boards / Shot Generator as the Mac's segmented control.
private struct ModePicker: View {
    let session: ProjectSession

    var body: some View {
        // Play has no segment: while it's up, the mode it was opened from stays selected.
        let current = session.mode == .screening ? session.modeBeforePlay : session.mode
        ModeSegments(selection: current) { mode in
            if mode != session.mode { session.mode = mode }
        }
        .fixedSize()
        .accessibilityLabel("Mode")
    }
}

/// AppKit's segmented control, which (unlike SwiftUI's on the Mac) shows a symbol beside each
/// title: the iPad top bar's pencil, grid and cube.
private struct ModeSegments: NSViewRepresentable {
    var selection: WorkspaceMode
    var select: (WorkspaceMode) -> Void

    private static let modes: [(WorkspaceMode, String, String, String)] = [
        (.draw, "Draw", "pencil.tip", "Draw (⌘1)"),
        (.overview, "Boards", "square.grid.2x2", "Boards (⌘2)"),
        (.shotGenerator, "Shot Generator", "cube.transparent", "Shot Generator (⌘3)"),
    ]

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: Self.modes.map(\.1), trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        for (i, m) in Self.modes.enumerated() {
            let image = NSImage(systemSymbolName: m.2, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            control.setImage(image, forSegment: i)
            control.setImageScaling(.scaleNone, forSegment: i)
            control.setToolTip(m.3, forSegment: i)
            control.setWidth(0, forSegment: i)      // fit icon and title
        }
        control.controlSize = .large                // the title bar's size, as SwiftUI's picker had
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.select = select
        if let i = Self.modes.firstIndex(where: { $0.0 == selection }), control.selectedSegment != i {
            control.selectedSegment = i
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(select: select) }

    final class Coordinator: NSObject {
        var select: (WorkspaceMode) -> Void
        init(select: @escaping (WorkspaceMode) -> Void) { self.select = select }

        @objc func changed(_ sender: NSSegmentedControl) {
            guard ModeSegments.modes.indices.contains(sender.selectedSegment) else { return }
            select(ModeSegments.modes[sender.selectedSegment].0)
        }
    }
}

/// The script's scenes, as the window title's second line (like the Shot Generator's board
/// menu): click it to open another scene, the open one checked.
private struct MacScenePicker: View {
    let script: ScriptSession
    let subtitle: String

    var body: some View {
        Menu {
            ForEach(Array(script.script.scenes.enumerated()), id: \.element.id) { i, scene in
                Toggle(isOn: Binding(get: { i == script.sceneIndex }, set: { _ in
                    guard i != script.sceneIndex else { return }
                    Task { try? await script.openScene(i) }
                })) {
                    Text("\(i + 1)  \(scene.slugline)")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(subtitle)
                    .contentTransition(.numericText())
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(script.isSwitching)
        .accessibilityLabel("Choose Scene")
        .help("Choose a Scene")
    }
}

extension WorkspaceMode {
    var macTitle: String {
        switch self {
        case .draw: "Draw"
        case .overview: "Boards"
        case .shotGenerator: "Shot Generator"
        case .screening: "Play"
        }
    }
}
#endif

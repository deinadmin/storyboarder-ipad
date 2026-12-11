import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import BrushEngine
import StoryboardKit

// MARK: - Plumbing

/// App-wide requests the menu bar makes of views that own the presentations: the library owns
/// the New Project sheet and the Open importer, the root view owns the open project.
@Observable
final class AppActions {
    var showNewProject = false
    var showOpen = false
    var showSettings = false
    /// Set while a project is open; closes it.
    @ObservationIgnored var closeProject: (() -> Void)?
    private(set) var projectOpen = false

    /// The storyboard on screen, for the menu bar. Set by the workspace: SwiftUI's focused
    /// scene values don't reach the menu bar from inside the project's full-screen cover.
    private(set) var session: ProjectSession?
    private(set) var script: ScriptSession?

    func projectDidOpen(close: @escaping () -> Void) { closeProject = close; projectOpen = true }
    func projectDidClose() { closeProject = nil; projectOpen = false; session = nil; script = nil }

    func attach(_ session: ProjectSession, script: ScriptSession?) {
        self.session = session
        self.script = script
    }

    func detach(_ session: ProjectSession) {
        if self.session === session { self.session = nil; script = nil }
    }

    /// Runs `then` with the library on screen: like desktop, opening or creating replaces the
    /// project in this window. The library's sheets can't present over the open project.
    func withLibrary(_ then: @escaping () -> Void) {
        guard let close = closeProject else { then(); return }
        close()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            then()
        }
    }

    #if os(macOS)
    /// Brings the project browser forward (set by the windows, which hold `openWindow`).
    @ObservationIgnored var openLibrary: (() -> Void)?
    /// Opens a project folder in its own window, or brings its window forward.
    @ObservationIgnored var openProject: ((URL) -> Void)?

    /// On the Mac projects keep their windows: the browser comes forward and asks there.
    func newProject() { showLibrary { self.showNewProject = true } }
    func open() { showLibrary { self.showOpen = true } }
    func settings() {}

    func showLibrary(_ then: (() -> Void)? = nil) {
        openLibrary?()
        guard let then else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            then()
        }
    }
    #else
    func newProject() { withLibrary { self.showNewProject = true } }
    func open() { withLibrary { self.showOpen = true } }
    func settings() { withLibrary { self.showSettings = true } }
    #endif
}

/// Sends a standard edit action (copy:, paste:, undo via the undo manager…) to whatever has
/// keyboard focus, so text fields keep ⌘C, ⌘V and ⌘Z while the board menu items own them otherwise.
enum Responder {
    enum Action { case cut, copy, paste, selectAll }

    #if os(macOS)
    static func send(_ action: Action) {
        let selector: Selector = switch action {
        case .cut: #selector(NSText.cut(_:))
        case .copy: #selector(NSText.copy(_:))
        case .paste: #selector(NSText.paste(_:))
        case .selectAll: #selector(NSText.selectAll(_:))
        }
        NSApp.sendAction(selector, to: nil, from: nil)
    }

    static var undoManager: UndoManager? {
        NSApp.keyWindow?.firstResponder?.undoManager
    }
    #else
    static func send(_ action: Action) {
        let selector: Selector = switch action {
        case .cut: #selector(UIResponderStandardEditActions.cut(_:))
        case .copy: #selector(UIResponderStandardEditActions.copy(_:))
        case .paste: #selector(UIResponderStandardEditActions.paste(_:))
        case .selectAll: #selector(UIResponderStandardEditActions.selectAll(_:))
        }
        UIApplication.shared.sendAction(selector, to: nil, from: nil, for: nil)
    }

    static var undoManager: UndoManager? {
        FirstResponder.find()?.undoManager
    }
    #endif
}

#if os(iOS)
private extension UIResponder {
    @objc func sb_captureFirstResponder(_ sender: Any?) { FirstResponder.found = self }
}

private enum FirstResponder {
    nonisolated(unsafe) static weak var found: UIResponder?
    static func find() -> UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.sb_captureFirstResponder(_:)), to: nil, from: nil, for: nil)
        return found
    }
}
#endif

// MARK: - Menus

/// The menu bar, modelled on desktop Storyboarder's: File, Edit, Navigation, Boards, Tools, View,
/// Help, with the desktop's key commands wherever iPadOS allows them.
struct StoryboarderCommands: Commands {
    let actions: AppActions
    private var session: ProjectSession? { actions.session }
    private var script: ScriptSession? { actions.script }
    @Environment(\.openURL) private var openURL

    /// Board and tool commands. Off while typing, so single keys (N, D, 1–7, arrows, space)
    /// reach the text field instead.
    private var board: ProjectSession? {
        guard let session = workspace, session.mode != .shotGenerator else { return nil }
        return session
    }
    /// The project, whatever the mode, when not typing: switching modes and playing.
    private var workspace: ProjectSession? {
        guard let session, !session.editingText else { return nil }
        return session
    }
    /// The Shot Generator, when it's the mode on screen and not typing.
    private var shot: ShotGeneratorModel? {
        guard let session = workspace, session.mode == .shotGenerator else { return nil }
        return session.shotGenerator
    }
    /// Board clipboard: also off while a lasso selection is up.
    private var clipboard: ProjectSession? {
        guard let board, board.selection == nil else { return nil }
        return board
    }
    private var drawing: ProjectSession? {
        guard let board, board.mode == .draw else { return nil }
        return board
    }

    var body: some Commands {
        file
        edit
        navigation
        boards
        tools
        view
        help
    }

    // MARK: File

    @CommandsBuilder private var file: some Commands {
        #if os(iOS)
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { actions.settings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        #endif
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { actions.newProject() }
                .keyboardShortcut("n", modifiers: .command)
            Button("Open Script or Project…") { actions.open() }
                .keyboardShortcut("o", modifiers: .command)
            #if os(iOS)
            Divider()
            Button("Close Project") { actions.closeProject?() }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(!actions.projectOpen)
            #endif
        }
        #if os(macOS)
        CommandGroup(before: .windowList) {
            Button("Project Browser") { actions.showLibrary() }
                .keyboardShortcut("0", modifiers: [.command, .shift])
            Divider()
        }
        #endif
        CommandGroup(replacing: .saveItem) {
            if let shot {
                Button("Save Shot to Board") { Task { await shot.saveToBoard() } }
                    .keyboardShortcut("s", modifiers: .command)
                Button("Insert Shot as New Board") { Task { await shot.insertAsNewBoard() } }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            } else {
                Button("Save") { if let session { Task { await session.save() } } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(session == nil)
            }
            if let script {
                Button("Reload Script") { script.reload(force: true) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            Button(script == nil ? "Add Script…" : "Update Script…") { board?.scriptImportRequested = true }
                .disabled(board == nil)
        }
        CommandGroup(replacing: .printItem) {
            Button("Print or Export to PDF…") { session?.pdfExportRequested = true }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(board == nil || session?.boards.isEmpty != false)
        }
        CommandGroup(replacing: .importExport) {
            Menu("Import") {
                Button("Images to New Boards…") { request(.newBoards, photos: false) }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Photos to New Boards…") { request(.newBoards, photos: true) }
                Divider()
                Button("Image to Replace Reference…") { request(.reference, photos: false) }
                Button("Photo to Replace Reference…") { request(.reference, photos: true) }
            }
            .disabled(board == nil)
        }
    }

    private func request(_ target: ImportRequest.Target, photos: Bool) {
        guard let session else { return }
        if session.mode != .draw { session.mode = .draw }
        session.importRequest = ImportRequest(target: target, photos: photos)
    }

    // MARK: Edit

    @CommandsBuilder private var edit: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {
                if let shot { shot.undo() } else if let board { board.undo() } else { Responder.undoManager?.undo() }
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(shot.map { !$0.canUndo } ?? board.map { !$0.history.canUndo } ?? (session?.editingText != true))
            Button("Redo") {
                if let shot { shot.redo() } else if let board { board.redo() } else { Responder.undoManager?.redo() }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(shot.map { !$0.canRedo } ?? board.map { !$0.history.canRedo } ?? (session?.editingText != true))
        }
        CommandGroup(replacing: .pasteboard) {
            Button(clipboard == nil ? "Cut" : "Cut Board") {
                if let clipboard { Task { await clipboard.copyCurrentBoard(); clipboard.deleteCurrentBoard() } }
                else { Responder.send(.cut) }
            }
            .keyboardShortcut("x", modifiers: .command)
            .disabled(clipboard.map { $0.boards.count < 2 } ?? (session != nil && session?.editingText != true))
            Button(clipboard == nil ? "Copy" : "Copy Board") {
                if let clipboard { Task { await clipboard.copyCurrentBoard() } }
                else { Responder.send(.copy) }
            }
            .keyboardShortcut("c", modifiers: .command)
            .disabled(clipboard == nil && session != nil && session?.editingText != true)
            Button("Paste") {
                if let clipboard { Task { await clipboard.paste() } }
                else { Responder.send(.paste) }
            }
            .keyboardShortcut("v", modifiers: .command)
            .disabled(clipboard == nil && session != nil && session?.editingText != true)
            Button("Paste and Replace Reference") {
                guard let clipboard, let image = Clipboard.image else { return }
                Task { await clipboard.replaceReference(with: image) }
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .disabled(clipboard == nil)
            Divider()
            Button("Select All") { Responder.send(.selectAll) }
                .keyboardShortcut("a", modifiers: .command)
                .disabled(session != nil && session?.editingText != true)
        }
    }

    // MARK: Navigation

    private var navigation: some Commands {
        CommandMenu("Navigation") {
            // Space and bare ←/→ are handled by the workspace: iPadOS keeps them from menu key commands.
            Button(workspace?.screening.isPlaying == true ? "Pause" : "Play") { workspace?.togglePlayback() }
                .disabled(workspace == nil)
            Divider()
            Button("Previous Board") { if let workspace { withAnimation(Theme.snap) { workspace.step(-1) } } }
                .disabled(workspace.map { $0.currentIndex == 0 } ?? true)
            Button("Next Board") { if let workspace { withAnimation(Theme.snap) { workspace.step(1) } } }
                .disabled(workspace.map { $0.currentIndex >= $0.boards.count - 1 } ?? true)
            Button("Previous Scene") { script?.step(-1) }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(board == nil || script.map { $0.sceneIndex == 0 } ?? true)
            Button("Next Scene") { script?.step(1) }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(board == nil || script.map { $0.sceneIndex >= $0.script.scenes.count - 1 } ?? true)
            Divider()
            Button("Stop All Board Audio") { board?.screening.stop(); board?.sounds.stopAll() }
                .disabled(board == nil)
            Toggle("Speak Dialogue", isOn: Binding(get: { board?.screening.speaking ?? false },
                                                   set: { board?.screening.speaking = $0 }))
                .disabled(board == nil)
            Toggle("Audition Board Audio", isOn: Binding(get: { board?.screening.audition ?? false },
                                                         set: { board?.screening.audition = $0 }))
                .keyboardShortcut(",", modifiers: .option)
                .disabled(board == nil)
        }
    }

    // MARK: Boards

    private var boards: some Commands {
        CommandMenu("Boards") { Group {
            Button("New Board") { board?.newBoard() }
                .keyboardShortcut("n", modifiers: [])
            Button("New Board Before") { board?.newBoard(before: true) }
                .keyboardShortcut("n", modifiers: .shift)
            Divider()
            Button("Delete Board") { board?.deleteCurrentBoard() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(board.map { $0.boards.count < 2 } ?? true)
            Divider()
            Button("Duplicate Board") { if let board { Task { await board.duplicateBoard() } } }
                .keyboardShortcut("d", modifiers: [])
            Divider()
            Button("Reorder Left") { board?.moveCurrent(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: .option)
                .disabled(board.map { $0.currentIndex == 0 } ?? true)
            Button("Reorder Right") { board?.moveCurrent(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: .option)
                .disabled(board.map { $0.currentIndex >= $0.boards.count - 1 } ?? true)
            Divider()
            Button(board?.currentBoard?.newShot == true ? "Continue Previous Shot" : "Start New Shot Here") { board?.toggleNewShot() }
                .keyboardShortcut("/", modifiers: [])
        }.disabled(board == nil) }
    }

    // MARK: Tools

    private var tools: some Commands {
        CommandMenu("Tools") { Group {
            ForEach(Tool.allCases) { tool in
                Toggle(tool.displayName, isOn: Binding(get: { drawing?.tool == tool && drawing?.selecting == false },
                                                       set: { _ in drawing?.selectTool(tool) }))
                    .keyboardShortcut(tool.shortcut, modifiers: [])
            }
            Toggle("Lasso Select", isOn: Binding(get: { drawing?.selecting == true },
                                                 set: { on in if let drawing { withAnimation(Theme.snap) { drawing.setSelecting(on) } } }))
                .keyboardShortcut("l", modifiers: [])
            Divider()
            Button("Clear Layer") {
                guard let drawing else { return }
                drawing.clear(drawing.tool.targetLayer.map { [$0] } ?? LayerKey.drawable)
            }
            .keyboardShortcut(.delete, modifiers: .option)
            Button("Clear All Layers") { drawing?.clear(LayerKey.drawable) }
            Divider()
            Button("Smaller Brush") { drawing?.updateSettings { $0.size = Tool.stepSize($0.size, up: false) } }
                .keyboardShortcut("[", modifiers: [])
            Button("Larger Brush") { drawing?.updateSettings { $0.size = Tool.stepSize($0.size, up: true) } }
                .keyboardShortcut("]", modifiers: [])
            Divider()
            ForEach(Array(["8", "9", "0"].enumerated()), id: \.offset) { i, key in
                Button("Use Palette Color \(i + 1)") {
                    guard let drawing, drawing.settings.palette.indices.contains(i) else { return }
                    drawing.updateSettings { $0.color = $0.palette[i] }
                }
                .keyboardShortcut(KeyEquivalent(Character(key)), modifiers: [])
            }
            Divider()
            Button("Flip Horizontal") { drawing?.flip(horizontal: true) }
                .keyboardShortcut("f", modifiers: .command)
            Button("Flip Vertical") { drawing?.flip(horizontal: false) }
        }.disabled(drawing == nil) }
    }

    // MARK: View

    @CommandsBuilder private var view: some Commands {
        CommandGroup(before: .toolbar) {
            ForEach([(WorkspaceMode.draw, "Draw", "1"), (.overview, "Boards", "2"), (.shotGenerator, "Shot Generator", "3")], id: \.0) { mode, title, key in
                Toggle(title, isOn: Binding(get: { session?.mode == mode }, set: { _ in workspace?.mode = mode }))
                    .keyboardShortcut(KeyEquivalent(Character(key)), modifiers: .command)
            }
            .disabled(workspace == nil)
            Divider()
            ForEach(Guide.allCases) { guide in
                Toggle("\(guide.title) Guide", isOn: Binding(
                    get: { session?.guides.contains(guide) == true },
                    set: { on in if on { drawing?.guides.insert(guide) } else { drawing?.guides.remove(guide) } }))
            }
            .disabled(drawing == nil)
            Toggle("Onion Skin", isOn: Binding(get: { session?.onionSkin == true },
                                               set: { on in if let drawing { withAnimation(Theme.snap) { drawing.onionSkin = on } } }))
                .keyboardShortcut("o", modifiers: [])
                .disabled(drawing == nil)
            Toggle("Dialogue Captions", isOn: Binding(get: { session?.showCaptions == true },
                                                      set: { drawing?.showCaptions = $0 }))
                .keyboardShortcut("c", modifiers: [])
                .disabled(drawing == nil)
            #if os(macOS)
            Divider()
            Button("Zoom In") { drawing?.canvasView?.zoom(by: 1.25) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(drawing == nil)
            Button("Zoom Out") { drawing?.canvasView?.zoom(by: 0.8) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(drawing == nil)
            Button("Actual Size") { drawing?.canvasView?.zoomToActualSize() }
                .keyboardShortcut("0", modifiers: [.command, .option])
                .disabled(drawing == nil)
            Button("Zoom to Fit") { drawing?.canvasView?.resetViewport(animated: true) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(drawing == nil)
            #endif
            Divider()
            Toggle("Inspector", isOn: Binding(get: { session?.showInspector == true }, set: { on in
                guard let drawing else { return }
                withAnimation(Theme.panel) {
                    drawing.showInspector = on
                    if on { script?.showPanel = false }
                }
            }))
            .keyboardShortcut("i", modifiers: .command)
            .disabled(session == nil || session?.mode != .draw)
            if let script {
                Toggle("Script", isOn: Binding(get: { script.showPanel && session?.showInspector != true }, set: { on in
                    guard let session else { return }
                    withAnimation(Theme.panel) {
                        script.showPanel = on
                        if on { session.showInspector = false }
                    }
                }))
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(session?.mode != .draw)
            }
            Divider()
        }
    }

    // MARK: Help

    private var help: some Commands {
        CommandGroup(replacing: .help) {
            Button("Learn More About Storyboarder") { openURL(URL(string: "https://wonderunit.com/storyboarder")!) }
            Button("Getting Started") { openURL(URL(string: "https://wonderunit.com/storyboarder/faq/#How-do-I-get-started")!) }
            Button("Frequently Asked Questions") { openURL(URL(string: "https://wonderunit.com/storyboarder/faq")!) }
            Divider()
            Button("Report a Problem…") { openURL(URL(string: "https://github.com/wonderunit/storyboarder/issues/new")!) }
        }
    }
}

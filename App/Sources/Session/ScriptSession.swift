import SwiftUI
import StoryboardKit

/// A screenplay project: the parsed script, its scenes, and the storyboard of the scene being
/// worked on. Each scene is its own desktop-compatible `.storyboarder` folder under `storyboards/`.
@Observable
final class ScriptSession {
    let project: ScriptProject
    private(set) var script: Script
    private(set) var settings: ScriptProject.Settings?
    private(set) var sceneIndex = 0
    /// The open scene's storyboard.
    private(set) var scene: ProjectSession?
    /// Boards per storyboarded scene (by scene ID), for the scene cards.
    private(set) var boardCounts: [String: Int] = [:]
    private(set) var isSwitching = false
    /// The scene being opened while a switch is under way, so the film strip can roll its
    /// tape on toward it however the switch was asked for (a pull, the scene list, a menu).
    private(set) var opening: Opening?

    struct Opening: Equatable {
        var index: Int
        /// Lands on the scene's last board.
        var atEnd: Bool
    }
    /// How many scenes were opened this visit; after the first, the room stays lit on switches.
    private(set) var openedScenes = 0
    /// The script panel is showing (instead of the board inspector).
    var showPanel = true
    /// Scene IDs were written into the script file on open (or on a reload).
    var addedSceneIDs = false
    var lastError: String?
    @ObservationIgnored private var watcher: ScriptWatcher?
    @ObservationIgnored private var loadedModified: Date?
    /// A neighbouring scene being opened ahead of a switch to it.
    @ObservationIgnored private var prefetched: (index: Int, atEnd: Bool, task: Task<ProjectSession, Error>)?

    var currentScene: Script.Scene? { script.scenes.indices.contains(sceneIndex) ? script.scenes[sceneIndex] : nil }
    var needsSetup: Bool { settings == nil }

    init(project: ScriptProject, script: Script, settings: ScriptProject.Settings?) {
        self.project = project
        self.script = script
        self.settings = settings
    }

    static func open(scriptURL: URL) async throws -> ScriptSession {
        let project = ScriptProject(scriptURL: scriptURL)
        let (script, added, settings) = try await Task.detached(priority: .userInitiated) {
            let loaded = try project.load()
            return (loaded.script, loaded.addedIDs, project.readSettings())
        }.value
        guard !script.scenes.isEmpty else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey:
                "Could not find any scenes in this Fountain script. Scene headings start with INT. or EXT."])
        }
        let session = ScriptSession(project: project, script: script, settings: settings)
        session.addedSceneIDs = added
        session.loadedModified = project.modified
        session.refreshCounts()
        session.repairDesktopFiles()
        if let settings {
            try await session.openScene(min(max(0, settings.lastScene), max(0, script.scenes.count - 1)))
        }
        return session
    }

    /// First open: the storyboards' frame, written to `storyboard.settings` like desktop.
    func setUp(aspectRatio: Double) async throws {
        let s = ScriptProject.Settings(lastScene: 0, aspectRatio: aspectRatio)
        try project.writeSettings(s)
        settings = s
        try await openScene(0)
    }

    func color(of scene: Script.Scene) -> Color { SceneColor.color(script.locationIndex(of: scene) ?? 0) }
    func locationIndex(of scene: Script.Scene) -> Int { script.locationIndex(of: scene) ?? 0 }

    /// - Parameter atEnd: Open on the scene's last board, for arriving from the scene after it.
    func openScene(_ index: Int, force: Bool = false, atEnd: Bool = false) async throws {
        guard script.scenes.indices.contains(index), let settings, !isSwitching else { return }
        if scene != nil, index == sceneIndex, !force { return }
        isSwitching = true
        if scene != nil, index != sceneIndex { opening = Opening(index: index, atEnd: atEnd) }
        defer { isSwitching = false; opening = nil }
        // The Boards tab stays up across scenes; everything else lands in Draw.
        let keptMode: WorkspaceMode = scene?.mode == .overview ? .overview : .draw
        if let scene {
            await scene.save()
            // The workspace stays up across scenes, so the old scene's audio stops here.
            scene.screening.stop()
            scene.sounds.stopAll()
            scene.recorder.cancel()
            scene.closeShotGenerator()
            boardCounts[script.scenes[sceneIndex].sceneID] = scene.boards.count
        }
        let next: ProjectSession
        if let early = prefetched, early.index == index, early.atEnd == atEnd, let opened = try? await early.task.value {
            next = opened
        } else {
            next = try await Self.load(script.scenes[index], project: project, settings: settings, atEnd: atEnd)
        }
        prefetched = nil
        let target = script.scenes[index]
        next.showInspector = false
        next.sgSidebar = scene?.sgSidebar ?? true
        next.mode = keptMode
        openedScenes += 1
        withAnimation(Theme.morph) {
            sceneIndex = index
            scene = next
        }
        boardCounts[target.sceneID] = next.boards.count
        self.settings?.lastScene = index
        if let s = self.settings { try? project.writeSettings(s) }
    }

    /// - Parameter continuous: Going back lands on the previous scene's last board, so the
    ///   boards read on as one tape (the film strip's pull-to-switch).
    func step(_ delta: Int, continuous: Bool = false) {
        let target = sceneIndex + delta
        guard script.scenes.indices.contains(target) else { return }
        Task {
            do { try await openScene(target, atEnd: continuous && delta < 0) }
            catch { lastError = error.localizedDescription }
        }
    }

    private static func load(_ scene: Script.Scene, project: ScriptProject, settings: ScriptProject.Settings,
                             atEnd: Bool) async throws -> ProjectSession {
        let store = try await Task.detached { try project.store(for: scene, aspectRatio: settings.aspectRatio) }.value
        return try await ProjectSession.open(store: store, atEnd: atEnd)
    }

    /// Starts opening the scene `delta` steps away ahead of a switch to it (the film strip pulled
    /// toward it), so the switch itself is quick. Only scenes already storyboarded: opening one
    /// that isn't creates its folder, which waits for an actual switch.
    func prefetch(_ delta: Int, continuous: Bool) {
        let index = sceneIndex + delta
        let atEnd = continuous && delta < 0
        guard script.scenes.indices.contains(index), let settings, !isSwitching,
              boardCounts[script.scenes[index].sceneID] != nil else { return }
        if let early = prefetched, early.index == index, early.atEnd == atEnd { return }
        let scene = script.scenes[index], project = project
        prefetched = (index, atEnd, Task { try await Self.load(scene, project: project, settings: settings, atEnd: atEnd) })
    }

    /// The scene `delta` steps from the open one, if there is one.
    func neighbor(_ delta: Int) -> Script.Scene? {
        let target = sceneIndex + delta
        return script.scenes.indices.contains(target) ? script.scenes[target] : nil
    }

    func noteBoardCountChanged() {
        if let s = currentScene, let scene { boardCounts[s.sceneID] = scene.boards.count }
    }

    // MARK: Watching the script

    /// Follows edits made to the script elsewhere (another app in Split View, Files, iCloud),
    /// as desktop does by watching the file: scenes, dialogue and timings update in place.
    func startWatching() {
        guard watcher == nil else { return }
        watcher = ScriptWatcher(url: project.scriptURL) { [weak self] in
            Task { @MainActor in self?.reload(force: false) }
        }
    }

    func stopWatching() {
        watcher?.invalidate()
        watcher = nil
    }

    /// Re-reads the script if it changed on disk (always, if `force`). New scenes get IDs
    /// written in, like on first open; the open scene stays open, matched by its ID.
    func reload(force: Bool) {
        guard force || project.modified != loadedModified else { return }
        let project = project
        Task {
            do {
                let loaded = try await Task.detached(priority: .userInitiated) { try project.load() }.value
                loadedModified = project.modified
                guard !loaded.script.scenes.isEmpty else { return }
                let openID = currentScene?.sceneID
                prefetched = nil      // scene indices may have moved
                withAnimation(Theme.morph) { script = loaded.script }
                if loaded.addedIDs { addedSceneIDs = true }
                refreshCounts()
                if let openID, let index = script.scenes.firstIndex(where: { $0.sceneID == openID }) {
                    sceneIndex = index
                } else if scene != nil {
                    // The open scene was cut from the script: move to the one that took its place.
                    try await openScene(min(sceneIndex, script.scenes.count - 1), force: true)
                }
            } catch {
                lastError = "Could not reload the script. \(error.localizedDescription)"
            }
        }
    }

    /// What the last Update Script… did, for the notice.
    var updateSummary: String?

    /// Replaces the script with a new version picked in Files. Scenes keep their storyboards
    /// through their scene IDs, or by heading when the new file has none.
    func updateScript(with text: String) {
        guard Fountain.containsSceneHeadings(text) else {
            lastError = "Could not find any scenes in this Fountain script. Scene headings start with INT. or EXT."
            return
        }
        let project = project
        Task {
            do {
                let merge = try await Task.detached(priority: .userInitiated) { try project.replaceScript(with: text) }.value
                reload(force: true)
                updateSummary = Self.describe(merge)
            } catch {
                lastError = "Could not update the script. \(error.localizedDescription)"
            }
        }
    }

    private static func describe(_ m: Fountain.SceneIDMerge) -> String {
        func scenes(_ n: Int) -> String { n == 1 ? "1 scene" : "\(n) scenes" }
        var parts: [String] = []
        let kept = m.kept + m.matched
        if kept > 0 {
            parts.append("\(scenes(kept)) kept \(kept == 1 ? "its" : "their") storyboards"
                + (m.matched > 0 ? " (\(m.matched) matched by scene heading)." : "."))
        }
        if m.added > 0 { parts.append("\(scenes(m.added)) \(m.added == 1 ? "is" : "are") new.") }
        if m.removed > 0 {
            parts.append("\(scenes(m.removed)) \(m.removed == 1 ? "is" : "are") no longer in the script; \(m.removed == 1 ? "its" : "their") boards stay in the project folder.")
        }
        return parts.isEmpty ? "The script is up to date." : parts.joined(separator: " ")
    }

    /// Every storyboarded scene gets the files desktop checks for on open (see
    /// `BoardRenderer.missingDesktopFiles`), not just the ones opened here.
    func repairDesktopFiles() {
        let folders = script.scenes.compactMap { project.existingFolder(for: $0) }
        Task.detached(priority: .utility) {
            for folder in folders {
                guard let url = ProjectStore.sceneFile(inFolder: folder),
                      let data = try? Data(contentsOf: url),
                      let file = try? ProjectFile.decode(data) else { continue }
                let store = ProjectStore(folderURL: folder, sceneURL: url)
                for write in BoardRenderer.missingDesktopFiles(file: file, store: store) {
                    try? await store.writeImage(write.data, as: write.filename)
                }
            }
        }
    }

    private func refreshCounts() {
        boardCounts = project.sceneSummaries(script).mapValues(\.boards)
    }
}

extension ProjectSession {
    static func open(store: ProjectStore, atEnd: Bool = false) async throws -> ProjectSession {
        let result = try await store.load()
        let session = ProjectSession(store: store, file: result.file)
        if result.migrated { session.metadataChanged() }
        session.repairDesktopFiles()
        if atEnd { session.select(session.boards.count - 1) }
        // The scene's opening board goes up before the scene is shown, so the switch never shows a blank stage.
        await session.waitForCurrentBoard()
        return session
    }

    /// Puts a script line onto a board, the way double-clicking a line does on desktop:
    /// dialogue as `CHARACTER: line`, action as action, sluglines and transitions as notes, plus
    /// the line's estimated duration. Undoable; with `asNewBoard` it makes a board after the current one.
    /// Placing a line the current board already carries, word for word, takes it off again.
    func place(_ line: Script.Line, from scene: Script.Scene, asNewBoard: Bool) {
        let (field, value) = Self.slot(for: line, in: scene)
        if !asNewBoard, file.boards.indices.contains(currentIndex), file.boards[currentIndex][keyPath: field] == value {
            withAnimation(Theme.morph) { recordBoards { file.boards[currentIndex][keyPath: field] = "" } }
            return
        }
        withAnimation(Theme.morph) {
            recordBoards {
                if asNewBoard {
                    let at = min(currentIndex + 1, file.boards.count)
                    file.boards.insert(Board.make(index: at, uid: UID.make(avoiding: Set(file.boards.map(\.uid)))), at: at)
                    currentIndex = at
                }
                guard file.boards.indices.contains(currentIndex) else { return }
                file.boards[currentIndex][keyPath: field] = value
                if let d = line.duration { file.boards[currentIndex].duration = d }
            }
        }
    }

    /// Where a script line goes on a board, and exactly what it says there.
    private static func slot(for line: Script.Line, in scene: Script.Scene) -> (WritableKeyPath<Board, String>, String) {
        let text = line.text.replacingOccurrences(of: "\n", with: " ")
        switch line.kind {
        case .dialogue, .parenthetical: return (\.dialogue, "\(line.character ?? ""): \(text)")
        case .action: return (\.action, text)
        case .heading: return (\.notes, [scene.slugline, scene.synopsis].compactMap { $0 }.joined(separator: "\n"))
        case .transition, .section: return (\.notes, text)
        }
    }

    /// Boards in this scene that already carry a script line, for the "used" badges.
    func boardsUsing(_ line: Script.Line) -> [Board] {
        let text = line.text.replacingOccurrences(of: "\n", with: " ")
        return file.boards.filter { b in
            switch line.kind {
            case .dialogue, .parenthetical: b.dialogue == "\(line.character ?? ""): \(text)"
            case .action: b.action == text
            case .transition, .section: b.notes == text
            case .heading: b.notes.hasPrefix(text)
            }
        }
    }
}

private extension ScriptProject {
    var modified: Date? {
        try? scriptURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}

/// Tells the script session when its file changes on disk. Nonisolated: the file coordinator
/// reads `presentedItemURL` and calls back from its own threads.
nonisolated final class ScriptWatcher: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue = .main
    private let onChange: @Sendable () -> Void

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }

    func invalidate() { NSFileCoordinator.removeFilePresenter(self) }

    func presentedItemDidChange() { onChange() }
}

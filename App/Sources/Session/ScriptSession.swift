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
    /// How many scenes were opened this visit; after the first, the room stays lit on switches.
    private(set) var openedScenes = 0
    /// The script panel is showing (instead of the board inspector).
    var showPanel = true
    /// Scene IDs were written into the script file on open.
    var addedSceneIDs = false
    var lastError: String?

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
        let session = ScriptSession(project: project, script: script, settings: settings)
        session.addedSceneIDs = added
        session.refreshCounts()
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

    func openScene(_ index: Int) async throws {
        guard script.scenes.indices.contains(index), let settings, !isSwitching else { return }
        if scene != nil, index == sceneIndex { return }
        isSwitching = true
        defer { isSwitching = false }
        if let scene {
            await scene.save()
            boardCounts[script.scenes[sceneIndex].sceneID] = scene.boards.count
        }
        let target = script.scenes[index]
        let project = project
        let store = try await Task.detached { try project.store(for: target, aspectRatio: settings.aspectRatio) }.value
        let next = try await ProjectSession.open(store: store)
        next.showInspector = false
        openedScenes += 1
        withAnimation(Theme.morph) {
            sceneIndex = index
            scene = next
        }
        boardCounts[target.sceneID] = next.boards.count
        self.settings?.lastScene = index
        if let s = self.settings { try? project.writeSettings(s) }
    }

    func step(_ delta: Int) {
        let target = sceneIndex + delta
        guard script.scenes.indices.contains(target) else { return }
        Task { do { try await openScene(target) } catch { lastError = error.localizedDescription } }
    }

    func noteBoardCountChanged() {
        if let s = currentScene, let scene { boardCounts[s.sceneID] = scene.boards.count }
    }

    private func refreshCounts() {
        boardCounts = project.sceneSummaries(script).mapValues(\.boards)
    }
}

extension ProjectSession {
    static func open(store: ProjectStore) async throws -> ProjectSession {
        let result = try await store.load()
        let session = ProjectSession(store: store, file: result.file)
        if result.migrated { session.metadataChanged() }
        return session
    }

    /// Puts a script line onto a board, the way double-clicking a line does on desktop:
    /// dialogue as `CHARACTER: line`, action as action, sluglines and transitions as notes, plus
    /// the line's estimated duration. Undoable; with `asNewBoard` it makes a board after the current one.
    func place(_ line: Script.Line, from scene: Script.Scene, asNewBoard: Bool) {
        let text = line.text.replacingOccurrences(of: "\n", with: " ")
        withAnimation(Theme.morph) {
            recordBoards {
                if asNewBoard {
                    let at = min(currentIndex + 1, file.boards.count)
                    file.boards.insert(Board.make(index: at, uid: UID.make(avoiding: Set(file.boards.map(\.uid)))), at: at)
                    currentIndex = at
                }
                guard file.boards.indices.contains(currentIndex) else { return }
                switch line.kind {
                case .dialogue, .parenthetical:
                    file.boards[currentIndex].dialogue = "\(line.character ?? ""): \(text)"
                case .action:
                    file.boards[currentIndex].action = text
                case .heading:
                    file.boards[currentIndex].notes = [scene.slugline, scene.synopsis].compactMap { $0 }.joined(separator: "\n")
                case .transition, .section:
                    file.boards[currentIndex].notes = text
                }
                if let d = line.duration { file.boards[currentIndex].duration = d }
            }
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

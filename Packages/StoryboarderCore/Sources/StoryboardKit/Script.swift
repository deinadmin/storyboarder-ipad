import Foundation

/// A parsed screenplay, grouped into scenes the way desktop's fountain-data-parser does it:
/// the same scene numbers, IDs and estimated durations (300 ms per spoken word + 1 s, etc.).
public struct Script: Sendable, Hashable {
    public var title: String
    public var author: String?
    public var sections: [Section]
    public var scenes: [Scene]
    /// Locations in order of first appearance; a scene's color comes from its location's index.
    public var locations: [String]
    /// Speaking characters, most lines first.
    public var characters: [Character]

    public struct Character: Sendable, Hashable {
        public var name: String
        public var count: Int
    }

    public struct Section: Sendable, Hashable {
        public var text: String
        /// Index of the first scene after the section heading.
        public var beforeScene: Int
    }

    public struct Scene: Sendable, Hashable, Identifiable {
        public var id: String { sceneID }
        /// 1-based, in script order.
        public var number: Int
        /// The `#…#` scene number, e.g. `3-T5KRK`. Storyboard folders end with its last part.
        public var sceneID: String
        public var slugline: String
        public var synopsis: String?
        /// Milliseconds.
        public var time: Double
        public var duration: Double
        public var page: Int
        public var wordCount: Int
        public var lines: [Line]

        public var location: String { Script.location(of: slugline) }

        /// The part of the ID storyboard folders are matched on (`T5KRK` for `3-T5KRK`).
        public var folderKey: String {
            let parts = sceneID.split(separator: "-", omittingEmptySubsequences: false)
            return parts.count > 1 ? String(parts[1]) : sceneID
        }

        /// Desktop's folder name for a new scene: `Scene-3-EXT-HOUSE-DAY-3-T5KRK`.
        public var folderName: String {
            var base = String((synopsis?.isEmpty == false ? synopsis! : slugline).prefix(50))
            base = base.replacingOccurrences(of: "|&;$%@\"<>()+,", with: "")
                .replacingOccurrences(of: ".", with: "")
                .replacingOccurrences(of: " - ", with: " ")
                .replacingOccurrences(of: " ", with: "-")
            base = String(base.map { "|&;/:$%@\"{}?<>()+,".contains($0) ? "-" : $0 })
            return "Scene-\(number)-\(base)-\(sceneID)"
        }
    }

    public struct Line: Sendable, Hashable, Identifiable {
        public enum Kind: String, Sendable { case heading, action, dialogue, parenthetical, transition, section }
        public var id: Int
        public var kind: Kind
        public var text: String
        public var character: String?
        /// Milliseconds; nil for lines that don't take screen time.
        public var duration: Double?
    }

    public static func location(of slugline: String) -> String {
        var parts = slugline.components(separatedBy: " - ")
        if parts.count > 1 { parts.removeLast() }
        return parts.joined(separator: " - ")
    }

    public func locationIndex(of scene: Scene) -> Int? { locations.firstIndex(of: scene.location) }

    // MARK: Parsing

    public static func parse(_ text: String, fallbackTitle: String = "Untitled") -> Script {
        let tokens = Fountain.tokenize(text)
        var script = Script(title: fallbackTitle, sections: [], scenes: [], locations: [], characters: [])

        var counts: [String: Int] = [:]
        var order: [String] = []
        for t in tokens {
            switch t.kind {
            case .title where !t.text.isEmpty: script.title = t.text.replacingOccurrences(of: "\n", with: " ")
            case .author, .authors: script.author = t.text
            case .character:
                let name = t.text.components(separatedBy: "(")[0].components(separatedBy: " AND ")[0].trimmingCharacters(in: .whitespaces)
                if counts[name] == nil { order.append(name) }
                counts[name, default: 0] += 1
            case .sceneHeading:
                let loc = location(of: t.text)
                if !script.locations.contains(loc) { script.locations.append(loc) }
            default: break
            }
        }
        script.characters = order.map { Character(name: $0, count: counts[$0]!) }.sorted { $0.count > $1.count }

        // fountain-data-parser.js parseTokens
        var time: Double = 0
        var current: Scene?
        var startTime: Double = 0
        var words: Double = 0
        var sceneNumber = 0
        var character: String?
        var lineID = 0

        func close() {
            guard var s = current, !s.lines.isEmpty else { return }
            s.duration = time - startTime
            s.wordCount = Int(words)
            if s.sceneID.isEmpty { s.sceneID = "G\(sceneNumber)" }
            if s.slugline.isEmpty { s.slugline = "BLACK" }
            script.scenes.append(s)
        }
        func add(_ kind: Line.Kind, _ text: String, duration: Double?, character: String? = nil) {
            if current == nil {
                current = Scene(number: max(sceneNumber, 1), sceneID: "", slugline: "", synopsis: nil, time: time,
                                duration: 0, page: 1, wordCount: 0, lines: [])
            }
            lineID += 1
            current!.lines.append(Line(id: lineID, kind: kind, text: text, character: character, duration: duration))
            time += duration ?? 0
        }

        for t in tokens {
            switch t.kind {
            case .title:
                time += 2000
            case .sceneHeading:
                close()
                startTime = time
                words = 0
                sceneNumber += 1
                time += 2000 // scene padding
                current = Scene(number: sceneNumber, sceneID: t.sceneNumber ?? "", slugline: t.text, synopsis: nil,
                                time: time, duration: 0, page: t.page, wordCount: 0, lines: [])
                add(.heading, t.text, duration: nil)
                words += wordCount(t.text)
            case .action:
                add(.action, t.text, duration: wordCount(t.text) * 200 + 500)
                words += wordCount(t.text)
            case .character:
                character = t.text
                words += wordCount(t.text)
            case .parenthetical:
                add(.parenthetical, t.text, duration: wordCount(t.text) * 300 + 1000, character: character)
                words += wordCount(t.text)
            case .dialogue:
                add(.dialogue, t.text, duration: wordCount(t.text) * 300 + 1000, character: character)
                words += wordCount(t.text)
            case .transition:
                add(.transition, t.text, duration: 1000)
                words += wordCount(t.text)
            case .section:
                if t.depth == 1 {
                    close()
                    current = nil
                    script.sections.append(Section(text: t.text, beforeScene: script.scenes.count))
                } else {
                    add(.section, t.text, duration: nil)
                }
            case .synopsis:
                current?.synopsis = t.text
            default:
                break
            }
        }
        close()
        return script
    }

    private static func wordCount(_ text: String) -> Double {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return 0 }
        return Double(t.split(separator: " ", omittingEmptySubsequences: false).filter { !$0.isEmpty }.count)
    }
}

/// A script-based project on disk: `<folder>/<name>.fountain` plus `<folder>/storyboards/`, which
/// holds `storyboard.settings` and one `Scene-…` project folder per storyboarded scene.
public struct ScriptProject: Sendable, Hashable {
    public var scriptURL: URL
    public var folderURL: URL { scriptURL.deletingLastPathComponent() }
    public var storyboardsURL: URL { folderURL.appending(path: "storyboards", directoryHint: .isDirectory) }
    public var settingsURL: URL { storyboardsURL.appending(path: "storyboard.settings") }

    public init(scriptURL: URL) { self.scriptURL = scriptURL }

    public static func scriptFile(inFolder url: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        let scripts = items.filter { $0.pathExtension.lowercased() == "fountain" }
        return scripts.first { $0.deletingPathExtension().lastPathComponent == url.lastPathComponent }
            ?? scripts.sorted { $0.lastPathComponent < $1.lastPathComponent }.first
    }

    public struct Settings: Sendable, Hashable {
        public var lastScene: Int
        public var aspectRatio: Double

        public init(lastScene: Int, aspectRatio: Double) {
            self.lastScene = lastScene
            self.aspectRatio = aspectRatio
        }
    }

    public func readSettings() -> Settings? {
        guard let data = try? Data(contentsOf: settingsURL),
              let obj = try? JSON.parse(data).objectValue else { return nil }
        let ar = obj["aspectRatio"]?.numberValue ?? obj["aspectRatio"]?.stringValue.flatMap(Double.init) ?? 16.0 / 9.0
        return Settings(lastScene: Int(obj["lastScene"]?.numberValue ?? 0), aspectRatio: ar)
    }

    public func writeSettings(_ settings: Settings) throws {
        try FileManager.default.createDirectory(at: storyboardsURL, withIntermediateDirectories: true)
        // Desktop writes aspectRatio as a string here; it reads either.
        let json = #"{"lastScene":\#(settings.lastScene),"aspectRatio":"\#(settings.aspectRatio)"}"#
        try Data(json.utf8).write(to: settingsURL, options: .atomic)
    }

    /// Reads the script, writing scene IDs into it first if any heading lacks one (as desktop does).
    public func load() throws -> (script: Script, addedIDs: Bool) {
        let raw = try String(contentsOf: scriptURL, encoding: .utf8)
        let (text, added) = Fountain.insertSceneIDs(raw)
        if added { try Data(text.utf8).write(to: scriptURL, options: .atomic) }
        let fallback = scriptURL.deletingPathExtension().lastPathComponent
        return (Script.parse(text, fallbackTitle: fallback), added)
    }

    /// Replaces the script with a new version of it, carrying the scene IDs over so the
    /// storyboards stay with their scenes (see `Fountain.mergeSceneIDs`).
    public func replaceScript(with text: String) throws -> Fountain.SceneIDMerge {
        let previous = (try? String(contentsOf: scriptURL, encoding: .utf8)) ?? ""
        let merged = Fountain.mergeSceneIDs(text, previous: previous)
        try Data(merged.script.utf8).write(to: scriptURL, options: .atomic)
        return merged.merge
    }

    public enum AdoptError: LocalizedError {
        case noScenes, noStoryboard
        public var errorDescription: String? {
            switch self {
            case .noScenes: "Could not find any scenes in this Fountain script. Scene headings start with INT. or EXT."
            case .noStoryboard: "Could not find the project’s .storyboarder file."
            }
        }
    }

    /// Turns a single-storyboard project into a script project, in place: the script goes in
    /// next to `storyboards/`, and the project's boards become the first scene's storyboard,
    /// laid out the way desktop lays out script projects. Everything that was in the folder
    /// moves into that scene's folder; if a move fails, everything is moved back.
    public static func adopt(folder: URL, script text: String) throws -> ScriptProject {
        let fm = FileManager.default
        guard let sceneFile = ProjectStore.sceneFile(inFolder: folder) else { throw AdoptError.noStoryboard }
        let name = sceneFile.deletingPathExtension().lastPathComponent
        let withIDs = Fountain.insertSceneIDs(text).script
        let script = Script.parse(withIDs, fallbackTitle: name)
        guard !Fountain.sceneHeadings(withIDs).isEmpty, let first = script.scenes.first else { throw AdoptError.noScenes }
        let aspectRatio = (try? ProjectFile.decode(Data(contentsOf: sceneFile)).aspectRatio) ?? 16.0 / 9.0

        var scriptURL = folder.appending(path: "\(name).fountain")
        var n = 2
        while fm.fileExists(atPath: scriptURL.path) { scriptURL = folder.appending(path: "\(name) \(n).fountain"); n += 1 }
        let project = ScriptProject(scriptURL: scriptURL)

        // Gather everything into a staging folder first, so a failure can be undone.
        let staging = folder.appending(path: ".adopting-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        let items = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != staging.lastPathComponent }
        var moved: [URL] = []
        do {
            for item in items {
                try fm.moveItem(at: item, to: staging.appending(path: item.lastPathComponent))
                moved.append(item)
            }
            try fm.createDirectory(at: project.storyboardsURL, withIntermediateDirectories: false)
            let sceneFolder = project.storyboardsURL.appending(path: first.folderName, directoryHint: .isDirectory)
            try fm.moveItem(at: staging, to: sceneFolder)
            try fm.moveItem(at: sceneFolder.appending(path: sceneFile.lastPathComponent),
                            to: sceneFolder.appending(path: "\(first.folderName).storyboarder"))
        } catch {
            // Put it all back where it was.
            let sceneFolder = project.storyboardsURL.appending(path: first.folderName)
            let source = fm.fileExists(atPath: staging.path) ? staging : sceneFolder
            if source == sceneFolder {
                try? fm.moveItem(at: sceneFolder.appending(path: "\(first.folderName).storyboarder"),
                                 to: sceneFolder.appending(path: sceneFile.lastPathComponent))
            }
            for item in moved { try? fm.moveItem(at: source.appending(path: item.lastPathComponent), to: item) }
            try? fm.removeItem(at: source)
            try? fm.removeItem(at: project.storyboardsURL)
            throw error
        }
        try Data(withIDs.utf8).write(to: scriptURL, options: .atomic)
        try project.writeSettings(Settings(lastScene: 0, aspectRatio: aspectRatio))
        return project
    }

    /// The existing storyboard folder for a scene, matched on the end of its folder name.
    public func existingFolder(for scene: Script.Scene) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: storyboardsURL, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return items.first { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && url.lastPathComponent.split(separator: "-").last.map(String.init) == scene.folderKey
        }
    }

    /// The scene's storyboard, created on first visit with one blank board.
    public func store(for scene: Script.Scene, aspectRatio: Double) throws -> ProjectStore {
        if let folder = existingFolder(for: scene) {
            try? FileManager.default.createDirectory(at: folder.appending(path: "images"), withIntermediateDirectories: true)
            let file = ProjectStore.sceneFile(inFolder: folder) ?? folder.appending(path: folder.lastPathComponent + ".storyboarder")
            if !FileManager.default.fileExists(atPath: file.path) {
                try ProjectFile(aspectRatio: aspectRatio).encode().write(to: file, options: .atomic)
            }
            return ProjectStore(folderURL: folder, sceneURL: file)
        }
        try FileManager.default.createDirectory(at: storyboardsURL, withIntermediateDirectories: true)
        return try ProjectStore.create(in: storyboardsURL, name: scene.folderName, aspectRatio: aspectRatio)
    }

    /// Board count and first board of each storyboarded scene, for scene cards. Unvisited scenes are absent.
    public func sceneSummaries(_ script: Script) -> [String: (boards: Int, first: Board?, folder: URL)] {
        var result: [String: (Int, Board?, URL)] = [:]
        for scene in script.scenes {
            guard let folder = existingFolder(for: scene), let file = ProjectStore.sceneFile(inFolder: folder),
                  let data = try? Data(contentsOf: file), let project = try? ProjectFile.decode(data) else { continue }
            result[scene.sceneID] = (project.boards.count, project.boards.first, folder)
        }
        return result
    }
}

#if os(macOS)
import AppKit
#endif
import SwiftUI
import StoryboardKit

/// What the library's context menu does to a project on disk: rename, duplicate, pack it up to
/// share, and export its boards. All file work runs off the main thread.
nonisolated enum ProjectActions {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    // MARK: Names

    /// A name that works as a folder and file name: no slashes or colons, not hidden.
    static func fileName(_ name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while s.hasPrefix(".") { s.removeFirst() }
        return s
    }

    private static func uniqueFolder(in parent: URL, base: String) -> URL {
        var name = base, n = 2
        while FileManager.default.fileExists(atPath: parent.appending(path: name).path) {
            name = "\(base) \(n)"; n += 1
        }
        return parent.appending(path: name, directoryHint: .isDirectory)
    }

    // MARK: Rename

    /// Renames the project folder and its `.storyboarder` (or `.fountain`) file, as desktop names
    /// them alike. A screenplay with a title page gets the new title too, since that's its name.
    static func rename(_ entry: ProjectLibrary.Entry, to newName: String) throws {
        let name = fileName(newName)
        guard !name.isEmpty else { throw Failure(message: "Please enter a name.") }
        let fm = FileManager.default
        let old = entry.folderURL
        let dest = old.deletingLastPathComponent().appending(path: name, directoryHint: .isDirectory)
        let caseOnly = dest.path.lowercased() == old.standardizedFileURL.path.lowercased()
        if dest.standardizedFileURL.path != old.standardizedFileURL.path {
            if fm.fileExists(atPath: dest.path), !caseOnly {
                throw Failure(message: "There’s already a project called “\(name)”.")
            }
            if caseOnly {
                // Case-insensitive volume: step through a temporary name.
                let temp = old.deletingLastPathComponent().appending(path: ".rename-\(UUID().uuidString)")
                try fm.moveItem(at: old, to: temp)
                try fm.moveItem(at: temp, to: dest)
            } else {
                try fm.moveItem(at: old, to: dest)
            }
        }
        if let script = entry.script {
            let current = dest.appending(path: script.scriptURL.lastPathComponent)
            let renamed = dest.appending(path: "\(name).fountain")
            try retitle(current, to: newName.trimmingCharacters(in: .whitespacesAndNewlines))
            if current.lastPathComponent != renamed.lastPathComponent { try moveFile(current, to: renamed) }
        } else {
            let current = dest.appending(path: entry.sceneURL.lastPathComponent)
            let renamed = dest.appending(path: "\(name).storyboarder")
            if current.lastPathComponent != renamed.lastPathComponent { try moveFile(current, to: renamed) }
        }
    }

    private static func moveFile(_ from: URL, to: URL) throws {
        let fm = FileManager.default
        if from.lastPathComponent.lowercased() == to.lastPathComponent.lowercased() {
            let temp = from.deletingLastPathComponent().appending(path: ".rename-\(UUID().uuidString)")
            try fm.moveItem(at: from, to: temp)
            try fm.moveItem(at: temp, to: to)
        } else {
            guard !fm.fileExists(atPath: to.path) else { throw Failure(message: "“\(to.lastPathComponent)” already exists.") }
            try fm.moveItem(at: from, to: to)
        }
    }

    /// Rewrites the `Title:` of a screenplay's title page, if it has one.
    static func retitle(_ scriptURL: URL, to title: String) throws {
        guard let text = try? String(contentsOf: scriptURL, encoding: .utf8),
              let updated = retitled(text, to: title), updated != text else { return }
        try Data(updated.utf8).write(to: scriptURL, options: .atomic)
    }

    static func retitled(_ text: String, to title: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        // The title page is the opening block, up to the first blank line.
        let end = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).isEmpty } ?? lines.count
        guard let i = lines[..<end].firstIndex(where: { $0.lowercased().hasPrefix("title:") }) else { return nil }
        let cr = lines[i].hasSuffix("\r") ? "\r" : ""
        lines[i] = "Title: \(title)\(cr)"
        // Drop the old value's indented continuation lines.
        var j = i + 1
        while j < end, let c = lines[j].first, c == " " || c == "\t" { j += 1 }
        lines.removeSubrange((i + 1)..<j)
        return lines.joined(separator: "\n")
    }

    // MARK: Duplicate

    /// Copies the project into Storyboarder's own folder as “<name> Copy”, and dates it now so
    /// it shows up first.
    static func duplicate(_ entry: ProjectLibrary.Entry) throws {
        let fm = FileManager.default
        let base = fileName(entry.folderURL.lastPathComponent) + " Copy"
        let dest = uniqueFolder(in: ProjectLibrary.documentsURL, base: base)
        let name = dest.lastPathComponent
        try fm.copyItem(at: entry.folderURL, to: dest)
        let file: URL
        if let script = entry.script {
            let copied = dest.appending(path: script.scriptURL.lastPathComponent)
            file = dest.appending(path: "\(name).fountain")
            try retitle(copied, to: "\(entry.name) Copy")
            if copied != file { try fm.moveItem(at: copied, to: file) }
        } else {
            let copied = dest.appending(path: entry.sceneURL.lastPathComponent)
            file = dest.appending(path: "\(name).storyboarder")
            if copied != file { try fm.moveItem(at: copied, to: file) }
        }
        try? fm.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path)
    }

    // MARK: Share

    private static func shareFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "Share/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The whole project folder as a `.zip`, ready to send to desktop Storyboarder or another iPad.
    static func archive(_ entry: ProjectLibrary.Entry) throws -> URL {
        var result: Result<URL, Error> = .failure(Failure(message: "The project couldn’t be packed."))
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: entry.folderURL, options: .forUploading, error: &coordinatorError) { zip in
            result = Result {
                let dest = try shareFolder().appending(path: "\(fileName(entry.name)).zip")
                try FileManager.default.copyItem(at: zip, to: dest)
                return dest
            }
        }
        if let coordinatorError { throw coordinatorError }
        return try result.get()
    }

    /// Every board flattened to a full-size PNG, named by shot (and scene, for scripts).
    static func boardImages(_ entry: ProjectLibrary.Entry) throws -> [URL] {
        guard let made = PDFProjectSource.load(entry) else { throw Failure(message: "The project couldn’t be read.") }
        let dir = try shareFolder()
        let base = fileName(entry.name)
        var urls: [URL] = []
        for (s, scene) in made.project.scenes.enumerated() {
            for (b, board) in scene.file.boards.enumerated() {
                guard let image = BoardRenderer.flatten(board: board, store: scene.store, aspectRatio: scene.file.aspectRatio),
                      let png = ImageDecoding.pngData(image) else { continue }
                let shot = board.shot.isEmpty ? "\(b + 1)" : board.shot
                let label = made.project.scenes.count > 1 || entry.script != nil ? "\(s + 1).\(shot)" : shot
                let url = dir.appending(path: "\(base) \(fileName(label)).png")
                try png.write(to: url, options: .atomic)
                urls.append(url)
            }
        }
        guard !urls.isEmpty else { throw Failure(message: "There are no boards to export yet.") }
        return urls
    }

    // MARK: Files

    /// Opens the Files app at the project's folder.
    @MainActor static func showInFiles(_ entry: ProjectLibrary.Entry) {
        #if os(macOS)
        NSWorkspace.shared.activateFileViewerSelecting([entry.script?.scriptURL ?? entry.folderURL])
        return
        #endif
        let path = entry.folderURL.absoluteString
        guard path.hasPrefix("file://"), let url = URL(string: "shareddocuments://" + path.dropFirst("file://".count)) else { return }
        PlatformSystem.open(url)
    }
}

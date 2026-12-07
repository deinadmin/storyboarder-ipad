import SwiftUI
import StoryboardKit
import UniformTypeIdentifiers

extension UTType {
    static let storyboarder = UTType(importedAs: "com.wonderunit.storyboarder")
}

/// Every project the app knows about: folders in the app's Documents (visible in Files as
/// "On My iPad › Storyboarder") plus external folders the user granted access to.
@Observable
final class ProjectLibrary {
    nonisolated struct Entry: Identifiable, Hashable, Sendable {
        var id: URL { folderURL }
        var folderURL: URL
        var sceneURL: URL
        var name: String
        var boardCount: Int
        var shotCount: Int
        var duration: Double
        var aspectRatio: Double
        var modified: Date
        var isExternal: Bool
        var firstBoard: Board?

        var store: ProjectStore { ProjectStore(folderURL: folderURL, sceneURL: sceneURL) }
    }

    private(set) var entries: [Entry] = []
    private(set) var isLoading = false
    var lastError: String?

    private let defaults = UserDefaults.standard
    private let bookmarksKey = "externalProjectBookmarks"
    private var accessedURLs: Set<URL> = []

    static var documentsURL: URL { URL.documentsDirectory }

    init() {
        installSamplesIfNeeded()
    }

    // MARK: Refresh

    func refresh() async {
        isLoading = true
        let external = resolveBookmarks()
        let documents = Self.documentsURL
        let found = await Task.detached(priority: .userInitiated) {
            Self.scan(documents: documents, external: external)
        }.value
        withAnimation(Theme.morph) {
            entries = found
            isLoading = false
        }
    }

    nonisolated private static func scan(documents: URL, external: [URL]) -> [Entry] {
        let fm = FileManager.default
        let local = (try? fm.contentsOfDirectory(at: documents, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        var result: [Entry] = []
        var seen = Set<URL>()
        for folder in local where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if let e = entry(folder: folder, external: false), seen.insert(e.folderURL.standardizedFileURL).inserted { result.append(e) }
        }
        for folder in external {
            if let e = entry(folder: folder, external: true), seen.insert(e.folderURL.standardizedFileURL).inserted { result.append(e) }
        }
        return result.sorted { $0.modified > $1.modified }
    }

    nonisolated private static func entry(folder: URL, external: Bool) -> Entry? {
        guard let scene = ProjectStore.sceneFile(inFolder: folder),
              let data = try? Data(contentsOf: scene),
              let file = try? ProjectFile.decode(data) else { return nil }
        let modified = (try? scene.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return Entry(folderURL: folder, sceneURL: scene, name: scene.deletingPathExtension().lastPathComponent,
                     boardCount: file.boards.count, shotCount: file.shotCount, duration: file.totalDuration,
                     aspectRatio: file.aspectRatio, modified: modified, isExternal: external, firstBoard: file.boards.first)
    }

    // MARK: External folders

    private func resolveBookmarks() -> [URL] {
        let stored = defaults.array(forKey: bookmarksKey) as? [Data] ?? []
        var urls: [URL] = []
        var refreshed: [Data] = []
        for data in stored {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { continue }
            if !accessedURLs.contains(url), url.startAccessingSecurityScopedResource() { accessedURLs.insert(url) }
            urls.append(url)
            refreshed.append(stale ? ((try? url.bookmarkData()) ?? data) : data)
        }
        defaults.set(refreshed, forKey: bookmarksKey)
        return urls
    }

    enum AddResult { case added(URL), needsFolderAccess(URL), failed(String) }

    /// Adds a project picked in Files: either its folder, or its `.storyboarder` file.
    func addExternal(_ url: URL) -> AddResult {
        let scoped = url.startAccessingSecurityScopedResource()
        if scoped { accessedURLs.insert(url) }
        do {
            let store = try ProjectStore.locate(url)
            if store.folderURL.path.hasPrefix(Self.documentsURL.path) { return .added(store.folderURL) }
            if url.pathExtension.lowercased() == "storyboarder" {
                // A grant for the file alone doesn't cover the sibling images/ folder.
                return .needsFolderAccess(store.folderURL)
            }
            var bookmarks = defaults.array(forKey: bookmarksKey) as? [Data] ?? []
            if let data = try? store.folderURL.bookmarkData() { bookmarks.append(data) }
            defaults.set(bookmarks, forKey: bookmarksKey)
            return .added(store.folderURL)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func forget(_ entry: Entry) {
        let stored = defaults.array(forKey: bookmarksKey) as? [Data] ?? []
        let kept = stored.filter { data in
            var stale = false
            let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
            return url?.standardizedFileURL != entry.folderURL.standardizedFileURL
        }
        defaults.set(kept, forKey: bookmarksKey)
        withAnimation(Theme.morph) { entries.removeAll { $0.id == entry.id } }
    }

    func delete(_ entry: Entry) {
        guard !entry.isExternal else { forget(entry); return }
        try? FileManager.default.removeItem(at: entry.folderURL)
        withAnimation(Theme.morph) { entries.removeAll { $0.id == entry.id } }
    }

    // MARK: Creating

    func create(name: String, aspectRatio: Double) throws -> Entry {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let store = try ProjectStore.create(in: Self.documentsURL, name: trimmed.isEmpty ? "Untitled" : trimmed, aspectRatio: aspectRatio)
        let entry = Entry(folderURL: store.folderURL, sceneURL: store.sceneURL, name: store.name, boardCount: 1, shotCount: 1,
                          duration: 2000, aspectRatio: aspectRatio, modified: .now, isExternal: false, firstBoard: nil)
        withAnimation(Theme.morph) { entries.insert(entry, at: 0) }
        return entry
    }

    func entry(for folder: URL) -> Entry? {
        entries.first { $0.folderURL.standardizedFileURL == folder.standardizedFileURL }
    }

    // MARK: Samples

    private func installSamplesIfNeeded() {
        let key = "installedSamples.v1"
        guard !defaults.bool(forKey: key),
              let samples = Bundle.main.url(forResource: "Samples", withExtension: nil) else { return }
        let items = (try? FileManager.default.contentsOfDirectory(at: samples, includingPropertiesForKeys: nil)) ?? []
        for item in items {
            let dest = Self.documentsURL.appending(path: item.lastPathComponent)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.copyItem(at: item, to: dest)
            }
        }
        defaults.set(true, forKey: key)
    }
}

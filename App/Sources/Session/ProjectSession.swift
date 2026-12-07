import SwiftUI
import StoryboardKit

enum WorkspaceMode: String, Hashable, CaseIterable {
    case draw, overview, screening

    var roomLevel: Double {
        switch self {
        case .draw: RoomLevel.studio
        case .overview: RoomLevel.overview
        case .screening: RoomLevel.screening
        }
    }
}

/// One open project: the scene model, the current board, previews and (later) drawing state.
@Observable
final class ProjectSession {
    let store: ProjectStore
    var file: ProjectFile
    var currentIndex: Int = 0 {
        didSet { if currentIndex != oldValue { updateAmbientTint() } }
    }
    var mode: WorkspaceMode = .draw
    /// Bumped per board when its pixels change, so previews reload.
    private(set) var revisions: [String: Int] = [:]
    var ambientTint: Color = Theme.tally

    let previews = PreviewCache()
    var metadataDirty = false

    var name: String { store.name }
    var aspectRatio: Double { file.aspectRatio }
    var boards: [Board] { file.boards }
    var currentBoard: Board? { file.boards.indices.contains(currentIndex) ? file.boards[currentIndex] : nil }

    init(store: ProjectStore, file: ProjectFile) {
        self.store = store
        self.file = file
        updateAmbientTint()
    }

    static func open(_ entry: ProjectLibrary.Entry) async throws -> ProjectSession {
        let store = entry.store
        let result = try await store.load()
        let session = ProjectSession(store: store, file: result.file)
        if result.migrated { session.metadataDirty = true }
        return session
    }

    // MARK: Navigation

    func select(_ index: Int) {
        guard file.boards.indices.contains(index) else { return }
        currentIndex = index
    }

    func step(_ delta: Int) {
        select(min(max(0, currentIndex + delta), file.boards.count - 1))
    }

    // MARK: Previews

    func revision(of board: Board) -> Int { revisions[board.uid, default: 0] }

    func markPixelsChanged(_ uid: String) {
        revisions[uid, default: 0] += 1
        previews.invalidate(uid: uid)
    }

    func preview(for board: Board, maxPixel: Int) async -> CGImage? {
        let key = PreviewCache.Key(uid: board.uid, revision: revision(of: board), bucket: PreviewCache.bucket(maxPixel))
        if let hit = previews.image(for: key) { return hit }
        let store = store, ar = aspectRatio, b = board, px = key.bucket
        let image = await Task.detached(priority: .userInitiated) {
            BoardRenderer.preview(board: b, store: store, aspectRatio: ar, maxPixel: px)
        }.value
        if let image { previews.insert(image, for: key) }
        return image
    }

    private func updateAmbientTint() {
        guard let board = currentBoard else { return }
        Task {
            guard let image = await preview(for: board, maxPixel: 64) else { return }
            let avg = BoardRenderer.averageColor(of: image)
            // Boards are mostly white paper; push the hue so the room picks up a mood.
            let boosted = (r: pow(avg.r, 3), g: pow(avg.g, 3), b: pow(avg.b, 3))
            withAnimation(.easeInOut(duration: 1.2)) { ambientTint = Color(rgb: boosted) }
        }
    }
}

/// Decoded board previews, keyed by board uid, edit revision and size bucket.
final class PreviewCache {
    struct Key: Hashable {
        var uid: String
        var revision: Int
        var bucket: Int
        var string: NSString { "\(uid)#\(revision)#\(bucket)" as NSString }
    }

    private final class Box { let image: CGImage; init(_ i: CGImage) { image = i } }
    private let cache = NSCache<NSString, Box>()
    private var keysByUID: [String: Set<NSString>] = [:]

    init() { cache.totalCostLimit = 256 * 1024 * 1024 }

    static func bucket(_ px: Int) -> Int {
        for b in [128, 256, 512, 1024, 2048] where px <= b { return b }
        return 4096
    }

    func image(for key: Key) -> CGImage? { cache.object(forKey: key.string)?.image }

    func insert(_ image: CGImage, for key: Key) {
        cache.setObject(Box(image), forKey: key.string, cost: image.bytesPerRow * image.height)
        keysByUID[key.uid, default: []].insert(key.string)
    }

    func invalidate(uid: String) {
        for k in keysByUID[uid] ?? [] { cache.removeObject(forKey: k) }
        keysByUID[uid] = nil
    }
}

import SwiftUI
import StoryboardKit
import BrushEngine

enum WorkspaceMode: String, Hashable, CaseIterable {
    case draw, overview, shotGenerator, screening

    var roomLevel: Double {
        switch self {
        case .draw, .shotGenerator: RoomLevel.studio
        case .overview: RoomLevel.overview
        case .screening: RoomLevel.screening
        }
    }
}

/// One open project: the scene model, the current board, drawing state, undo and saving.
@Observable
final class ProjectSession {
    let store: ProjectStore
    var file: ProjectFile
    var currentIndex: Int = 0 {
        didSet { if currentIndex != oldValue { currentBoardChanged() } }
    }
    var mode: WorkspaceMode = .draw {
        didSet { if mode != oldValue { modeChanged(from: oldValue) } }
    }
    var ambientTint: Color = Theme.tally

    /// Bumped per board when its pixels change, so previews reload.
    private(set) var revisions: [String: Int] = [:]
    let previews = PreviewCache()
    @ObservationIgnored private var liveFlats: [String: CGImage] = [:]

    // Drawing
    let engine: CanvasEngine?
    /// The board whose pixels the live canvas shows (it may be the one before the current board).
    private(set) var loadedUID: String?
    /// The board whose pixels are decoding for the canvas, and the task doing it.
    @ObservationIgnored private var pendingUID: String?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// Boards being decoded in the background for the next switch.
    @ObservationIgnored private var prefetching: Set<String> = []
    var tool: Tool = .pencil { didSet { applyTool() } }
    var toolSettings: [Tool: ToolSettings] = [:] { didSet { applyTool(); persistTools() } }
    var previousTool: Tool = .pencil
    var isStroking = false
    var showInspector = false
    #if os(macOS)
    /// The live canvas, for the View menu's zoom commands.
    @ObservationIgnored weak var canvasView: CanvasView?
    #endif
    /// The Shot Generator's right column (inspector and map) is open.
    var sgSidebar = true
    /// A text field has focus: single-key shortcuts (space, N, arrows) must leave keys alone.
    var editingText = false
    var onionSkin = false { didSet { engine?.onionEnabled = onionSkin; refreshOnion() } }
    var hiddenLayers: Set<LayerKey> = [] { didSet { engine?.hiddenLayers = hiddenLayers } }

    // Canvas aids
    /// The lasso tool is active (pencil and finger select instead of drawing).
    var selecting = false
    /// Mirrors the engine's selection for the overlay and action bar.
    var selection: SelectionState?
    var guides: Set<Guide> = [] { didSet { UserDefaults.standard.set(guides.map(\.rawValue), forKey: "guides.v1") } }
    var showCaptions = false
    /// The photo or file picker the Import button or File › Import asked for.
    var importRequest: ImportRequest?
    /// The Import Script picker is up: Update Script… in a script project, Add Script… otherwise.
    var scriptImportRequested = false
    /// File › Print or Export to PDF… is up.
    var pdfExportRequested = false
    /// Board sound players, screening playback and the microphone recorder.
    let sounds = SoundBank()
    let screening = ScreeningPlayer()
    let recorder = BoardRecorder()
    var audioError: String?
    /// Asks the workspace to show its audio file picker (a nested `fileImporter` won't present).
    var audioImportRequested = false
    /// The Shot Generator's model, built the first time its tab opens and kept (with its 3D view,
    /// off screen while another mode is up) until the project or scene closes, so coming back is
    /// instant. See `closeShotGenerator()`.
    var shotGenerator: ShotGeneratorModel?
    /// The mode Play was opened from, where leaving it returns.
    var modeBeforePlay: WorkspaceMode = .draw

    // Undo
    let history = History()
    @ObservationIgnored var reorderSnapshot: History.BoardsSnapshot?

    // Saving
    private(set) var isSaving = false
    private(set) var lastSaveError: String?
    @ObservationIgnored private var metadataDirty = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var liveFlatTask: Task<Void, Never>?
    @ObservationIgnored private var liveFlatPendingUID: String?

    var name: String { store.name }
    var aspectRatio: Double { file.aspectRatio }
    var boards: [Board] { file.boards }
    var currentBoard: Board? { file.boards.indices.contains(currentIndex) ? file.boards[currentIndex] : nil }
    var settings: ToolSettings { toolSettings[tool] ?? tool.defaults }

    init(store: ProjectStore, file: ProjectFile) {
        self.store = store
        self.file = file
        engine = CanvasEngine(aspectRatio: file.aspectRatio)
        toolSettings = Self.loadTools()
        engine?.strokeCommitted = { [weak self] edit, length in self?.strokeCommitted(edit, length: length) }
        guides = Set((UserDefaults.standard.stringArray(forKey: "guides.v1") ?? []).compactMap(Guide.init(rawValue:)))
        applyTool()
        currentBoardChanged()
        screening.session = self
        refreshSounds()
    }

    static func open(_ entry: ProjectLibrary.Entry) async throws -> ProjectSession {
        let store = entry.store
        let result = try await store.load()
        let session = ProjectSession(store: store, file: result.file)
        if result.migrated { session.metadataDirty = true; session.scheduleSave() }
        session.repairDesktopFiles()
        // The first board's pixels go up before the workspace appears, so it never opens on a blank stage.
        await session.waitForCurrentBoard()
        return session
    }

    /// Writes thumbnails, posterframes and layer files desktop expects but that older iPad
    /// builds didn't create for boards that were never drawn on.
    func repairDesktopFiles() {
        let file = file, store = store
        Task.detached(priority: .utility) {
            for write in BoardRenderer.missingDesktopFiles(file: file, store: store) {
                try? await store.writeImage(write.data, as: write.filename)
            }
        }
    }

    // MARK: Navigation

    func select(_ index: Int) {
        guard file.boards.indices.contains(index) else { return }
        currentIndex = index
    }

    func step(_ delta: Int) {
        select(min(max(0, currentIndex + delta), file.boards.count - 1))
    }

    func index(of uid: String) -> Int? { file.boards.firstIndex { $0.uid == uid } }

    /// After list edits the index may be unchanged while the board under it is different.
    func syncCurrentBoard() {
        if engine?.current?.uid != currentBoard?.uid { currentBoardChanged() }
    }

    private func currentBoardChanged() {
        screening.boardChanged()
        // The Shot Generator shows the current board's scene, so picking a board there opens its shot.
        if mode == .shotGenerator, let uid = currentBoard?.uid { shotGenerator?.follow(uid) }
        // In Play the canvas isn't on screen: loading every board it cuts or scrubs past into it
        // (and its onion skin) would only compete with the screening. That waits for Draw.
        guard mode != .screening else {
            if !screening.scrubbing { updateAmbientTint() }
            return
        }
        updateAmbientTint()
        loadCurrentBoard()
        refreshOnion()
    }

    /// Leaving Play: bring the canvas (and onion skin) up to the board Play stopped on.
    func catchUpCanvas() {
        guard let engine, engine.current?.uid != currentBoard?.uid else { return }
        loadCurrentBoard()
        refreshOnion()
    }

    // MARK: Loading board pixels

    /// The current board's pixels are on the live canvas (editable, guides and overlays up).
    var canvasReady: Bool { loadedUID == currentBoard?.uid }
    /// A picture is on the live canvas: the current board's, or the previous board's while the
    /// current one decodes. Nil only before the first board is shown.
    var canvasShowing: Bool { loadedUID != nil }

    /// Waits until the current board's pixels are on the canvas (a project waits for its first board).
    func waitForCurrentBoard() async { await loadTask?.value }

    private func loadCurrentBoard() {
        guard let engine, let board = currentBoard else { return }
        let uid = board.uid
        // Resident boards show at once. So does a board with nothing on it yet: a fresh canvas is blank.
        if engine.isResident(uid) || board.layers.isEmpty {
            loadTask?.cancel()
            pendingUID = nil
            _ = engine.show(uid: uid, referenceOpacity: board.referenceOpacity)
            loadedUID = uid
            engine.acceptsInput = true
            refreshSelection()
            prefetchNeighbours()
            return
        }
        // Otherwise the picture on the canvas stays (not editable) until this board's pixels are
        // decoded, then the swap happens in one step: there is no moment without a board.
        guard pendingUID != uid else { return }
        loadTask?.cancel()
        pendingUID = uid
        engine.acceptsInput = false
        let store = store, size = engine.workingSize, layers = board.layers, opacity = board.referenceOpacity
        loadTask = Task {
            let decoded = await Self.decodeLayers(layers, store: store, size: size)
            guard !Task.isCancelled, pendingUID == uid, currentBoard?.uid == uid else { return }
            pendingUID = nil
            engine.warm(uid: uid, referenceOpacity: opacity, layers: decoded)
            _ = engine.show(uid: uid, referenceOpacity: opacity)
            loadedUID = uid
            engine.acceptsInput = true
            refreshSelection()
            refreshOnion()
            prefetchNeighbours()
        }
    }

    /// Decodes a board's layer images to working size, off the main thread.
    private static func decodeLayers(_ layers: [LayerKey: LayerRef], store: ProjectStore,
                                     size: (width: Int, height: Int)) async -> [(LayerKey, PixelBuffer)] {
        await Task.detached(priority: .userInitiated) { () -> [(LayerKey, PixelBuffer)] in
            layers.compactMap { key, ref in
                guard let image = store.image(ref.url),
                      let pixels = PixelBuffer(image: image, width: size.width, height: size.height),
                      !pixels.isEmpty else { return nil }
                return (key, pixels)
            }
        }.value
    }

    /// Decodes the boards either side of the current one in the background, so stepping to them
    /// is instant rather than waiting on their pixels.
    private func prefetchNeighbours() {
        guard let engine, mode != .screening else { return }
        for i in [currentIndex - 1, currentIndex + 1] where file.boards.indices.contains(i) {
            let board = file.boards[i]
            guard !engine.isResident(board.uid), !board.layers.isEmpty, !prefetching.contains(board.uid) else { continue }
            let uid = board.uid, opacity = board.referenceOpacity, layers = board.layers
            let store = store, size = engine.workingSize
            prefetching.insert(uid)
            Task {
                let decoded = await Self.decodeLayers(layers, store: store, size: size)
                prefetching.remove(uid)
                engine.warm(uid: uid, referenceOpacity: opacity, layers: decoded)
            }
        }
    }

    // MARK: Tools

    private func applyTool() {
        engine?.tool = tool
        engine?.settings = settings
    }

    func selectTool(_ new: Tool) {
        if selecting { setSelecting(false) }
        guard new != tool else { return }
        previousTool = tool
        tool = new
    }

    func swapToPreviousTool() {
        selectTool(tool == .eraser ? previousTool : .eraser)
    }

    func updateSettings(_ change: (inout ToolSettings) -> Void) {
        var s = settings
        change(&s)
        toolSettings[tool] = s
    }

    private static let toolsKey = "toolSettings.v1"

    private static func loadTools() -> [Tool: ToolSettings] {
        guard let data = UserDefaults.standard.data(forKey: toolsKey),
              let decoded = try? JSONDecoder().decode([String: ToolSettings].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: decoded.compactMap { k, v in Tool(rawValue: k).map { ($0, v) } })
    }

    @ObservationIgnored private var persistToolsTask: Task<Void, Never>?

    /// Sliders change settings every frame; write them out once the hand rests instead.
    private func persistTools() {
        persistToolsTask?.cancel()
        persistToolsTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            let raw = Dictionary(uniqueKeysWithValues: toolSettings.map { ($0.key.rawValue, $0.value) })
            if let data = try? JSONEncoder().encode(raw) { UserDefaults.standard.set(data, forKey: Self.toolsKey) }
        }
    }

    // MARK: Strokes, undo

    private func strokeCommitted(_ edit: PixelEdit, length: Double) {
        history.push(.pixels(edit))
        if let i = index(of: edit.boardUID) {
            file.boards[i].lineMileage += length
            for key in edit.layers { file.boards[i].ensureLayer(key) }
        }
        pixelsChanged(edit.boardUID)
    }

    func undo() { perform(history.popUndo(), undo: true) }
    func redo() { perform(history.popRedo(), undo: false) }

    private func perform(_ item: History.Item?, undo: Bool) {
        guard let item else { return }
        switch item {
        case .pixels(let edit):
            guard let engine, engine.isResident(edit.boardUID), let i = index(of: edit.boardUID) else { return }
            if i != currentIndex { withAnimation(Theme.snap) { select(i) } }
            engine.apply(edit, undo: undo)
            pixelsChanged(edit.boardUID)
        case .boards(let before, let after):
            let snapshot = undo ? before : after
            withAnimation(Theme.morph) {
                file.boards = snapshot.boards
                Timing.renumber(&file)
                select(min(snapshot.currentIndex, file.boards.count - 1))
            }
            syncCurrentBoard()
            metadataChanged()
        }
    }

    /// Records a board-list change (reorder, insert, delete, metadata) for undo.
    func recordBoards(_ change: () -> Void) {
        let before = History.BoardsSnapshot(boards: file.boards, currentIndex: currentIndex)
        change()
        Timing.renumber(&file)
        syncCurrentBoard()
        let after = History.BoardsSnapshot(boards: file.boards, currentIndex: currentIndex)
        guard before.boards != after.boards else { return }
        history.push(.boards(before: before, after: after))
        metadataChanged()
    }

    // MARK: Change tracking

    func pushHistory(before: History.BoardsSnapshot) {
        let after = History.BoardsSnapshot(boards: file.boards, currentIndex: currentIndex)
        guard before.boards != after.boards else { return }
        history.push(.boards(before: before, after: after))
    }

    func metadataChanged() {
        metadataDirty = true
        scheduleSave()
        refreshSounds()
    }

    private func pixelsChanged(_ uid: String) {
        revisions[uid, default: 0] += 1
        scheduleLiveFlat(uid)
        scheduleSave()
    }

    /// Re-renders a board's preview from the GPU shortly after edits.
    private func scheduleLiveFlat(_ uid: String) {
        liveFlatTask?.cancel()
        liveFlatPendingUID = uid
        liveFlatTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await renderLiveFlat(uid)
        }
    }

    private func renderLiveFlat(_ uid: String) async {
        liveFlatPendingUID = nil
        guard let engine, let pixels = engine.flatten(uid: uid) else { return }
        let image = await Task.detached { pixels.scaled(width: pixels.width / 2, height: pixels.height / 2) }.value
        liveFlats[uid] = image
        previews.invalidate(uid: uid)
        revisions[uid, default: 0] += 1
        if uid == currentBoard?.uid { updateAmbientTint() }
    }

    /// Renders any pending edit into the preview now, so a mode change flies the latest pixels.
    func flushLivePreview() async {
        guard let uid = liveFlatPendingUID else { return }
        liveFlatTask?.cancel()
        await renderLiveFlat(uid)
    }

    /// A preview that is already in memory (this size, else any other), for instant display.
    func cachedPreview(for board: Board, maxPixel: Int) -> CGImage? {
        let rev = revision(of: board)
        let want = PreviewCache.bucket(maxPixel)
        let order = [want] + [4096, 2048, 1024, 512, 256, 128].filter { $0 != want }
        for b in order {
            if let hit = previews.image(for: .init(uid: board.uid, revision: rev, bucket: b)) { return hit }
        }
        return nil
    }

    // MARK: Previews

    func revision(of board: Board) -> Int { revisions[board.uid, default: 0] }

    func preview(for board: Board, maxPixel: Int) async -> CGImage? {
        let key = PreviewCache.Key(uid: board.uid, revision: revision(of: board), bucket: PreviewCache.bucket(maxPixel))
        if let hit = previews.image(for: key) { return hit }
        let store = store, ar = aspectRatio, b = board, px = key.bucket, live = liveFlats[board.uid]
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            if let live { return ImageScaling.fit(live, maxPixel: px) }
            return BoardRenderer.preview(board: b, store: store, aspectRatio: ar, maxPixel: px)
        }.value
        if let image { previews.insert(image, for: key) }
        return image
    }

    func updateAmbientTint() {
        guard let board = currentBoard else { return }
        Task {
            guard let image = await preview(for: board, maxPixel: 64) else { return }
            let avg = BoardRenderer.averageColor(of: image)
            // Boards are mostly white paper; push the hue so the room picks up a mood.
            let boosted = (r: pow(avg.r, 3), g: pow(avg.g, 3), b: pow(avg.b, 3))
            withAnimation(.easeInOut(duration: 1.2)) { ambientTint = Color(rgb: boosted) }
        }
    }

    // MARK: Onion skin

    private func refreshOnion() {
        guard let engine else { return }
        guard onionSkin else { engine.onionSkin = (nil, nil); return }
        let neighbours = [currentIndex - 1, currentIndex + 1].map { file.boards.indices.contains($0) ? file.boards[$0] : nil }
        let store = store, ar = aspectRatio
        let flats: [CGImage?] = neighbours.map { board in
            guard let board, let pixels = engine.flatten(uid: board.uid, includeNotes: false, includeReference: false, background: false) else { return nil }
            return pixels.scaled(width: pixels.width / 2, height: pixels.height / 2)
        }
        engine.onionSkin = (flats[0], flats[1])
        // Boards not on the GPU are decoded from disk.
        let missing = neighbours.enumerated().filter { flats[$0.offset] == nil && $0.element != nil }
        guard !missing.isEmpty else { return }
        let uid = currentBoard?.uid
        Task {
            var result = (flats[0], flats[1])
            for (offset, board) in missing {
                guard let board else { continue }
                let image = await Task.detached {
                    BoardRenderer.flatten(board: board, store: store, aspectRatio: ar, maxPixel: 1800, includeNotes: false, includeReference: false, background: false)
                }.value
                if offset == 0 { result.0 = image } else { result.1 = image }
            }
            guard onionSkin, currentBoard?.uid == uid else { return }
            engine.onionSkin = result
        }
    }

    // MARK: Saving

    /// Saves everything now and drops any pending save, before the project's files move.
    func saveForMove() async {
        saveTask?.cancel()
        while isSaving { try? await Task.sleep(for: .milliseconds(50)) }
        await save()
        saveTask?.cancel()
    }

    func scheduleSave(after delay: Duration = .seconds(2)) {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await save()
        }
    }

    /// Writes dirty layers (downsampled to file resolution), posterframes, thumbnails and the
    /// scene JSON. Safe to call often; only changed boards are encoded.
    func save() async {
        guard !isSaving else { scheduleSave(after: .milliseconds(500)); return }
        let dirty = engine?.dirtyCanvases ?? []
        guard metadataDirty || !dirty.isEmpty else { return }
        isSaving = true
        defer { isSaving = false }
        engine?.finishGPUWork()

        struct Job: Sendable {
            var layers: [(String, PixelBuffer)]
            var flat: PixelBuffer?
            var posterframe: String
            var thumbnail: String
        }
        var jobs: [Job] = []
        var cleaned: [(BoardCanvas, Set<LayerKey>)] = []
        let now = Date.now
        for canvas in dirty {
            guard let i = index(of: canvas.uid) else { continue }
            let keys = canvas.dirtyLayers
            var layers: [(String, PixelBuffer)] = []
            for key in keys {
                let ref = file.boards[i].ensureLayer(key)
                let pixels = canvas.readback(key) ?? PixelBuffer(empty: engine!.workingSize)
                layers.append((ref.url, pixels))
            }
            file.boards[i].lastEdited = (now.timeIntervalSince1970 * 1000).rounded()
            let url = file.boards[i].url
            jobs.append(Job(layers: layers, flat: engine?.flatten(uid: canvas.uid),
                            posterframe: Filenames.posterframe(boardURL: url), thumbnail: Filenames.thumbnail(boardURL: url)))
            cleaned.append((canvas, keys))
            canvas.markClean(keys)
        }
        metadataDirty = false
        let snapshot = file
        let fileSize = engine?.fileSize ?? Geometry.canvasSize(aspectRatio: aspectRatio)
        let thumbSize = Geometry.thumbnailSize(aspectRatio: aspectRatio)
        let store = store
        do {
            let writes = await Task.detached(priority: .utility) { () -> [ProjectStore.ImageWrite] in
                var writes: [ProjectStore.ImageWrite] = []
                for job in jobs {
                    for (name, pixels) in job.layers {
                        if let img = pixels.scaled(width: fileSize.width, height: fileSize.height), let png = ImageDecoding.pngData(img) {
                            writes.append(.init(filename: name, data: png))
                        }
                    }
                    if let flat = job.flat {
                        if let img = flat.scaled(width: fileSize.width, height: fileSize.height), let jpg = ImageDecoding.jpegData(img, quality: 0.86) {
                            writes.append(.init(filename: job.posterframe, data: jpg))
                        }
                        if let img = flat.scaled(width: thumbSize.width, height: thumbSize.height), let png = ImageDecoding.pngData(img) {
                            writes.append(.init(filename: job.thumbnail, data: png))
                        }
                    }
                }
                // Boards never drawn on still need the files desktop checks for on open.
                writes += BoardRenderer.missingDesktopFiles(file: snapshot, store: store,
                                                            pending: Set(writes.map(\.filename)))
                return writes
            }.value
            try await store.save(snapshot, images: writes)
            lastSaveError = nil
        } catch {
            lastSaveError = error.localizedDescription
            metadataDirty = true
            for (canvas, keys) in cleaned { canvas.markDirtyAgain(keys) }
        }
    }
}

extension PixelBuffer {
    init(empty size: (width: Int, height: Int)) {
        self.init(width: size.width, height: size.height, bytes: Data(count: size.width * size.height * 4))
    }
}

enum ImageScaling {
    nonisolated static func fit(_ image: CGImage, maxPixel: Int) -> CGImage? {
        let s = min(1, Double(maxPixel) / Double(max(image.width, image.height)))
        if s >= 1 { return image }
        let w = max(1, Int(Double(image.width) * s)), h = max(1, Int(Double(image.height) * s))
        guard let ctx = BoardRenderer.makeContext(width: w, height: h) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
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

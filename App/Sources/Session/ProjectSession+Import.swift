import SwiftUI
import UniformTypeIdentifiers
import StoryboardKit
import BrushEngine

/// Bringing pictures and boards in: image import onto the reference layer (like desktop's
/// File ▸ Import Images), replacing a board's reference image, and copy/paste of boards.
extension ProjectSession {
    static let boardsPasteboardType = "com.storyboarder.boards+json"

    // MARK: Images

    /// Adds one new board per image after the current board, each picture fitted onto its
    /// reference layer.
    func importImages(_ images: [CGImage]) async {
        guard !images.isEmpty else { return }
        let size = engine?.fileSize ?? Geometry.canvasSize(aspectRatio: aspectRatio)
        var uids = Set(file.boards.map(\.uid))
        var boards: [Board] = []
        let insertAt = min(currentIndex + 1, file.boards.count)
        for (offset, image) in images.enumerated() {
            let uid = UID.make(avoiding: uids)
            uids.insert(uid)
            var board = Board.make(index: insertAt + offset, uid: uid)
            let ref = board.ensureLayer(.reference)
            let png = await Task.detached(priority: .userInitiated) {
                ImageScaling.contain(image, width: size.width, height: size.height).flatMap(ImageDecoding.pngData)
            }.value
            guard let png, (try? await store.writeImage(png, as: ref.url)) != nil else { continue }
            boards.append(board)
        }
        guard !boards.isEmpty else { return }
        await writePreviews(for: boards)
        withAnimation(Theme.morph) {
            recordBoards {
                file.boards.insert(contentsOf: boards, at: insertAt)
                currentIndex = insertAt
            }
        }
    }

    /// Replaces the current board's reference layer with `image` (undoable).
    func replaceReference(with image: CGImage) async {
        guard let engine else { return }
        let size = engine.workingSize
        let pixels = await Task.detached(priority: .userInitiated) {
            ImageScaling.contain(image, width: size.width, height: size.height)
                .flatMap { PixelBuffer(image: $0, width: size.width, height: size.height) }
        }.value
        guard let pixels else { return }
        hiddenLayers.remove(.reference)
        engine.replace(.reference, with: pixels)
    }

    /// Writes posterframe and thumbnail for boards whose layer files were written directly,
    /// so desktop Storyboarder and the library show them without reopening.
    private func writePreviews(for boards: [Board]) async {
        let store = store, ratio = aspectRatio
        let thumb = Geometry.thumbnailSize(aspectRatio: ratio)
        for board in boards {
            let writes = await Task.detached(priority: .utility) { () -> [(String, Data)] in
                guard let flat = BoardRenderer.flatten(board: board, store: store, aspectRatio: ratio) else { return [] }
                var out: [(String, Data)] = []
                if let jpg = ImageDecoding.jpegData(flat, quality: 0.86) { out.append((Filenames.posterframe(boardURL: board.url), jpg)) }
                if let small = ImageScaling.fit(flat, maxPixel: max(thumb.width, thumb.height)),
                   let png = ImageDecoding.pngData(small) { out.append((Filenames.thumbnail(boardURL: board.url), png)) }
                return out
            }.value
            for (name, data) in writes { try? await store.writeImage(data, as: name) }
        }
    }

    // MARK: Copy / paste boards

    private struct Clip: Codable {
        var boards: [Data]            // each board's raw JSON
        var images: [String: Data]    // layer filename → PNG
    }

    /// Puts the current board on the pasteboard: as boards for Storyboarder and as a flat image
    /// for other apps.
    func copyCurrentBoard() async {
        guard let board = currentBoard else { return }
        await save()
        var images: [String: Data] = [:]
        for (_, ref) in board.layers {
            if let data = store.data(of: ref.url) { images[ref.url] = data }
        }
        let clip = Clip(boards: [JSON.serialize(.object(board.raw))], images: images)
        var item: [String: Any] = [:]
        if let data = try? JSONEncoder().encode(clip) { item[Self.boardsPasteboardType] = data }
        if let flat = engine?.flatten(uid: board.uid),
           let image = flat.makeImage(), let png = ImageDecoding.pngData(image) {
            item[UTType.png.identifier] = png
        }
        UIPasteboard.general.items = [item]
    }

    var canPaste: Bool {
        UIPasteboard.general.contains(pasteboardTypes: [Self.boardsPasteboardType]) || UIPasteboard.general.hasImages
    }

    /// Pastes boards copied from Storyboarder after the current board; a plain image becomes a
    /// new board with that image on its reference layer.
    func paste() async {
        let pb = UIPasteboard.general
        if let data = pb.data(forPasteboardType: Self.boardsPasteboardType),
           let clip = try? JSONDecoder().decode(Clip.self, from: data) {
            await paste(clip)
        } else if let images = pb.images, !images.isEmpty {
            await importImages(images.compactMap(\.cgImage))
        }
    }

    private func paste(_ clip: Clip) async {
        var uids = Set(file.boards.map(\.uid))
        let insertAt = min(currentIndex + 1, file.boards.count)
        var boards: [Board] = []
        for (offset, json) in clip.boards.enumerated() {
            guard case .object(let raw)? = try? JSON.parse(json) else { continue }
            let source = Board(raw: raw)
            let uid = UID.make(avoiding: uids)
            uids.insert(uid)
            var copy = Board(raw: source.raw)
            copy.uid = uid
            copy.url = "board-\(insertAt + offset + 1)-\(uid).png"
            copy.raw["audio"] = nil
            copy.raw["link"] = nil
            copy.lastEdited = (Date.now.timeIntervalSince1970 * 1000).rounded()
            var layers = JSONObject()
            for (key, ref) in source.layers.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                var newRef = ref
                newRef.url = Filenames.layer(boardURL: copy.url, key)
                newRef.raw["thumbnail"] = nil
                if let png = clip.images[ref.url] { try? await store.writeImage(png, as: newRef.url) }
                layers[key.rawValue] = .object(newRef.raw)
            }
            copy.raw["layers"] = .object(layers)
            boards.append(copy)
        }
        guard !boards.isEmpty else { return }
        await writePreviews(for: boards)
        withAnimation(Theme.morph) {
            recordBoards {
                file.boards.insert(contentsOf: boards, at: insertAt)
                currentIndex = insertAt
            }
        }
    }
}

extension ImageScaling {
    /// Draws `image` aspect-fitted and centred on a transparent `width × height` canvas.
    nonisolated static func contain(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let ctx = BoardRenderer.makeContext(width: width, height: height) else { return nil }
        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        let s = min(Double(width) / Double(image.width), Double(height) / Double(image.height))
        let w = Double(image.width) * s, h = Double(image.height) * s
        ctx.draw(image, in: CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h))
        return ctx.makeImage()
    }
}

extension ImageScaling {
    /// Draws `image` aspect-filled and centred on a `width × height` canvas (edges cropped).
    nonisolated static func cover(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let ctx = BoardRenderer.makeContext(width: width, height: height) else { return nil }
        ctx.interpolationQuality = .high
        let s = max(Double(width) / Double(image.width), Double(height) / Double(image.height))
        let w = Double(image.width) * s, h = Double(image.height) * s
        ctx.draw(image, in: CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h))
        return ctx.makeImage()
    }
}

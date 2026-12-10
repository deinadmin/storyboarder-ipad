import SwiftUI
import StoryboardKit
import BrushEngine

/// Saving Shot Generator renders into boards, the way the desktop does: the scene goes to
/// `board.sg`, the render to the `shot-generator` layer (with a JPEG layer thumbnail), the top
/// view to `-camera-plot.png`, and the reference layer is forced to full opacity.
extension ProjectSession {
    static let shotGeneratorVersion = "3.0.0"

    /// Opens the Shot Generator on the current board (its saved scene, or a fresh stage).
    func openShotGenerator() {
        guard shotGeneratorBoard == nil, let uid = currentBoard?.uid else { return }
        if selecting { setSelecting(false) }
        shotGeneratorBoard = uid
    }

    /// Writes a shot into the board with `uid` (undoable: the board metadata and the layer pixels).
    @discardableResult
    func saveShot(data: JSONObject, image: CGImage, plot: CGImage?, toBoard uid: String) async -> Bool {
        guard let index = index(of: uid) else { return false }
        if index != currentIndex { select(index) }
        // The canvas engine edits the current board once its pixels are loaded.
        for _ in 0 ..< 60 where !canvasReady { try? await Task.sleep(for: .milliseconds(50)) }
        guard let engine, canvasReady else { return false }

        recordBoards {
            file.boards[index].setShotGenerator(data: data, version: Self.shotGeneratorVersion)
            if file.boards[index].layer(.reference) != nil { file.boards[index].setReferenceOpacity(1) }
        }
        if file.boards[index].layer(.reference) != nil { engine.setReferenceOpacity(1) }
        hiddenLayers.remove(.shotGenerator)

        let size = engine.workingSize
        let pixels = await Task.detached(priority: .userInitiated) {
            ImageScaling.cover(image, width: size.width, height: size.height)
                .flatMap { PixelBuffer(image: $0, width: size.width, height: size.height) }
        }.value
        guard let pixels else { return false }
        engine.replace(.shotGenerator, with: pixels)

        // Side files the desktop reads: camera plot and the layer thumbnail.
        let board = file.boards[index]
        let ratio = aspectRatio
        let files = await Task.detached(priority: .utility) { () -> [(String, Data)] in
            var out: [(String, Data)] = []
            if let plot, let png = ImageDecoding.pngData(plot) { out.append((Filenames.cameraPlot(boardURL: board.url), png)) }
            let w = 640, h = Int((640.0 / ratio).rounded(.up))
            if let small = ImageScaling.cover(image, width: w, height: h), let jpg = ImageDecoding.jpegData(small, quality: 0.92) {
                out.append((Filenames.layerThumbnail(boardURL: board.url, .shotGenerator), jpg))
            }
            return out
        }.value
        for (name, data) in files { try? await store.writeImage(data, as: name) }
        await save()
        return true
    }

    /// Adds a board after the current one and saves the shot into it (desktop "Insert Shot").
    @discardableResult
    func insertShot(data: JSONObject, image: CGImage, plot: CGImage?) async -> String? {
        newBoard()
        guard let uid = currentBoard?.uid else { return nil }
        return await saveShot(data: data, image: image, plot: plot, toBoard: uid) ? uid : nil
    }
}

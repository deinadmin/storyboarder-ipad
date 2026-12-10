import Foundation
import CoreGraphics

/// CPU flattening of a board's saved layer PNGs (for previews, posterframes and exports
/// of boards that aren't loaded on the GPU).
public enum BoardRenderer {
    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    public static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Flattens a board onto white. `maxPixel` limits the longest side of the result.
    public static func flatten(board: Board, store: ProjectStore, aspectRatio: Double,
                               maxPixel: Int? = nil, includeNotes: Bool = true,
                               includeReference: Bool = true, background: Bool = true) -> CGImage? {
        let (cw, ch) = Geometry.canvasSize(aspectRatio: aspectRatio)
        let scale = maxPixel.map { min(1, Double($0) / Double(max(cw, ch))) } ?? 1
        let w = max(1, Int((Double(cw) * scale).rounded())), h = max(1, Int((Double(ch) * scale).rounded()))
        guard let ctx = makeContext(width: w, height: h) else { return nil }
        if background {
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        ctx.interpolationQuality = .high
        let layers = board.layers
        for key in LayerKey.allCases {
            if key == .notes && !includeNotes { continue }
            if key == .reference && !includeReference { continue }
            guard let ref = layers[key], let image = ImageDecoding.image(at: store.imageURL(ref.url)) else { continue }
            let opacity = key == .reference ? (ref.opacity ?? LayerKey.defaultReferenceOpacity) : 1
            ctx.setAlpha(opacity)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return ctx.makeImage()
    }

    /// Best available preview: posterframe → thumbnail (if small enough) → flattened layers.
    public static func preview(board: Board, store: ProjectStore, aspectRatio: Double, maxPixel: Int) -> CGImage? {
        let poster = Filenames.posterframe(boardURL: board.url)
        if store.exists(poster), let img = store.image(poster, maxPixel: maxPixel) { return img }
        let thumb = Filenames.thumbnail(boardURL: board.url)
        if maxPixel <= 240, store.exists(thumb), let img = store.image(thumb) { return img }
        return flatten(board: board, store: store, aspectRatio: aspectRatio, maxPixel: maxPixel)
    }

    /// Average color of an image, as sRGB components 0…1.
    public static func averageColor(of image: CGImage) -> (r: Double, g: Double, b: Double) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let ok = pixel.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard ok else { return (0.5, 0.5, 0.5) }
        return (Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
    }
}

extension BoardRenderer {
    /// Files desktop Storyboarder expects for every board and reports as missing when it opens
    /// a scene (`verifyScene`): each layer PNG the board lists, `-thumbnail.png` and
    /// `-posterframe.jpg`. Desktop writes the last two as soon as it creates a board; boards made
    /// here that were never drawn on don't have them yet. Returns what to write so that none is
    /// missing: blank layers, and a thumbnail and posterframe flattened from the saved layers
    /// (plain white for an empty board). `pending` names files about to be written anyway.
    public static func missingDesktopFiles(file: ProjectFile, store: ProjectStore, pending: Set<String> = []) -> [ProjectStore.ImageWrite] {
        let canvas = Geometry.canvasSize(aspectRatio: file.aspectRatio)
        let thumb = Geometry.thumbnailSize(aspectRatio: file.aspectRatio)
        var writes: [ProjectStore.ImageWrite] = []
        var blankLayer: Data?
        for board in file.boards {
            let missing = { (name: String) in !pending.contains(name) && !store.exists(name) }
            for ref in board.layers.values where missing(ref.url) {
                if blankLayer == nil, let ctx = makeContext(width: canvas.width, height: canvas.height), let img = ctx.makeImage() {
                    blankLayer = ImageDecoding.pngData(img)
                }
                if let blankLayer { writes.append(.init(filename: ref.url, data: blankLayer)) }
            }
            let poster = Filenames.posterframe(boardURL: board.url)
            let thumbnail = Filenames.thumbnail(boardURL: board.url)
            let needPoster = missing(poster), needThumb = missing(thumbnail)
            guard needPoster || needThumb,
                  let flat = flatten(board: board, store: store, aspectRatio: file.aspectRatio) else { continue }
            if needPoster, let jpg = ImageDecoding.jpegData(flat, quality: 0.86) {
                writes.append(.init(filename: poster, data: jpg))
            }
            if needThumb, let small = scaled(flat, width: thumb.width, height: thumb.height), let png = ImageDecoding.pngData(small) {
                writes.append(.init(filename: thumbnail, data: png))
            }
        }
        return writes
    }

    private static func scaled(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let ctx = makeContext(width: width, height: height) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}

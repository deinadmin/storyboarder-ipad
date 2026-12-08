import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

public enum ProjectError: Error, LocalizedError, Sendable {
    case noSceneFile(URL)
    case multiSceneScript(URL)
    case unreadable(URL, String)

    public var errorDescription: String? {
        switch self {
        case .noSceneFile(let url): "No .storyboarder file found in “\(url.lastPathComponent)”."
        case .multiSceneScript(let url): "“\(url.lastPathComponent)” is a script-based project. Script projects aren’t supported on iPad yet."
        case .unreadable(let url, let why): "Couldn’t read “\(url.lastPathComponent)”: \(why)"
        }
    }
}

/// Owns all disk IO for one project folder (`<folder>/<name>.storyboarder` + `images/`).
public actor ProjectStore {
    public nonisolated let folderURL: URL
    public nonisolated let sceneURL: URL
    public nonisolated var imagesURL: URL { folderURL.appending(path: "images", directoryHint: .isDirectory) }
    public nonisolated var name: String { sceneURL.deletingPathExtension().lastPathComponent }

    public init(folderURL: URL, sceneURL: URL) {
        self.folderURL = folderURL
        self.sceneURL = sceneURL
    }

    /// Resolves a folder or a `.storyboarder` file URL to a store.
    public static func locate(_ url: URL) throws -> ProjectStore {
        if url.pathExtension.lowercased() == "storyboarder" {
            return ProjectStore(folderURL: url.deletingLastPathComponent(), sceneURL: url)
        }
        guard let scene = sceneFile(inFolder: url) else {
            if containsScript(url) { throw ProjectError.multiSceneScript(url) }
            throw ProjectError.noSceneFile(url)
        }
        return ProjectStore(folderURL: url, sceneURL: scene)
    }

    public static func sceneFile(inFolder url: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        let scenes = items.filter { $0.pathExtension.lowercased() == "storyboarder" }
        // Prefer the file named like the folder, as desktop does.
        return scenes.first { $0.deletingPathExtension().lastPathComponent == url.lastPathComponent } ?? scenes.sorted { $0.lastPathComponent < $1.lastPathComponent }.first
    }

    static func containsScript(_ url: URL) -> Bool {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return items.contains { $0.hasSuffix(".fountain") || $0.hasSuffix(".fdx") }
    }

    // MARK: Loading

    public struct LoadResult: Sendable {
        public var file: ProjectFile
        /// True when migration changed the file and it should be saved.
        public var migrated: Bool
    }

    public func load() throws -> LoadResult {
        var coordError: NSError?
        var result: Result<Data, any Error> = .failure(ProjectError.unreadable(sceneURL, "coordination failed"))
        NSFileCoordinator().coordinate(readingItemAt: sceneURL, options: [], error: &coordError) { url in
            result = Result { try Data(contentsOf: url) }
        }
        if let coordError { throw coordError }
        let data = try result.get()
        var file: ProjectFile
        do {
            file = try ProjectFile.decode(data)
        } catch {
            throw ProjectError.unreadable(sceneURL, String(describing: error))
        }
        let migrated = migrateLegacyImages(&file)
        return LoadResult(file: file, migrated: migrated)
    }

    /// Pre-1.6 projects stored the drawing as `images/<board.url>` with no fill layer.
    /// Desktop moves it to `-fill.png`; we copy (never delete) and register the layer.
    func migrateLegacyImages(_ file: inout ProjectFile) -> Bool {
        var changed = false
        let fm = FileManager.default
        for i in file.boards.indices where file.boards[i].layer(.fill) == nil {
            let legacy = imageURL(file.boards[i].url)
            guard fm.fileExists(atPath: legacy.path) else { continue }
            let fillName = Filenames.layer(boardURL: file.boards[i].url, .fill)
            let fillURL = imageURL(fillName)
            if !fm.fileExists(atPath: fillURL.path) {
                try? fm.copyItem(at: legacy, to: fillURL)
            }
            file.boards[i].setLayer(.fill, LayerRef(url: fillName))
            changed = true
        }
        return changed
    }

    public nonisolated func imageURL(_ filename: String) -> URL {
        imagesURL.appending(path: filename, directoryHint: .notDirectory)
    }

    public nonisolated func exists(_ filename: String) -> Bool {
        FileManager.default.fileExists(atPath: imageURL(filename).path)
    }

    public nonisolated func data(of filename: String) -> Data? {
        try? Data(contentsOf: imageURL(filename))
    }

    /// Decodes an image downsampled so its longest side is at most `maxPixel`.
    public nonisolated func image(_ filename: String, maxPixel: Int? = nil) -> CGImage? {
        ImageDecoding.image(at: imageURL(filename), maxPixel: maxPixel)
    }

    // MARK: Saving

    public struct ImageWrite: Sendable {
        public var filename: String
        public var data: Data
        public init(filename: String, data: Data) {
            self.filename = filename
            self.data = data
        }
    }

    /// Writes images first (each atomically), then the scene JSON atomically last,
    /// so a crash never leaves JSON pointing at half-written files.
    public func save(_ file: ProjectFile, images: [ImageWrite]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: imagesURL, withIntermediateDirectories: true)
        for image in images {
            try image.data.write(to: imageURL(image.filename), options: .atomic)
        }
        let json = file.encode()
        var coordError: NSError?
        var writeError: (any Error)?
        NSFileCoordinator().coordinate(writingItemAt: sceneURL, options: .forReplacing, error: &coordError) { url in
            do { try json.write(to: url, options: .atomic) } catch { writeError = error }
        }
        if let coordError { throw coordError }
        if let writeError { throw writeError }
    }

    public func removeImage(_ filename: String) {
        try? FileManager.default.removeItem(at: imageURL(filename))
    }

    public func writeImage(_ data: Data, as filename: String) throws {
        try FileManager.default.createDirectory(at: imagesURL, withIntermediateDirectories: true)
        try data.write(to: imageURL(filename), options: .atomic)
    }

    public func copyIntoImages(from source: URL, as filename: String) throws {
        let dest = imageURL(filename)
        try FileManager.default.createDirectory(at: imagesURL, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.copyItem(at: source, to: dest)
    }

    // MARK: Creating

    /// Creates `<parent>/<name>/<name>.storyboarder` with one empty board.
    public static func create(in parent: URL, name: String, aspectRatio: Double, fps: Double = 24) throws -> ProjectStore {
        let fm = FileManager.default
        var folderName = name
        var n = 2
        while fm.fileExists(atPath: parent.appending(path: folderName).path) {
            folderName = "\(name) \(n)"; n += 1
        }
        let folder = parent.appending(path: folderName, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder.appending(path: "images"), withIntermediateDirectories: true)
        var file = ProjectFile(aspectRatio: aspectRatio, fps: fps)
        file.boards = [Board.make(index: 0)]
        Timing.renumber(&file)
        let scene = folder.appending(path: "\(folderName).storyboarder")
        try file.encode().write(to: scene, options: .atomic)
        return ProjectStore(folderURL: folder, sceneURL: scene)
    }
}

public enum ImageDecoding {
    public static func image(at url: URL, maxPixel: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return image(from: source, maxPixel: maxPixel)
    }

    public static func image(data: Data, maxPixel: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return image(from: source, maxPixel: maxPixel)
    }

    private static func image(from source: CGImageSource, maxPixel: Int?) -> CGImage? {
        if let maxPixel {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    public static func pngData(_ image: CGImage) -> Data? { encode(image, type: .png, quality: nil) }

    public static func jpegData(_ image: CGImage, quality: Double = 0.9) -> Data? { encode(image, type: .jpeg, quality: quality) }

    private static func encode(_ image: CGImage, type: UTType, quality: Double?) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [:]
        if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}

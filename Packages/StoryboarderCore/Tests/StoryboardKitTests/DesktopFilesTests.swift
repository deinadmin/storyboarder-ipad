import Foundation
import Testing
@testable import StoryboardKit

@Suite struct DesktopFilesTests {
    @Test func blankBoardsGetThumbnailAndPosterframeOnce() async throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: "sbk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let store = try ProjectStore.create(in: parent, name: "Blank", aspectRatio: 16.0 / 9.0)
        var file = try await store.load().file
        file.boards.append(Board.make(index: 1))
        var withLayer = Board.make(index: 2)
        withLayer.setLayer(.reference, LayerRef(url: Filenames.layer(boardURL: withLayer.url, .reference)))
        file.boards.append(withLayer)
        Timing.renumber(&file)

        let writes = BoardRenderer.missingDesktopFiles(file: file, store: store)
        let names = Set(writes.map(\.filename))
        for board in file.boards {
            #expect(names.contains(Filenames.thumbnail(boardURL: board.url)))
            #expect(names.contains(Filenames.posterframe(boardURL: board.url)))
        }
        // The listed-but-missing layer gets a blank PNG, as desktop's placeholder would.
        #expect(names.contains(Filenames.layer(boardURL: withLayer.url, .reference)))

        // Thumbnails are desktop-sized and the posterframe is a white canvas-sized JPEG.
        let thumb = try #require(writes.first { $0.filename == Filenames.thumbnail(boardURL: file.boards[1].url) })
        let image = try #require(ImageDecoding.image(data: thumb.data))
        let size = Geometry.thumbnailSize(aspectRatio: file.aspectRatio)
        #expect(image.width == size.width && image.height == size.height)

        for w in writes { try await store.writeImage(w.data, as: w.filename) }
        #expect(BoardRenderer.missingDesktopFiles(file: file, store: store).isEmpty)
    }
}

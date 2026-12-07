import Foundation
import Testing
@testable import StoryboardKit

private func fixture(_ path: String) -> URL {
    Bundle.module.resourceURL!.appending(path: "Fixtures/\(path)")
}

/// Copies a fixture project into a temp dir so tests can write.
private func tempCopy(_ name: String) throws -> URL {
    let dest = FileManager.default.temporaryDirectory.appending(path: "sbk-\(UUID().uuidString)/\(name)")
    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: fixture(name), to: dest)
    return dest
}

@Suite struct JSONTests {
    @Test func preservesKeyOrderAndUnknownKeys() throws {
        let src = #"{"z":1,"a":{"sg":{"deep":[1,2.5,"x"]}},"m":null,"b":true}"#
        let value = try JSON.parse(Data(src.utf8))
        guard case .object(let o) = value else { Issue.record("not object"); return }
        #expect(o.keys == ["z", "a", "m", "b"])
        let again = try JSON.parse(JSON.serialize(value))
        #expect(again == value)
    }

    @Test func formatsNumbersLikeJavaScript() {
        #expect(JSON.formatNumber(2000) == "2000")
        #expect(JSON.formatNumber(1.7777777777777777) == "1.7777777777777777")
        #expect(JSON.formatNumber(821.5682133251058) == "821.5682133251058")
        #expect(JSON.formatNumber(1499375725536) == "1499375725536")
        #expect(JSON.formatNumber(0.0001) == "0.0001")
        #expect(JSON.formatNumber(0.000001) == "0.000001")
        #expect(JSON.formatNumber(1e-7) == "1e-7")
        #expect(JSON.formatNumber(-0.5) == "-0.5")
        #expect(JSON.formatNumber(1e21) == "1e+21")
    }

    @Test func escapesStringsLikeJavaScript() throws {
        let v = JSONValue.string("a\"b\\c\nd\u{1}é/")
        let s = String(decoding: JSON.serialize(v), as: UTF8.self)
        #expect(s == #""a\"b\\c\nd\u0001é/""#)
    }

    @Test func roundTripsExampleByteForByte() throws {
        // The example fixture was written by desktop JSON.stringify(_, null, 2).
        let data = try Data(contentsOf: fixture("example/example.storyboarder"))
        let reserialized = JSON.serialize(try JSON.parse(data))
        let original = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(String(decoding: reserialized, as: UTF8.self) == original)
    }
}

@Suite struct ModelTests {
    @Test func decodesExampleAndPreservesShotGeneratorData() throws {
        let file = try ProjectFile.decode(Data(contentsOf: fixture("example/example.storyboarder")))
        #expect(file.boards.count == 4)
        let b = file.boards[0]
        #expect(b.uid == "UDRF3")
        #expect(b.layer(.shotGenerator)?.raw["thumbnail"]?.stringValue == "board-1-UDRF3-shot-generator-thumbnail.jpg")
        #expect(b.raw["sg"] != nil)
        let again = try ProjectFile.decode(file.encode())
        #expect(again.boards[0].raw["sg"] == b.raw["sg"])
        #expect(again.version == ProjectFile.currentVersion)
    }

    @Test func coercesStringNumbers() throws {
        let file = try ProjectFile.decode(Data(contentsOf: fixture("ducks/ducks.storyboarder")))
        #expect(file.defaultBoardTiming == 2001)
        #expect(file.aspectRatio == 2.39)
        if case .number = file.raw["defaultBoardTiming"] {} else { Issue.record("should be stored as number") }
        let audio = try ProjectFile.decode(Data(contentsOf: fixture("audio/audio.storyboarder")))
        #expect(abs(audio.aspectRatio - 16.0 / 9.0) < 1e-9)
    }

    @Test func unknownKeysSurvive() throws {
        var file = ProjectFile(aspectRatio: 1)
        var board = Board.make(index: 0, uid: "ABCDE")
        board.raw["futureKey"] = .object(JSONObject([("x", .number(1))]))
        file.boards = [board]
        file.raw["sceneFuture"] = .string("keep")
        let again = try ProjectFile.decode(file.encode())
        #expect(again.boards[0].raw["futureKey"] == board.raw["futureKey"])
        #expect(again.raw["sceneFuture"]?.stringValue == "keep")
    }

    @Test func emptyStringsAreNotAddedButEditsAre() {
        var b = Board.make(index: 0)
        b.dialogue = ""
        #expect(b.raw["dialogue"] == nil)
        b.dialogue = "Hello"
        #expect(b.dialogue == "Hello")
        b.dialogue = ""
        #expect(b.raw["dialogue"]?.stringValue == "")
    }
}

@Suite struct TimingTests {
    private func project(newShots: [Bool], durations: [Double?] = []) -> ProjectFile {
        var f = ProjectFile(aspectRatio: 16.0 / 9.0, defaultBoardTiming: 1000)
        f.boards = newShots.enumerated().map { i, ns in
            var b = Board.make(index: i)
            b.newShot = ns
            if i < durations.count { b.duration = durations[i] }
            return b
        }
        Timing.renumber(&f)
        return f
    }

    @Test func withoutShotsEveryBoardIsItsOwnShot() {
        let f = project(newShots: [false, false, false])
        #expect(f.boards.map(\.shot) == ["1A", "2A", "3A"])
        #expect(f.boards.map(\.number) == [1, 2, 3])
    }

    @Test func newShotsGroupBoards() {
        let f = project(newShots: [false, false, true, false, false, true])
        #expect(f.boards.map(\.shot) == ["1A", "1B", "2A", "2B", "2C", "3A"])
    }

    @Test func longShotsGetSuffixesLikeDesktop() {
        let f = project(newShots: [true] + Array(repeating: false, count: 30))
        let shots = f.boards.map(\.shot)
        #expect(shots[25] == "1Z")
        // subShot 26 → letter A, ceil(26/25) = 2
        #expect(shots[26] == "1A2")
        #expect(shots[30] == "1E2")
    }

    @Test func cumulativeTime() {
        let f = project(newShots: [false, false, false], durations: [500, nil, 250])
        #expect(f.boards.map(\.time) == [0, 500, 1500])
        #expect(f.totalDuration == 1750)
    }

    @Test func playbackDurationIncludesAudio() {
        var f = project(newShots: [false])
        f.boards[0].audio = BoardAudio(filename: "a.wav", duration: 4200)
        #expect(f.playbackDuration(of: f.boards[0]) == 4200)
    }

    @Test func sizes() {
        #expect(Geometry.canvasSize(aspectRatio: 16.0 / 9.0) == (1600, 900))
        #expect(Geometry.canvasSize(aspectRatio: 2.39) == (2151, 900))
        #expect(Geometry.canvasSize(aspectRatio: 9.0 / 16.0) == (900, 1600))
        #expect(Geometry.thumbnailSize(aspectRatio: 16.0 / 9.0) == (212, 120))
    }

    @Test func filenames() {
        #expect(Filenames.layer(boardURL: "board-1-UDRF3.png", .shotGenerator) == "board-1-UDRF3-shot-generator.png")
        #expect(Filenames.posterframe(boardURL: "board-1-UDRF3.png") == "board-1-UDRF3-posterframe.jpg")
        #expect(Filenames.thumbnail(boardURL: "board-2-42VR9.png") == "board-2-42VR9-thumbnail.png")
        #expect(Filenames.export(index: 0, basename: "ducks") == "ducks-board-00001.png")
    }

    @Test func uids() {
        let uid = UID.make()
        #expect(uid.count == 5)
        #expect(uid.allSatisfy { $0.isNumber || ($0.isUppercase && $0.isLetter) })
        #expect(UID.make(avoiding: [uid]) != uid)
    }
}

@Suite struct StoreTests {
    @Test func locatesFolderAndFile() throws {
        let store = try ProjectStore.locate(fixture("example"))
        #expect(store.name == "example")
        let viaFile = try ProjectStore.locate(fixture("example/example.storyboarder"))
        #expect(viaFile.folderURL.lastPathComponent == "example")
    }

    @Test func rejectsScriptProjects() {
        #expect(throws: ProjectError.self) { try ProjectStore.locate(fixture("multi-scene")) }
    }

    @Test func migratesLegacyImagesWithoutDeleting() async throws {
        let folder = try tempCopy("audio")
        let store = try ProjectStore.locate(folder)
        let result = try await store.load()
        #expect(result.migrated)
        let board = result.file.boards[0]
        #expect(board.layer(.fill)?.url == "board-1-1ABCD-fill.png")
        #expect(store.exists("board-1-1ABCD-fill.png"))
        #expect(store.exists("board-1-1ABCD.png"))
    }

    @Test func saveRoundTrip() async throws {
        let folder = try tempCopy("example")
        let store = try ProjectStore.locate(folder)
        var file = try await store.load().file
        file.boards[1].dialogue = "Ducks, assemble."
        try await store.save(file, images: [.init(filename: "board-2-RRO6K-tone.png", data: Data([1, 2, 3]))])
        let reloaded = try await store.load().file
        #expect(reloaded.boards[1].dialogue == "Ducks, assemble.")
        #expect(reloaded.boards[0].raw["sg"] == file.boards[0].raw["sg"])
        #expect(store.data(of: "board-2-RRO6K-tone.png") == Data([1, 2, 3]))
    }

    @Test func createsNewProject() async throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: "sbk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let store = try ProjectStore.create(in: parent, name: "Heist", aspectRatio: 2.39)
        let second = try ProjectStore.create(in: parent, name: "Heist", aspectRatio: 1)
        #expect(second.name == "Heist 2")
        let file = try await store.load().file
        #expect(file.boards.count == 1)
        #expect(file.boards[0].shot == "1A")
    }

    @Test func decodesDownsampledImages() throws {
        let store = try ProjectStore.locate(fixture("example"))
        let img = store.image("board-1-UDRF3-posterframe.jpg", maxPixel: 400)
        #expect(img != nil)
        #expect(max(img!.width, img!.height) <= 400)
    }
}

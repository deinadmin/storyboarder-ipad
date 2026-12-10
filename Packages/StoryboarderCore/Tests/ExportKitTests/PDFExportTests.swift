import Testing
import Foundation
import CoreGraphics
import PDFKit
import StoryboardKit
@testable import ExportKit

/// The StoryboardKit fixtures, read in place.
private func fixture(_ path: String) -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "../StoryboardKitTests/Fixtures/\(path)").standardizedFileURL
}

private func project(_ folder: String) throws -> PDFProject {
    let url = fixture("\(folder)/\(folder).storyboarder")
    let file = try ProjectFile.decode(Data(contentsOf: url))
    let store = ProjectStore(folderURL: url.deletingLastPathComponent(), sceneURL: url)
    return PDFProject(title: nil, scenes: [.init(title: folder, file: file, store: store)], baseName: folder)
}

private func multiScene() throws -> PDFProject {
    let scriptURL = fixture("multi-scene/multi-scene.fountain")
    let script = ScriptProject(scriptURL: scriptURL)
    let parsed = Script.parse(try String(contentsOf: scriptURL, encoding: .utf8), fallbackTitle: "multi-scene")
    var scenes: [PDFProject.Scene] = []
    for scene in parsed.scenes {
        guard let folder = script.existingFolder(for: scene), let file = ProjectStore.sceneFile(inFolder: folder) else { continue }
        scenes.append(.init(title: scene.slugline, file: try ProjectFile.decode(Data(contentsOf: file)),
                            store: ProjectStore(folderURL: folder, sceneURL: file)))
    }
    return PDFProject(title: parsed.title, scenes: scenes, baseName: "multi-scene")
}

private func text(_ data: Data) -> String {
    PDFDocument(data: data)?.string ?? ""
}

@Suite struct PDFExportTests {
    @Test func presetsMatchDesktop() {
        #expect(PDFExportConfig.presets.count == 15)
        let initial = PDFExportConfig.initial
        #expect(initial.matchingPreset?.id == "preset-bcdaf15")
        #expect(initial.gridDim == [3, 5] && initial.paperSizeKey == .a4 && initial.orientation == .landscape)
        var custom = initial
        custom.boardTextSize = 9
        #expect(custom.matchingPreset == nil)
        // Paper size and the watermark don't make a layout "customized".
        custom = initial
        custom.paperSizeKey = .letter
        custom.hideWatermark = true
        #expect(custom.matchingPreset?.id == "preset-bcdaf15")
        var heyOh = initial
        heyOh.apply(PDFExportConfig.presets[9])
        #expect(heyOh.orientation == .portrait && heyOh.direction == .row && heyOh.boardBorderStyle == .full)
        #expect(heyOh.pageSize == CGSize(width: 595.28, height: 841.89))
    }

    @Test func decodesDesktopPrefsMemento() throws {
        let json = #"{"paperSizeKey":"letter","orientation":"portrait","gridDim":[2,4],"direction":"column","enableDialogue":true,"enableAction":false,"enableNotes":true,"enableShotNumber":true,"boardTimeDisplay":"sceneTime","boardTextSize":12,"boardBorderStyle":"full","header":{"stats":{"boards":true,"shots":false,"sceneDuration":true,"aspectRatio":false,"dateExported":true}}}"#
        let c = try JSONDecoder().decode(PDFExportConfig.self, from: Data(json.utf8))
        #expect(c.paperSizeKey == .letter && c.gridDim == [2, 4] && c.boardTimeDisplay == .sceneTime)
        #expect(c.header.stats.shots == false && c.hideWatermark == false)
        #expect(c.pageSize == CGSize(width: 612, height: 792))
    }

    @Test func formatsLikeDesktop() {
        #expect(PDFExporter.formatMsecs(0) == "0:00")
        #expect(PDFExporter.formatMsecs(1499) == "0:01")
        #expect(PDFExporter.formatMsecs(1500) == "0:02")
        #expect(PDFExporter.formatMsecs(61_000) == "1:01")
        #expect(PDFExporter.formatMsecs(3_725_000) == "1:02:05")
        #expect(PDFExporter.humanizeAspectRatio(16.0 / 9.0) == "16:9")
        #expect(PDFExporter.humanizeAspectRatio(2.39) == "2.39:1")
        #expect(PDFExporter.humanizeAspectRatio(1.5) == "1.500")
        var comps = DateComponents(year: 2026, month: 12, day: 10, hour: 14, minute: 5, second: 9)
        comps.timeZone = .current
        let date = Calendar(identifier: .gregorian).date(from: comps)!
        #expect(PDFExporter.formatDate(date) == "10 Dec 2026")
        let p = PDFProject(title: nil, scenes: [], baseName: "Heist")
        #expect(PDFExporter.exportFilename(p, date: date) == "Heist 2026-12-10 02.05.09.pdf")
    }

    @Test func paginatesPerSceneLikeDesktop() throws {
        let multi = try multiScene()
        #expect(multi.scenes.count == 3)
        var config = PDFExportConfig.initial
        config.gridDim = [1, 1]
        let boards = multi.scenes.map(\.file.boards.count).reduce(0, +)
        #expect(PDFExporter.pageCount(multi, config: config) == boards)
        config.gridDim = [10, 10]
        #expect(PDFExporter.pageCount(multi, config: config) == 3)   // pages never mix scenes
        let data = PDFExporter.generate(multi, config: config)
        #expect(PDFDocument(data: data)?.pageCount == 3)
        let preview = PDFExporter.generate(multi, config: config, pages: 1...1)
        #expect(PDFDocument(data: preview)?.pageCount == 1)
        #expect(text(preview).contains("2 / 3"))
    }

    @Test func headerAndWatermark() throws {
        let example = try project("example")
        var config = PDFExportConfig.initial
        let shown = text(PDFExporter.generate(example, config: config))
        #expect(shown.contains("example"))
        #expect(shown.contains("Boards"))
        #expect(shown.contains("DRAFT"))
        #expect(shown.contains("Storyboarder by"))
        config.hideWatermark = true
        config.header.stats.boards = false
        let hidden = text(PDFExporter.generate(example, config: config))
        #expect(!hidden.contains("Storyboarder by"))
        #expect(!hidden.contains("Boards "))
        #expect(hidden.contains("DRAFT"))
    }

    /// Renders every preset's first page of each fixture to PNGs in $PDF_PREVIEW_DIR, for
    /// looking at side by side with desktop's output.
    @Test func rendersPreviews() throws {
        guard let dir = ProcessInfo.processInfo.environment["PDF_PREVIEW_DIR"] else { return }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var texty = try project("example")
        for i in texty.scenes[0].file.boards.indices {
            texty.scenes[0].file.boards[i].dialogue = "MAYA\nWe have ninety seconds, then the whole floor lights up like Christmas."
            texty.scenes[0].file.boards[i].action = "She cracks the dial while Jonas watches the corridor."
            texty.scenes[0].file.boards[i].notes = "Slow push in. Handheld."
            if i == 2 { texty.scenes[0].file.boards[i].newShot = true }
        }
        for (name, p) in [("example", try project("example")), ("multi", try multiScene()), ("text", texty)] {
            for preset in PDFExportConfig.presets {
                var config = PDFExportConfig.initial
                config.apply(preset)
                let data = PDFExporter.generate(p, config: config, pages: 0...0)
                try data.write(to: out.appending(path: "\(name)-\(preset.title).pdf"))
                guard let page = PDFDocument(data: data)?.page(at: 0) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                let image = page.thumbnail(of: CGSize(width: bounds.width * 2, height: bounds.height * 2), for: .mediaBox)
                if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: out.appending(path: "\(name)-\(preset.title).png"))
                }
            }
        }
    }
}

import Foundation
import CoreGraphics
import Testing
import StoryboardKit
@testable import BrushEngine

@MainActor
@Suite struct BrushEngineTests {
    private func stroke(_ engine: CanvasEngine, from a: SIMD2<Float>, to b: SIMD2<Float>, steps: Int = 40) {
        engine.beginStroke(InputSample(location: a, pressure: 0.8, time: 0))
        let samples = (1...steps).map { i -> InputSample in
            let t = Float(i) / Float(steps)
            return InputSample(location: a + (b - a) * t, pressure: 0.8, time: Double(i) / 120)
        }
        engine.continueStroke(samples, predicted: [])
        engine.endStroke()
        engine.finishGPUWork()
    }

    private func coverage(_ pixels: PixelBuffer) -> Int {
        pixels.bytes.withUnsafeBytes { raw in
            var n = 0
            let p = raw.bindMemory(to: UInt8.self)
            var i = 3
            while i < p.count { if p[i] > 8 { n += 1 }; i += 4 }
            return n
        }
    }

    @Test func stampsReachMask() throws {
        let engine = try #require(CanvasEngine(aspectRatio: 1))
        engine.show(uid: "TEST0", referenceOpacity: 0.75)
        engine.tool = .pen
        engine.settings = Tool.pen.defaults
        engine.settings.size = 10
        engine.beginStroke(InputSample(location: [100, 100], pressure: 0.8, time: 0))
        engine.continueStroke((1...40).map { i in
            InputSample(location: [100 + Float(i) * 30, 100 + Float(i) * 30], pressure: 0.8, time: Double(i) / 120)
        }, predicted: [])
        #expect(engine.debugMaskCoverage() > 1000)
    }

    @Test func presetsLoad() throws {
        let presets = BrushPreset.loadAll()
        #expect(presets.count == 7)
        #expect(presets["pen"]?.scale == 0.8) // "sizecale" typo tolerated
    }

    @Test func strokePaintsTargetLayer() throws {
        let engine = try #require(CanvasEngine(aspectRatio: 16.0 / 9.0))
        engine.show(uid: "TEST1", referenceOpacity: 0.75)
        engine.tool = .notePen
        engine.settings = Tool.notePen.defaults
        var committed: PixelEdit?
        engine.strokeCommitted = { edit, _ in committed = edit }
        stroke(engine, from: [200, 200], to: [1800, 900])
        let edit = try #require(committed)
        #expect(edit.layers == [.notes])
        let canvas = try #require(engine.current)
        #expect(canvas.dirtyLayers == [.notes])
        let pixels = try #require(canvas.readback(.notes))
        #expect(coverage(pixels) > 1000)
    }

    @Test func undoRestoresPixels() throws {
        let engine = try #require(CanvasEngine(aspectRatio: 1))
        engine.show(uid: "TEST2", referenceOpacity: 0.75)
        engine.tool = .pen
        engine.settings = Tool.pen.defaults
        engine.settings.size = 10
        var edits: [PixelEdit] = []
        engine.strokeCommitted = { edit, _ in edits.append(edit) }
        stroke(engine, from: [100, 100], to: [1500, 1500])
        let after = try #require(engine.current?.readback(.ink))
        #expect(coverage(after) > 1000)
        engine.apply(edits[0], undo: true)
        engine.finishGPUWork()
        #expect(coverage(try #require(engine.current?.readback(.ink))) == 0)
        engine.apply(edits[0], undo: false)
        engine.finishGPUWork()
        #expect(engine.current?.readback(.ink)?.bytes == after.bytes)
    }

    @Test func eraserClearsAcrossLayers() throws {
        let engine = try #require(CanvasEngine(aspectRatio: 1))
        engine.show(uid: "TEST3", referenceOpacity: 0.75)
        for tool in [Tool.pen, .brush] {
            engine.tool = tool
            engine.settings = tool.defaults
            engine.settings.size = 20
            stroke(engine, from: [100, 900], to: [1700, 900])
        }
        engine.tool = .eraser
        engine.settings = Tool.eraser.defaults
        engine.settings.size = 120
        stroke(engine, from: [80, 900], to: [1720, 900], steps: 80)
        let ink = try #require(engine.current?.readback(.ink))
        let fill = try #require(engine.current?.readback(.fill))
        #expect(coverage(ink) < 50)
        #expect(coverage(fill) < 50)
    }

    private func alpha(_ pixels: PixelBuffer, x: Int, y: Int) -> UInt8 {
        pixels.bytes[(y * pixels.width + x) * 4 + 3]
    }

    @Test func fillAndEraseSelection() throws {
        let engine = try #require(CanvasEngine(aspectRatio: 1))
        engine.show(uid: "SEL1", referenceOpacity: 0.75)
        engine.tool = .brush
        engine.settings = Tool.brush.defaults
        var edits = 0
        engine.strokeCommitted = { _, _ in edits += 1 }
        #expect(engine.select(polygon: [CGPoint(x: 100, y: 100), CGPoint(x: 500, y: 100), CGPoint(x: 500, y: 400), CGPoint(x: 100, y: 400)]))
        engine.fillSelection()
        engine.finishGPUWork()
        let fill = try #require(engine.current?.readback(.fill))
        #expect(alpha(fill, x: 300, y: 250) > 150)
        #expect(alpha(fill, x: 700, y: 250) == 0)
        #expect(alpha(fill, x: 300, y: 600) == 0) // rows aren't flipped
        engine.eraseSelection()
        engine.finishGPUWork()
        #expect(alpha(try #require(engine.current?.readback(.fill)), x: 300, y: 250) == 0)
        #expect(edits == 2)
    }

    @Test func moveSelectionIsOneUndoStep() throws {
        let engine = try #require(CanvasEngine(aspectRatio: 1))
        engine.show(uid: "SEL2", referenceOpacity: 0.75)
        engine.tool = .brush
        engine.settings = Tool.brush.defaults
        var edits: [PixelEdit] = []
        engine.strokeCommitted = { e, _ in edits.append(e) }
        engine.select(polygon: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 300)])
        engine.fillSelection()
        engine.liftSelection()
        engine.floatingTransform = CGAffineTransform(translationX: 1000, y: 0)
        engine.commitFloating()
        engine.finishGPUWork()
        var fill = try #require(engine.current?.readback(.fill))
        #expect(alpha(fill, x: 200, y: 200) == 0)
        #expect(alpha(fill, x: 1200, y: 200) > 150)
        #expect(edits.count == 2)
        // The selection followed the pixels.
        #expect(engine.selectionContains(CGPoint(x: 1200, y: 200)))
        engine.apply(edits[1], undo: true)
        engine.finishGPUWork()
        fill = try #require(engine.current?.readback(.fill))
        #expect(alpha(fill, x: 200, y: 200) > 150)
        #expect(alpha(fill, x: 1200, y: 200) == 0)
    }

    @Test func flipBoardMirrorsPixels() throws {
        let engine = try #require(CanvasEngine(aspectRatio: 1))
        engine.show(uid: "FLIP", referenceOpacity: 0.75)
        engine.tool = .brush
        engine.settings = Tool.brush.defaults
        engine.select(polygon: [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 0), CGPoint(x: 200, y: 200), CGPoint(x: 0, y: 200)])
        engine.fillSelection()
        engine.deselect()
        engine.flip(horizontal: true)
        engine.finishGPUWork()
        let fill = try #require(engine.current?.readback(.fill))
        #expect(alpha(fill, x: 100, y: 100) == 0)
        #expect(alpha(fill, x: fill.width - 100, y: 100) > 150)
        engine.clear(layers: [.fill])
        engine.finishGPUWork()
        #expect(try #require(engine.current?.readback(.fill)).isEmpty)
    }
}

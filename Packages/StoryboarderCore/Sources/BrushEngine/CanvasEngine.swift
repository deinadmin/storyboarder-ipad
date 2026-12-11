import Foundation
import Metal
import simd
import CoreGraphics
import StoryboardKit

/// Drawing state for one open project: the boards resident on the GPU, the active stroke,
/// and the compositor that draws the current board into a view.
public final class CanvasEngine {
    /// Working resolution relative to the file's resolution (900 px long side).
    public static let workingScale = 2

    public let fileSize: (width: Int, height: Int)
    public let workingSize: (width: Int, height: Int)

    public var tool: Tool = .pencil
    public var settings: ToolSettings = Tool.pencil.defaults
    public var hiddenLayers: Set<LayerKey> = []
    public var onionSkin: (previous: CGImage?, next: CGImage?) = (nil, nil) {
        didSet { onionTextures = (texture(from: onionSkin.previous), texture(from: onionSkin.next)); requestDisplay() }
    }
    public var onionEnabled = false { didSet { requestDisplay() } }
    /// False while the current board's pixels are still loading, so strokes can't land on a
    /// half-loaded canvas.
    public var acceptsInput = true {
        didSet { if !acceptsInput { cancelStroke() } }
    }

    /// The lasso selection, in working canvas px (before any floating transform).
    public internal(set) var selection: Selection?
    var floating: FloatingSelection?

    /// Called whenever the view should redraw.
    public var displayRequest: (() -> Void)?
    /// Called after a stroke is committed: the undoable edit and the stroke length in file pixels.
    public var strokeCommitted: ((PixelEdit, Double) -> Void)?

    public private(set) var current: BoardCanvas?
    var resident: [String: BoardCanvas] = [:]
    private var residentOrder: [String] = []
    private let maxResident = 6

    let gpu: GPU
    private let mask: any MTLTexture
    var debugMask: any MTLTexture { mask }
    private let prediction: any MTLTexture
    private var stroke: StrokeBuilder?
    var strokeTool: Tool = .pencil
    private var strokeSettings: ToolSettings = Tool.pencil.defaults
    private var predictionBounds = BoundingBox()
    private var pendingStamps: [Stamp] = []
    private var pendingPrediction: [Stamp] = []
    private var onionTextures: (previous: (any MTLTexture)?, next: (any MTLTexture)?) = (nil, nil)
    var lastCommandBuffer: (any MTLCommandBuffer)?

    public init?(aspectRatio: Double) {
        guard let gpu = GPU.shared else { return nil }
        self.gpu = gpu
        fileSize = Geometry.canvasSize(aspectRatio: aspectRatio)
        workingSize = (fileSize.width * Self.workingScale, fileSize.height * Self.workingScale)
        guard let m = gpu.makeMaskTexture(width: workingSize.width, height: workingSize.height),
              let p = gpu.makeMaskTexture(width: workingSize.width, height: workingSize.height) else { return nil }
        mask = m
        prediction = p
        clearMasks(full: true)
    }

    public var isStroking: Bool { stroke != nil }

    func requestDisplay() { displayRequest?() }

    // MARK: Boards

    /// Makes a board current, creating an empty resident canvas if it isn't loaded.
    /// Returns true if the board was already resident (no pixels need loading).
    @discardableResult
    public func show(uid: String, referenceOpacity: Double) -> Bool {
        cancelStroke()
        if current?.uid != uid { deselect() }
        let wasResident = resident[uid] != nil
        let canvas = resident[uid] ?? BoardCanvas(uid: uid, width: workingSize.width, height: workingSize.height, referenceOpacity: referenceOpacity)
        resident[uid] = canvas
        residentOrder.removeAll { $0 == uid }
        residentOrder.append(uid)
        current = canvas
        evictIfNeeded()
        requestDisplay()
        return wasResident
    }

    /// Makes a board resident with its pixels already decoded, without showing it, so switching to
    /// it is instant. Pixels go in before the canvas is visible: a board is never resident half-loaded.
    public func warm(uid: String, referenceOpacity: Double, layers: [(LayerKey, PixelBuffer)]) {
        guard resident[uid] == nil else { return }
        let canvas = BoardCanvas(uid: uid, width: workingSize.width, height: workingSize.height, referenceOpacity: referenceOpacity)
        for (key, pixels) in layers { canvas.upload(key, pixels) }
        resident[uid] = canvas
        residentOrder.append(uid)
        evictIfNeeded()
    }

    public func canvas(for uid: String) -> BoardCanvas? { resident[uid] }

    public func isResident(_ uid: String) -> Bool { resident[uid] != nil }

    /// Boards with unsaved pixels.
    public var dirtyCanvases: [BoardCanvas] { resident.values.filter { !$0.dirtyLayers.isEmpty } }

    /// Drops a board from GPU memory (e.g. after it was deleted).
    public func forget(uid: String) {
        resident[uid] = nil
        residentOrder.removeAll { $0 == uid }
        if current?.uid == uid { current = nil }
    }

    private func evictIfNeeded() {
        var i = 0
        while resident.count > maxResident, i < residentOrder.count {
            let uid = residentOrder[i]
            if let c = resident[uid], c !== current, c.dirtyLayers.isEmpty {
                resident[uid] = nil
                residentOrder.remove(at: i)
            } else {
                i += 1
            }
        }
    }

    /// Waits for submitted GPU work, so readbacks see the latest pixels.
    public func finishGPUWork() {
        lastCommandBuffer?.waitUntilCompleted()
    }

    // MARK: Strokes

    public func beginStroke(_ sample: InputSample) {
        guard acceptsInput, current != nil, let preset = gpu.presets[tool.rawValue] else { return }
        if let target = tool.targetLayer, hiddenLayers.contains(target) { return }
        clearMasks(full: false)
        strokeTool = tool
        strokeSettings = settings
        stroke = StrokeBuilder(preset: preset, toolSize: settings.size, workingScale: Double(Self.workingScale))
        pendingStamps += stroke!.add(sample)
        flushStamps()
    }

    public func continueStroke(_ samples: [InputSample], predicted: [InputSample]) {
        guard stroke != nil else { return }
        for s in samples { pendingStamps += stroke!.add(s) }
        pendingPrediction = stroke!.predict(predicted)
        flushStamps()
    }

    public func endStroke() {
        guard var builder = stroke, let canvas = current else { stroke = nil; return }
        pendingStamps += builder.finish()
        pendingPrediction = []
        flushStamps()
        stroke = nil
        guard let rect = builder.bounds.clamped(width: workingSize.width, height: workingSize.height),
              let cb = gpu.queue.makeCommandBuffer() else { clearMasks(full: false); requestDisplay(); return }

        let targets: [LayerKey]
        if let target = strokeTool.targetLayer {
            targets = [target]
        } else {
            targets = LayerKey.drawable.filter { !hiddenLayers.contains($0) && canvas.hasTexture($0) }
        }
        var patches: [PixelEdit.Patch] = []
        for key in targets {
            let created = !canvas.hasTexture(key)
            guard let layer = canvas.ensureTexture(key, commandBuffer: cb),
                  let before = gpu.makeSnapshotTexture(width: rect.w, height: rect.h),
                  let after = gpu.makeSnapshotTexture(width: rect.w, height: rect.h) else { continue }
            copy(from: layer, at: rect, to: before, cb: cb)
            commit(into: layer, rect: rect, cb: cb)
            copy(from: layer, at: rect, to: after, cb: cb)
            patches.append(.init(layer: key, x: rect.x, y: rect.y, w: rect.w, h: rect.h, before: before, after: after, created: created))
        }
        cb.commit()
        lastCommandBuffer = cb
        clearMasks(full: false)
        guard !patches.isEmpty else { requestDisplay(); return }
        canvas.markDirty(targets)
        requestDisplay()
        let edit = PixelEdit(boardUID: canvas.uid, patches: patches)
        strokeCommitted?(edit, Double(builder.length) / Double(Self.workingScale))
    }

    public func cancelStroke() {
        guard stroke != nil else { return }
        stroke = nil
        pendingStamps = []
        pendingPrediction = []
        clearMasks(full: false)
        requestDisplay()
    }

    private func flushStamps() {
        guard let cb = gpu.queue.makeCommandBuffer() else { return }
        if !pendingStamps.isEmpty {
            encodeStamps(pendingStamps, into: mask, load: .load, cb: cb)
            pendingStamps = []
        }
        // Prediction is rebuilt every frame.
        encodeStamps(pendingPrediction, into: prediction, load: .clear, cb: cb)
        cb.commit()
        lastCommandBuffer = cb
        requestDisplay()
    }

    private func encodeStamps(_ stamps: [Stamp], into target: any MTLTexture, load: MTLLoadAction, cb: any MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = load
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { enc.endEncoding() }
        guard !stamps.isEmpty, let preset = gpu.presets[strokeTool.rawValue],
              let tip = gpu.tip(preset.brushImage), let grain = gpu.grain(preset.grainImage) else { return }
        enc.setRenderPipelineState(gpu.stamp)
        var targetSize = SIMD2<Float>(Float(target.width), Float(target.height))
        enc.setVertexBytes(&targetSize, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        var grainParams = SIMD4<Float>(Float(preset.grainAmount), 380, 0, 0)
        enc.setFragmentBytes(&grainParams, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.setFragmentTexture(tip, index: 0)
        enc.setFragmentTexture(grain, index: 1)
        // setVertexBytes is limited to 4 KB; batch through a buffer.
        let stride = MemoryLayout<Stamp>.stride
        stamps.withUnsafeBytes { raw in
            guard let buffer = gpu.device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) else { return }
            enc.setVertexBuffer(buffer, offset: 0, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: raw.count / stride)
        }
    }

    private func commit(into layer: any MTLTexture, rect: (x: Int, y: Int, w: Int, h: Int), cb: any MTLCommandBuffer) {
        applyMask(mask, style: strokeStyle, into: layer, rect: rect, cb: cb)
    }

    /// Paints (or, with `style.erase`, erases) `style.color` through a coverage mask.
    func applyMask(_ coverage: any MTLTexture, style: StrokeStyle, into layer: any MTLTexture,
                   rect: (x: Int, y: Int, w: Int, h: Int), cb: any MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = layer
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(style.erase > 0.5 ? gpu.commitErase : gpu.commitPaint)
        enc.setScissorRect(MTLScissorRect(x: rect.x, y: rect.y, width: rect.w, height: rect.h))
        var size = SIMD2<Float>(Float(layer.width), Float(layer.height))
        enc.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        var style = style
        enc.setFragmentBytes(&style, length: MemoryLayout<StrokeStyle>.stride, index: 0)
        enc.setFragmentTexture(coverage, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
    }

    func copy(from layer: any MTLTexture, at r: (x: Int, y: Int, w: Int, h: Int), to snapshot: any MTLTexture, cb: any MTLCommandBuffer) {
        guard let blit = cb.makeBlitCommandEncoder() else { return }
        blit.copy(from: layer, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: r.x, y: r.y, z: 0),
                  sourceSize: MTLSize(width: r.w, height: r.h, depth: 1),
                  to: snapshot, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
    }

    private func clearMasks(full: Bool) {
        guard let cb = gpu.queue.makeCommandBuffer() else { return }
        for t in [mask, prediction] {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = t
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            cb.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        }
        cb.commit()
        lastCommandBuffer = cb
    }

    var strokeStyle: StrokeStyle {
        StrokeStyle(color: SIMD4(strokeSettings.color.simd, Float(strokeSettings.opacity)), erase: strokeTool == .eraser ? 1 : 0)
    }

    // MARK: Undo

    /// Applies an edit's before (undo) or after (redo) pixels. The edit's board must be current.
    public func apply(_ edit: PixelEdit, undo: Bool) {
        cancelFloating()
        guard let canvas = resident[edit.boardUID], let cb = gpu.queue.makeCommandBuffer() else { return }
        cancelStroke()
        for patch in edit.patches {
            guard let layer = canvas.ensureTexture(patch.layer, commandBuffer: cb), let blit = cb.makeBlitCommandEncoder() else { continue }
            let src = undo ? patch.before : patch.after
            blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: patch.w, height: patch.h, depth: 1),
                      to: layer, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: patch.x, y: patch.y, z: 0))
            blit.endEncoding()
        }
        cb.commit()
        lastCommandBuffer = cb
        canvas.markDirty(edit.layers)
        requestDisplay()
    }

    // MARK: Flattening

    /// Composites a resident board into premultiplied pixels at working size.
    /// With `background`, the result is flattened onto white.
    public func flatten(uid: String, includeNotes: Bool = true, includeReference: Bool = true, background: Bool = true) -> PixelBuffer? {
        guard let canvas = resident[uid],
              let target = gpu.makeLayerTexture(width: workingSize.width, height: workingSize.height),
              let cb = gpu.queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = background ? MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1) : MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        enc.setRenderPipelineState(gpu.flatten)
        var size = SIMD2<Float>(Float(target.width), Float(target.height))
        enc.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        for key in LayerKey.allCases {
            if key == .notes && !includeNotes { continue }
            if key == .reference && !includeReference { continue }
            guard let t = canvas.texture(key) else { continue }
            var opacity: Float = key == .reference ? Float(canvas.referenceOpacity) : 1
            enc.setFragmentTexture(t, index: 0)
            enc.setFragmentBytes(&opacity, length: MemoryLayout<Float>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()
        cb.commit()
        guard let data = gpu.readback(target) else { return nil }
        return PixelBuffer(width: target.width, height: target.height, bytes: data)
    }

    // MARK: Compositing

    /// How dark the sheet's drop shadow is. The workspace matches it on the flying board, so
    /// the shadow fades in with the flight instead of popping in when the canvas takes over.
    public static let sheetShadow: Float = 0.07
    /// How far the sheet's shadow spreads, in screen points.
    public static let sheetShadowBlur: Float = 34

    /// Draws the current board. `canvasToClip` maps working canvas px to clip space.
    func encodeDisplay(_ enc: any MTLRenderCommandEncoder, canvasToClip: simd_float3x3, pixelsPerCanvasPixel: Float) {
        var uniforms = CanvasUniforms(canvasToClip: canvasToClip,
                                      canvasSize: SIMD2(Float(workingSize.width), Float(workingSize.height)))
        func quad(outset: Float = 0) {
            var o = outset
            enc.setVertexBytes(&uniforms, length: MemoryLayout<CanvasUniforms>.stride, index: 0)
            enc.setVertexBytes(&o, length: MemoryLayout<Float>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        // Sheet shadow, then the paper.
        let blur = Self.sheetShadowBlur / max(pixelsPerCanvasPixel, 0.05)
        enc.setRenderPipelineState(gpu.shadow)
        var shadowParams = SIMD2<Float>(blur, Self.sheetShadow)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<CanvasUniforms>.stride, index: 0)
        enc.setFragmentBytes(&shadowParams, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        quad(outset: blur * 2)

        enc.setRenderPipelineState(gpu.paper)
        var white = SIMD4<Float>(1, 1, 1, 1)
        enc.setFragmentBytes(&white, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        quad()

        guard let canvas = current else { return }
        let stroking = stroke != nil
        let erasing = stroking && strokeTool == .eraser
        var style = strokeStyle

        for key in LayerKey.allCases {
            if key == .notes, onionEnabled { drawOnion(enc, quad: quad) }
            guard !hiddenLayers.contains(key) else { continue }
            var opacity: Float = key == .reference ? Float(canvas.referenceOpacity) : 1
            let isTarget = stroking && (strokeTool.targetLayer == key || (erasing && canvas.hasTexture(key)))
            if isTarget {
                enc.setRenderPipelineState(gpu.activeLayer)
                enc.setFragmentTexture(canvas.texture(key) ?? gpu.empty, index: 0)
                enc.setFragmentTexture(mask, index: 1)
                enc.setFragmentTexture(prediction, index: 2)
                enc.setFragmentBytes(&opacity, length: MemoryLayout<Float>.stride, index: 0)
                enc.setFragmentBytes(&style, length: MemoryLayout<StrokeStyle>.stride, index: 1)
                quad()
            } else if let t = canvas.texture(key) {
                enc.setRenderPipelineState(gpu.layer)
                enc.setFragmentTexture(t, index: 0)
                enc.setFragmentBytes(&opacity, length: MemoryLayout<Float>.stride, index: 0)
                quad()
            }
            if let floating, let lifted = floating.textures[key] {
                // The lifted pixels ride on top of their layer with the selection's transform.
                var moved = uniforms
                moved.canvasToClip = canvasToClip * Self.matrix(floating.transform)
                var zero: Float = 0
                enc.setRenderPipelineState(gpu.layer)
                enc.setVertexBytes(&moved, length: MemoryLayout<CanvasUniforms>.stride, index: 0)
                enc.setVertexBytes(&zero, length: MemoryLayout<Float>.stride, index: 1)
                enc.setFragmentTexture(lifted, index: 0)
                enc.setFragmentBytes(&opacity, length: MemoryLayout<Float>.stride, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
    }

    private func drawOnion(_ enc: any MTLRenderCommandEncoder, quad: (Float) -> Void) {
        let tints: [((any MTLTexture)?, SIMD4<Float>)] = [
            (onionTextures.previous, SIMD4(0.2, 0.42, 1.0, 0.32)),
            (onionTextures.next, SIMD4(1.0, 0.25, 0.25, 0.32)),
        ]
        for (texture, tint) in tints {
            guard let texture else { continue }
            var t = tint
            enc.setRenderPipelineState(gpu.onion)
            enc.setFragmentTexture(texture, index: 0)
            enc.setFragmentBytes(&t, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            quad(0)
        }
    }

    private func texture(from image: CGImage?) -> (any MTLTexture)? {
        guard let image, let pixels = PixelBuffer(image: image, width: image.width, height: image.height),
              let t = gpu.makeLayerTexture(width: image.width, height: image.height),
              let cb = gpu.queue.makeCommandBuffer() else { return nil }
        gpu.upload(pixels.bytes, width: image.width, height: image.height, into: t, commandBuffer: cb)
        cb.commit()
        return t
    }
}

nonisolated struct CanvasUniforms {
    var canvasToClip: simd_float3x3
    var canvasSize: SIMD2<Float>
    var pad: SIMD2<Float> = .zero
}

nonisolated struct StrokeStyle {
    var color: SIMD4<Float>
    var erase: Float
    var pad: SIMD3<Float> = .zero
}

#if DEBUG
extension CanvasEngine {
    /// Test hook: number of mask texels with coverage, after waiting for the GPU.
    func debugMaskCoverage() -> Int {
        finishGPUWork()
        let w = workingSize.width, h = workingSize.height
        guard let buffer = gpu.device.makeBuffer(length: w * h * 2, options: .storageModeShared),
              let cb = gpu.queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return -1 }
        blit.copy(from: debugMask, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: w * 2, destinationBytesPerImage: w * h * 2)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let p = buffer.contents().bindMemory(to: Float16.self, capacity: w * h)
        var n = 0
        for i in 0..<(w * h) where p[i] > 0.03 { n += 1 }
        return n
    }
}
#endif

extension CanvasEngine {
    /// Pressure for a mouse or trackpad, which has none: one fixed value, so every stroke is the
    /// width the brush preview shows. Full pressure: the tool's size is the line's width.
    public static let pointerPressure: Float = 1

    /// The mark one stamp of `tool` at `size` leaves, in working canvas pixels (width across,
    /// height down, before any tilt): the stroke builder's own size for that pressure, times the
    /// share of the stamp its tip visibly covers. What the brush preview outlines.
    public func brushFootprint(tool: Tool, size: Double, pressure: Float = CanvasEngine.pointerPressure) -> CGSize? {
        guard let preset = gpu.presets[tool.rawValue] else { return nil }
        let base = Float(size * preset.scale * Double(Self.workingScale))
        let d = StrokeBuilder.stampSize(preset: preset, baseSize: base, pressure: pressure, tilt: 0)
        let e = gpu.tipExtent(preset.brushImage)
        return CGSize(width: CGFloat(d * e.x), height: CGFloat(d * e.y))
    }
}

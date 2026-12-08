import Foundation
import Metal
import simd
import CoreGraphics
import StoryboardKit

/// A lasso selection: the outline in working canvas px and its rasterized coverage.
public struct Selection {
    public let polygon: [CGPoint]
    public let bounds: CGRect
    let mask: any MTLTexture
}

/// Pixels lifted out of their layers by a selection, moved around until committed.
final class FloatingSelection {
    var textures: [LayerKey: any MTLTexture]
    /// Full-layer copies from before the lift, for undo and cancel.
    var before: [LayerKey: any MTLTexture]
    var created: Set<LayerKey>
    var transform: CGAffineTransform = .identity

    init(textures: [LayerKey: any MTLTexture], before: [LayerKey: any MTLTexture], created: Set<LayerKey>) {
        self.textures = textures
        self.before = before
        self.created = created
    }
}

typealias PixelRect = (x: Int, y: Int, w: Int, h: Int)

/// Board-level pixel edits: selection fill/erase/move, flip and clear. Each produces one
/// undoable `PixelEdit` through `strokeCommitted`.
extension CanvasEngine {
    // MARK: Geometry helpers

    /// An affine transform as a 3×3 matrix acting on column vectors (x, y, 1).
    static func matrix(_ t: CGAffineTransform) -> simd_float3x3 {
        simd_float3x3(columns: (
            SIMD3(Float(t.a), Float(t.b), 0),
            SIMD3(Float(t.c), Float(t.d), 0),
            SIMD3(Float(t.tx), Float(t.ty), 1)
        ))
    }

    /// Maps target pixels to clip space (y down, as in the view and in textures).
    static func pixelsToClip(width: Int, height: Int) -> simd_float3x3 {
        simd_float3x3(columns: (
            SIMD3(2 / Float(width), 0, 0),
            SIMD3(0, -2 / Float(height), 0),
            SIMD3(-1, 1, 1)
        ))
    }

    var fullRect: PixelRect { (0, 0, workingSize.width, workingSize.height) }

    func pixelRect(_ r: CGRect, pad: CGFloat = 2) -> PixelRect? {
        let b = r.insetBy(dx: -pad, dy: -pad).intersection(CGRect(x: 0, y: 0, width: workingSize.width, height: workingSize.height))
        guard !b.isNull, b.width >= 1, b.height >= 1 else { return nil }
        let x0 = Int(b.minX.rounded(.down)), y0 = Int(b.minY.rounded(.down))
        let x1 = Int(b.maxX.rounded(.up)), y1 = Int(b.maxY.rounded(.up))
        return (x0, y0, x1 - x0, y1 - y0)
    }

    /// Visible layers that have pixels: what selection, flip and clear operate on.
    var contentLayers: [LayerKey] {
        guard let canvas = current else { return [] }
        return LayerKey.drawable.filter { !hiddenLayers.contains($0) && canvas.hasTexture($0) }
    }

    // MARK: Generic edit

    /// Snapshots `rect` of each layer before and after `body`, then reports one undoable edit.
    @discardableResult
    func performEdit(layers: [LayerKey], rect: PixelRect,
                     _ body: (_ key: LayerKey, _ layer: any MTLTexture, _ cb: any MTLCommandBuffer) -> Void) -> Bool {
        guard let canvas = current, !layers.isEmpty, let cb = gpu.queue.makeCommandBuffer() else { return false }
        var patches: [PixelEdit.Patch] = []
        for key in layers {
            let created = !canvas.hasTexture(key)
            guard let layer = canvas.ensureTexture(key, commandBuffer: cb),
                  let before = gpu.makeSnapshotTexture(width: rect.w, height: rect.h),
                  let after = gpu.makeSnapshotTexture(width: rect.w, height: rect.h) else { continue }
            copy(from: layer, at: rect, to: before, cb: cb)
            body(key, layer, cb)
            copy(from: layer, at: rect, to: after, cb: cb)
            patches.append(.init(layer: key, x: rect.x, y: rect.y, w: rect.w, h: rect.h, before: before, after: after, created: created))
        }
        cb.commit()
        lastCommandBuffer = cb
        guard !patches.isEmpty else { return false }
        canvas.markDirty(layers)
        requestDisplay()
        strokeCommitted?(PixelEdit(boardUID: canvas.uid, patches: patches), 0)
        return true
    }

    /// Draws `source` (canvas-sized) into `target` through `transform` (canvas px → canvas px).
    func drawTransformed(_ source: any MTLTexture, into target: any MTLTexture, transform: CGAffineTransform,
                         clear: Bool, cb: any MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = clear ? .clear : .load
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        var uniforms = CanvasUniforms(canvasToClip: Self.pixelsToClip(width: target.width, height: target.height) * Self.matrix(transform),
                                      canvasSize: SIMD2(Float(workingSize.width), Float(workingSize.height)))
        var outset: Float = 0
        var opacity: Float = 1
        enc.setRenderPipelineState(gpu.transformCopy)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<CanvasUniforms>.stride, index: 0)
        enc.setVertexBytes(&outset, length: MemoryLayout<Float>.stride, index: 1)
        enc.setFragmentTexture(source, index: 0)
        enc.setFragmentBytes(&opacity, length: MemoryLayout<Float>.stride, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
    }

    private func fullCopy(of layer: any MTLTexture, cb: any MTLCommandBuffer) -> (any MTLTexture)? {
        guard let copy = gpu.makeLayerTexture(width: layer.width, height: layer.height) else { return nil }
        self.copy(from: layer, at: fullRect, to: copy, cb: cb)
        return copy
    }

    // MARK: Selection

    public var isFloating: Bool { floating != nil }

    /// The floating selection's transform (canvas px → canvas px). Identity when nothing is lifted.
    public var floatingTransform: CGAffineTransform {
        get { floating?.transform ?? .identity }
        set {
            guard let floating else { return }
            floating.transform = newValue
            requestDisplay()
        }
    }

    /// Selects the inside of a closed outline (working canvas px). Returns false if it's too small.
    @discardableResult
    public func select(polygon: [CGPoint]) -> Bool {
        settleFloating()
        guard polygon.count >= 3 else { selection = nil; requestDisplay(); return false }
        let path = CGMutablePath()
        path.addLines(between: polygon)
        path.closeSubpath()
        let bounds = path.boundingBoxOfPath
        guard bounds.width * bounds.height > 64 else { selection = nil; requestDisplay(); return false }
        let w = workingSize.width, h = workingSize.height
        var bytes = Data(count: w * h)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            // Flip so rows match texture rows (y down).
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.addPath(path)
            ctx.fillPath()
            return true
        }
        guard ok, let mask = gpu.makeCoverageTexture(bytes, width: w, height: h) else { return false }
        selection = Selection(polygon: polygon, bounds: bounds, mask: mask)
        requestDisplay()
        return true
    }

    /// Commits any floating pixels and drops the selection.
    public func deselect() {
        settleFloating()
        selection = nil
        requestDisplay()
    }

    /// True if `point` (canvas px) is inside the selection as currently placed.
    public func selectionContains(_ point: CGPoint) -> Bool {
        guard let selection else { return false }
        let local = point.applying(floatingTransform.inverted())
        let path = CGMutablePath()
        path.addLines(between: selection.polygon)
        path.closeSubpath()
        return path.contains(local)
    }

    /// Fills the selection with the current tool's color on its layer (the eraser fills the fill layer).
    public func fillSelection() {
        settleFloating()
        guard let selection, let rect = pixelRect(selection.bounds) else { return }
        let key = tool.targetLayer ?? .fill
        guard !hiddenLayers.contains(key) else { return }
        let style = StrokeStyle(color: SIMD4(settings.color.simd, Float(tool == .eraser ? 1 : settings.opacity)), erase: 0)
        performEdit(layers: [key], rect: rect) { _, layer, cb in
            applyMask(selection.mask, style: style, into: layer, rect: rect, cb: cb)
        }
    }

    /// Erases the selection from every visible layer.
    public func eraseSelection() {
        if floating != nil {
            // Erasing lifted pixels: drop them, keeping the hole they left.
            settleFloating(discardLifted: true)
            return
        }
        guard let selection, let rect = pixelRect(selection.bounds) else { return }
        let style = StrokeStyle(color: SIMD4(0, 0, 0, 1), erase: 1)
        performEdit(layers: contentLayers, rect: rect) { _, layer, cb in
            applyMask(selection.mask, style: style, into: layer, rect: rect, cb: cb)
        }
    }

    /// Lifts the selected pixels of every visible layer so they can be moved, scaled and rotated.
    public func liftSelection() {
        guard floating == nil, let selection, let canvas = current, let rect = pixelRect(selection.bounds),
              let cb = gpu.queue.makeCommandBuffer() else { return }
        cancelStroke()
        var lifted: [LayerKey: any MTLTexture] = [:]
        var before: [LayerKey: any MTLTexture] = [:]
        var size = SIMD2<Float>(Float(workingSize.width), Float(workingSize.height))
        let erase = StrokeStyle(color: SIMD4(0, 0, 0, 1), erase: 1)
        for key in contentLayers {
            guard let layer = canvas.texture(key), let copy = fullCopy(of: layer, cb: cb),
                  let target = gpu.makeLayerTexture(width: layer.width, height: layer.height) else { continue }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { continue }
            enc.setRenderPipelineState(gpu.lift)
            enc.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            enc.setFragmentTexture(copy, index: 0)
            enc.setFragmentTexture(selection.mask, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
            applyMask(selection.mask, style: erase, into: layer, rect: rect, cb: cb)
            lifted[key] = target
            before[key] = copy
        }
        cb.commit()
        lastCommandBuffer = cb
        floating = FloatingSelection(textures: lifted, before: before, created: [])
        requestDisplay()
    }

    /// Drops the lifted pixels back into their layers as one undoable edit.
    public func commitFloating() { settleFloating() }

    func settleFloating(discardLifted: Bool = false) {
        guard let floating, let canvas = current, let selection else { self.floating = nil; return }
        self.floating = nil
        let t = floating.transform
        let moved = selection.bounds.applying(t)
        guard let rect = pixelRect(selection.bounds.union(moved)), let cb = gpu.queue.makeCommandBuffer() else { return }
        var patches: [PixelEdit.Patch] = []
        for (key, lifted) in floating.textures {
            guard let layer = canvas.texture(key), let original = floating.before[key],
                  let before = gpu.makeSnapshotTexture(width: rect.w, height: rect.h),
                  let after = gpu.makeSnapshotTexture(width: rect.w, height: rect.h) else { continue }
            if !discardLifted { drawTransformed(lifted, into: layer, transform: t, clear: false, cb: cb) }
            copy(from: original, at: rect, to: before, cb: cb)
            copy(from: layer, at: rect, to: after, cb: cb)
            patches.append(.init(layer: key, x: rect.x, y: rect.y, w: rect.w, h: rect.h, before: before, after: after, created: false))
        }
        cb.commit()
        lastCommandBuffer = cb
        // The selection follows the pixels.
        if !t.isIdentity, !discardLifted {
            _ = select(polygon: selection.polygon.map { $0.applying(t) })
        }
        guard !patches.isEmpty else { requestDisplay(); return }
        canvas.markDirty(patches.map(\.layer))
        requestDisplay()
        strokeCommitted?(PixelEdit(boardUID: canvas.uid, patches: patches), 0)
    }

    /// Puts lifted pixels back where they came from, with no undo step.
    public func cancelFloating() {
        guard let floating, let canvas = current, let cb = gpu.queue.makeCommandBuffer() else { self.floating = nil; return }
        self.floating = nil
        for (key, original) in floating.before {
            guard let layer = canvas.texture(key) else { continue }
            copy(from: original, at: fullRect, to: layer, cb: cb)
        }
        cb.commit()
        lastCommandBuffer = cb
        requestDisplay()
    }

    // MARK: Whole-board edits

    /// Mirrors the floating selection, or else every visible layer of the board.
    public func flip(horizontal: Bool) {
        if let floating, let selection {
            let c = CGPoint(x: selection.bounds.midX, y: selection.bounds.midY)
            let mirror = CGAffineTransform(translationX: c.x, y: c.y)
                .scaledBy(x: horizontal ? -1 : 1, y: horizontal ? 1 : -1)
                .translatedBy(x: -c.x, y: -c.y)
            floating.transform = mirror.concatenating(floating.transform)
            requestDisplay()
            return
        }
        deselect()
        let w = CGFloat(workingSize.width), h = CGFloat(workingSize.height)
        let mirror = horizontal
            ? CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
            : CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        performEdit(layers: contentLayers, rect: fullRect) { _, layer, cb in
            guard let copy = fullCopy(of: layer, cb: cb) else { return }
            drawTransformed(copy, into: layer, transform: mirror, clear: true, cb: cb)
        }
    }

    /// Clears the given layers of the current board.
    public func clear(layers: [LayerKey]) {
        deselect()
        guard let canvas = current else { return }
        let present = layers.filter { canvas.hasTexture($0) }
        performEdit(layers: present, rect: fullRect) { _, layer, cb in
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = layer
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            cb.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        }
    }

    /// Sets the reference layer's display opacity for the current board.
    public func setReferenceOpacity(_ value: Double) {
        current?.referenceOpacity = value
        requestDisplay()
    }
}

extension CanvasEngine {
    /// Replaces a layer of the current board with `pixels` (working size), as one undoable edit.
    @discardableResult
    public func replace(_ key: LayerKey, with pixels: PixelBuffer) -> Bool {
        guard pixels.width == workingSize.width, pixels.height == workingSize.height else { return false }
        deselect()
        let gpu = gpu
        return performEdit(layers: [key], rect: fullRect) { _, layer, cb in
            gpu.upload(pixels.bytes, width: pixels.width, height: pixels.height, into: layer, commandBuffer: cb)
        }
    }
}

import Foundation
import Metal
import StoryboardKit

/// One board's raster layers on the GPU, at working resolution (2× the file resolution).
/// Layer textures are created lazily, so empty layers cost nothing.
public final class BoardCanvas {
    public let uid: String
    public let width: Int
    public let height: Int
    public var referenceOpacity: Double
    public private(set) var dirtyLayers: Set<LayerKey> = []
    /// Bumped on every pixel change.
    public private(set) var revision = 0

    private(set) var textures: [LayerKey: any MTLTexture] = [:]

    init(uid: String, width: Int, height: Int, referenceOpacity: Double) {
        self.uid = uid
        self.width = width
        self.height = height
        self.referenceOpacity = referenceOpacity
    }

    public func hasTexture(_ key: LayerKey) -> Bool { textures[key] != nil }
    public var presentLayers: Set<LayerKey> { Set(textures.keys) }

    func texture(_ key: LayerKey) -> (any MTLTexture)? { textures[key] }

    /// Returns the layer's texture, creating a cleared one if needed.
    func ensureTexture(_ key: LayerKey, commandBuffer: any MTLCommandBuffer) -> (any MTLTexture)? {
        if let t = textures[key] { return t }
        guard let gpu = GPU.shared, let t = gpu.makeLayerTexture(width: width, height: height) else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = t
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        commandBuffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        textures[key] = t
        return t
    }

    /// Uploads decoded pixels (already scaled to working size).
    public func upload(_ key: LayerKey, _ pixels: PixelBuffer) {
        guard pixels.width == width, pixels.height == height,
              let gpu = GPU.shared else { return }
        let t = textures[key] ?? gpu.makeLayerTexture(width: width, height: height)
        guard let t, let cb = gpu.queue.makeCommandBuffer() else { return }
        gpu.upload(pixels.bytes, width: width, height: height, into: t, commandBuffer: cb)
        cb.commit()
        textures[key] = t
    }

    /// Reads a layer back (call after GPU work has completed).
    public func readback(_ key: LayerKey) -> PixelBuffer? {
        guard let t = textures[key], let data = GPU.shared?.readback(t) else { return nil }
        return PixelBuffer(width: width, height: height, bytes: data)
    }

    func markDirty(_ keys: some Sequence<LayerKey>) {
        dirtyLayers.formUnion(keys)
        revision += 1
    }

    public func markClean(_ keys: Set<LayerKey>) {
        dirtyLayers.subtract(keys)
    }

    /// Restores dirty flags after a failed save.
    public func markDirtyAgain(_ keys: Set<LayerKey>) {
        dirtyLayers.formUnion(keys)
    }

    public func clearAll() {
        textures.removeAll()
        dirtyLayers = []
    }
}

/// A reversible pixel change on one board: before/after copies of the touched region per layer.
public final class PixelEdit {
    public let boardUID: String
    struct Patch {
        var layer: LayerKey
        var x: Int, y: Int, w: Int, h: Int
        var before: any MTLTexture
        var after: any MTLTexture
        /// The layer texture didn't exist before this edit.
        var created: Bool
    }
    var patches: [Patch]
    public var layers: Set<LayerKey> { Set(patches.map(\.layer)) }
    /// Approximate GPU memory held, for budgeting the undo stack.
    public var byteCost: Int { patches.reduce(0) { $0 + $1.w * $1.h * 8 } }

    init(boardUID: String, patches: [Patch]) {
        self.boardUID = boardUID
        self.patches = patches
    }
}

import Foundation
import Metal
import CoreGraphics
import ImageIO

public enum BrushEngineError: Error {
    case noMetal
    case pipeline(String)
}

/// Shared Metal state: device, queue, pipelines and brush textures.
final class GPU {
    static let shared: GPU? = try? GPU()

    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let library: any MTLLibrary

    let shadow: any MTLRenderPipelineState
    let paper: any MTLRenderPipelineState
    let layer: any MTLRenderPipelineState
    let activeLayer: any MTLRenderPipelineState
    let onion: any MTLRenderPipelineState
    let stamp: any MTLRenderPipelineState
    let commitPaint: any MTLRenderPipelineState
    let commitErase: any MTLRenderPipelineState
    let flatten: any MTLRenderPipelineState
    /// Selection lift (layer × selection mask) and transformed copies into a layer.
    let lift: any MTLRenderPipelineState
    let transformCopy: any MTLRenderPipelineState

    static let displayFormat: MTLPixelFormat = .bgra8Unorm
    static let layerFormat: MTLPixelFormat = .rgba8Unorm
    static let maskFormat: MTLPixelFormat = .r16Float

    private var tipTextures: [String: any MTLTexture] = [:]
    private var grainTextures: [String: any MTLTexture] = [:]
    private var tipExtents: [String: SIMD2<Float>] = [:]
    let presets: [String: BrushPreset]

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw BrushEngineError.noMetal }
        self.device = device
        self.queue = queue
        let lib = try device.makeDefaultLibrary(bundle: .module)
        library = lib

        func pipeline(_ v: String, _ f: String, format: MTLPixelFormat, blend: (MTLBlendFactor, MTLBlendFactor)?) throws -> any MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: v)
            d.fragmentFunction = lib.makeFunction(name: f)
            let ca = d.colorAttachments[0]!
            ca.pixelFormat = format
            if let (src, dst) = blend {
                ca.isBlendingEnabled = true
                ca.sourceRGBBlendFactor = src
                ca.sourceAlphaBlendFactor = src
                ca.destinationRGBBlendFactor = dst
                ca.destinationAlphaBlendFactor = dst
            }
            do { return try device.makeRenderPipelineState(descriptor: d) }
            catch { throw BrushEngineError.pipeline("\(f): \(error)") }
        }

        let over: (MTLBlendFactor, MTLBlendFactor) = (.one, .oneMinusSourceAlpha)
        shadow = try pipeline("canvasQuadVertex", "shadowFragment", format: Self.displayFormat, blend: over)
        paper = try pipeline("canvasQuadVertex", "paperFragment", format: Self.displayFormat, blend: over)
        layer = try pipeline("canvasQuadVertex", "layerFragment", format: Self.displayFormat, blend: over)
        activeLayer = try pipeline("canvasQuadVertex", "activeLayerFragment", format: Self.displayFormat, blend: over)
        onion = try pipeline("canvasQuadVertex", "onionFragment", format: Self.displayFormat, blend: over)
        stamp = try pipeline("stampVertex", "stampFragment", format: Self.maskFormat, blend: (.one, .oneMinusSourceColor))
        commitPaint = try pipeline("fullscreenVertex", "commitFragment", format: Self.layerFormat, blend: over)
        commitErase = try pipeline("fullscreenVertex", "commitFragment", format: Self.layerFormat, blend: (.zero, .oneMinusSourceAlpha))
        flatten = try pipeline("fullscreenVertex", "copyFragment", format: Self.layerFormat, blend: over)
        lift = try pipeline("fullscreenVertex", "maskedCopyFragment", format: Self.layerFormat, blend: nil)
        transformCopy = try pipeline("canvasQuadVertex", "copyFragment", format: Self.layerFormat, blend: over)

        presets = BrushPreset.loadAll()
    }

    // MARK: Brush textures

    /// Decodes a desktop brush PNG into a single-channel, mipmapped texture
    /// (luminance × alpha, so white-on-black tips and alpha-shaped tips both work).
    /// MTKTextureLoader can't decode several of these files, so CoreGraphics does it.
    private func loadBrushTexture(_ name: String) -> (any MTLTexture)? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Brushes"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = image.width, h = image.height
        var bytes = Data(count: w * h)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: true)
        d.usage = [.shaderRead]
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d),
              let buffer = bytes.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: w, sourceBytesPerImage: w * h,
                  sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        cb.commit()
        return texture
    }

    /// How much of a stamp a tip visibly covers, across and down (0…1 of the stamp's size):
    /// the span through its middle where it is at least a quarter strength. The tips fade out
    /// before their square's edge, so the mark is narrower than the stamp.
    func tipExtent(_ name: String) -> SIMD2<Float> {
        if let e = tipExtents[name] { return e }
        var extent = SIMD2<Float>(1, 1)
        if let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Brushes"),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            let w = image.width, h = image.height
            var bytes = [UInt8](repeating: 0, count: w * h)
            let drawn = bytes.withUnsafeMutableBytes { buf -> Bool in
                guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                ctx.setFillColor(gray: 0, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            if drawn, let peak = bytes.max(), peak > 0 {
                let cut = UInt8(Float(peak) * 0.25)
                func span(_ values: [UInt8]) -> Float {
                    guard let a = values.firstIndex(where: { $0 >= cut }), let b = values.lastIndex(where: { $0 >= cut }) else { return 1 }
                    return Float(b - a + 1) / Float(values.count)
                }
                let row = Array(bytes[(h / 2) * w ..< (h / 2 + 1) * w])
                let column = (0 ..< h).map { bytes[$0 * w + w / 2] }
                extent = SIMD2(span(row), span(column))
            }
        }
        tipExtents[name] = extent
        return extent
    }

    func tip(_ name: String) -> (any MTLTexture)? {
        if let t = tipTextures[name] { return t }
        let t = loadBrushTexture(name)
        tipTextures[name] = t
        return t
    }

    func grain(_ name: String) -> (any MTLTexture)? {
        if let t = grainTextures[name] { return t }
        let t = loadBrushTexture(name)
        grainTextures[name] = t
        return t
    }

    // MARK: Textures

    /// Layer textures are GPU-private (render targets in shared storage aren't supported in
    /// Simulator, and private lets the GPU compress them). Upload/readback go through blits.
    func makeLayerTexture(width: Int, height: Int) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.layerFormat, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// Copies premultiplied RGBA8 bytes into a private texture.
    func upload(_ bytes: Data, width: Int, height: Int, into texture: any MTLTexture, commandBuffer cb: any MTLCommandBuffer) {
        guard let buffer = bytes.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let blit = cb.makeBlitCommandEncoder() else { return }
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: width * 4, sourceBytesPerImage: width * height * 4,
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
    }

    /// Reads a private texture back to bytes (waits for the GPU).
    func readback(_ texture: any MTLTexture) -> Data? {
        let w = texture.width, h = texture.height
        guard let buffer = device.makeBuffer(length: w * h * 4, options: .storageModeShared),
              let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return Data(bytes: buffer.contents(), count: w * h * 4)
    }

    func makeMaskTexture(width: Int, height: Int) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.maskFormat, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    func makeSnapshotTexture(width: Int, height: Int) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.layerFormat, width: max(1, width), height: max(1, height), mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// An 8-bit coverage texture (e.g. a rasterized lasso).
    func makeCoverageTexture(_ bytes: Data, width: Int, height: Int) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d),
              let buffer = bytes.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: width, sourceBytesPerImage: width * height,
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: t, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        cb.commit()
        return t
    }

    /// A 1×1 transparent texture for unbound layer slots.
    lazy var empty: any MTLTexture = {
        let t = makeLayerTexture(width: 1, height: 1)!
        if let cb = queue.makeCommandBuffer() {
            upload(Data(count: 4), width: 1, height: 1, into: t, commandBuffer: cb)
            cb.commit()
        }
        return t
    }()
}

/// Premultiplied RGBA8 pixels at a given size, prepared off the main thread for upload.
public nonisolated struct PixelBuffer: Sendable {
    public var width: Int
    public var height: Int
    public var bytes: Data

    /// Draws `image` scaled to `width × height` into premultiplied RGBA8.
    public init?(image: CGImage, width: Int, height: Int) {
        var data = Data(count: width * height * 4)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        self.width = width
        self.height = height
        self.bytes = data
    }

    public init(width: Int, height: Int, bytes: Data) {
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    /// True when every pixel is fully transparent.
    public var isEmpty: Bool {
        bytes.withUnsafeBytes { raw in
            let words = raw.bindMemory(to: UInt64.self)
            for w in words where w != 0 { return false }
            return true
        }
    }

    public func makeImage() -> CGImage? {
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Scales to another size (used to downsample 2× working layers to the file's 1× size).
    public func scaled(width w: Int, height h: Int) -> CGImage? {
        guard let image = makeImage() else { return nil }
        if w == width && h == height { return image }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}

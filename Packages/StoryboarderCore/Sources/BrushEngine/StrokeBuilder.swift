import Foundation
import simd

/// One input sample from a touch, in working-canvas pixels.
public nonisolated struct InputSample: Sendable {
    public var location: SIMD2<Float>
    /// 0…1
    public var pressure: Float
    /// Radians; π/2 = pen upright.
    public var altitude: Float
    /// Radians, in canvas space.
    public var azimuth: Float
    public var time: Double

    public init(location: SIMD2<Float>, pressure: Float, altitude: Float = .pi / 2, azimuth: Float = 0, time: Double) {
        self.location = location
        self.pressure = pressure
        self.altitude = altitude
        self.azimuth = azimuth
        self.time = time
    }
}

/// GPU stamp instance (matches `Stamp` in Canvas.metal).
nonisolated struct Stamp {
    var position: SIMD2<Float>
    var size: Float
    var angle: Float
    var aspect: Float
    var alpha: Float
    var pad: SIMD2<Float> = .zero
}

/// Turns input samples into evenly spaced brush stamps: One-Euro smoothing, pressure/tilt
/// response from the desktop presets, and per-stamp flow so pressure → opacity stays visible
/// even though stamps overlap.
nonisolated struct StrokeBuilder {
    let preset: BrushPreset
    /// Tool size in working pixels.
    let baseSize: Float

    private var filter = OneEuroFilter()
    private var last: (position: SIMD2<Float>, pressure: Float, altitude: Float, azimuth: Float)?
    private var residual: Float = 0
    private(set) var length: Float = 0
    private(set) var bounds = BoundingBox()

    init(preset: BrushPreset, toolSize: Double, workingScale: Double) {
        self.preset = preset
        self.baseSize = Float(toolSize * preset.scale * workingScale)
    }

    private var lastRaw: InputSample?

    mutating func add(_ sample: InputSample) -> [Stamp] {
        lastRaw = sample
        return advance(to: filter.filter(sample.location, time: sample.time), sample)
    }

    /// Closes the smoothing lag so the stroke ends exactly where the pen lifted.
    mutating func finish() -> [Stamp] {
        guard let raw = lastRaw, let last, simd_distance(last.position, raw.location) > 0.5 else { return [] }
        return advance(to: raw.location, raw)
    }

    private mutating func advance(to position: SIMD2<Float>, _ sample: InputSample) -> [Stamp] {
        let current = (position, sample.pressure, sample.altitude, sample.azimuth)
        guard let previous = last else {
            last = current
            let s = stamp(at: position, pressure: sample.pressure, altitude: sample.altitude, azimuth: sample.azimuth)
            bounds.include(s)
            return [s]
        }
        var stamps: [Stamp] = []
        let delta = position - previous.position
        let distance = simd_length(delta)
        length += distance
        func spacing(at t: Float) -> Float {
            let pressure = previous.pressure + (sample.pressure - previous.pressure) * t
            return max(0.6, size(pressure: pressure, altitude: sample.altitude) * Float(preset.spacing))
        }
        // `residual` = distance already travelled since the last stamp.
        var lastStampOffset = -residual
        var offset = lastStampOffset + spacing(at: 0)
        while offset <= distance, distance > 0 {
            let t = offset / distance
            let p = previous.position + delta * t
            let pr = previous.pressure + (sample.pressure - previous.pressure) * t
            let alt = previous.altitude + (sample.altitude - previous.altitude) * t
            let s = stamp(at: p, pressure: pr, altitude: alt, azimuth: sample.azimuth)
            bounds.include(s)
            stamps.append(s)
            lastStampOffset = offset
            offset = lastStampOffset + spacing(at: t)
        }
        residual = distance - lastStampOffset
        last = current
        return stamps
    }

    /// Stamps for predicted samples, without changing the builder's state.
    func predict(_ samples: [InputSample]) -> [Stamp] {
        var copy = self
        return samples.flatMap { copy.add($0) }
    }

    private func tilt(_ altitude: Float) -> Float {
        // 0 when upright, 1 when flat on the glass.
        min(1, max(0, 1 - altitude / (.pi / 2)))
    }

    private func size(pressure: Float, altitude: Float) -> Float {
        let p = powf(max(0.02, pressure), Float(preset.pressureBleed))
        let pressureFactor = 1 - Float(preset.pressureSize) + Float(preset.pressureSize) * p
        let t = tilt(altitude)
        let tiltFactor = 1 + Float(preset.tiltSize) * t * t * 0.6
        return max(0.8, baseSize * pressureFactor * tiltFactor)
    }

    private func stamp(at position: SIMD2<Float>, pressure: Float, altitude: Float, azimuth: Float) -> Stamp {
        let t = tilt(altitude)
        // The eraser always erases fully; pressure only changes its size.
        let opacity = preset.name == "eraser" ? 1
            : (1 - Float(preset.pressureOpacity) + Float(preset.pressureOpacity) * pressure) * (1 - Float(preset.tiltOpacity) * t * 0.4)
        // Convert stroke opacity to per-stamp flow: n overlapping stamps reach `opacity`.
        let overlaps = max(1, Float(1 / max(preset.spacing, 0.02)) * 0.7)
        let flow = 1 - powf(max(0, 1 - min(opacity, 0.999)), 1 / overlaps)
        return Stamp(position: position, size: size(pressure: pressure, altitude: altitude),
                     angle: azimuth, aspect: 1 + t * 1.1, alpha: flow)
    }
}

nonisolated struct BoundingBox {
    var minX: Float = .infinity, minY: Float = .infinity, maxX: Float = -.infinity, maxY: Float = -.infinity

    var isEmpty: Bool { minX > maxX }

    mutating func include(_ s: Stamp) {
        let r = s.size * max(1, s.aspect) * 0.5 + 2
        minX = min(minX, s.position.x - r); maxX = max(maxX, s.position.x + r)
        minY = min(minY, s.position.y - r); maxY = max(maxY, s.position.y + r)
    }

    mutating func formUnion(_ other: BoundingBox) {
        minX = min(minX, other.minX); maxX = max(maxX, other.maxX)
        minY = min(minY, other.minY); maxY = max(maxY, other.maxY)
    }

    /// Integer pixel rect clamped to a texture.
    func clamped(width: Int, height: Int) -> (x: Int, y: Int, w: Int, h: Int)? {
        guard !isEmpty else { return nil }
        let x0 = max(0, Int(minX.rounded(.down))), y0 = max(0, Int(minY.rounded(.down)))
        let x1 = min(width, Int(maxX.rounded(.up))), y1 = min(height, Int(maxY.rounded(.up)))
        guard x1 > x0, y1 > y0 else { return nil }
        return (x0, y0, x1 - x0, y1 - y0)
    }
}

/// The 1€ filter (Casiez et al.): smooths jitter at low speed while staying responsive when fast.
nonisolated struct OneEuroFilter {
    var minCutoff: Float = 1.6
    var beta: Float = 0.012
    var derivativeCutoff: Float = 1
    private var previous: SIMD2<Float>?
    private var previousDerivative = SIMD2<Float>.zero
    private var previousTime: Double?

    mutating func filter(_ x: SIMD2<Float>, time: Double) -> SIMD2<Float> {
        guard let prev = previous, let prevTime = previousTime else {
            previous = x
            previousTime = time
            return x
        }
        let dt = Float(max(1.0 / 480, time - prevTime))
        let dx = (x - prev) / dt
        let aD = alpha(cutoff: derivativeCutoff, dt: dt)
        let derivative = previousDerivative + (dx - previousDerivative) * aD
        let cutoff = minCutoff + beta * simd_length(derivative)
        let a = alpha(cutoff: cutoff, dt: dt)
        let result = prev + (x - prev) * a
        previous = result
        previousDerivative = derivative
        previousTime = time
        return result
    }

    private func alpha(cutoff: Float, dt: Float) -> Float {
        let tau = 1 / (2 * .pi * cutoff)
        return 1 / (1 + tau / dt)
    }
}

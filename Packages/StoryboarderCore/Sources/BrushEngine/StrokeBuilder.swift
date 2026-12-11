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
    private var last: Point?
    private var residual: Float = 0
    private(set) var length: Float = 0
    private(set) var bounds = BoundingBox()

    init(preset: BrushPreset, toolSize: Double, workingScale: Double) {
        self.preset = preset
        self.baseSize = Float(toolSize * preset.scale * workingScale)
    }

    private var lastRaw: InputSample?
    /// The previous smoothed sample: the control point of the curve being drawn.
    private var control: Point?

    private struct Point {
        var position: SIMD2<Float>
        var pressure: Float
        var altitude: Float
        var azimuth: Float

        static func mix(_ a: Point, _ b: Point, _ t: Float) -> Point {
            Point(position: a.position + (b.position - a.position) * t,
                  pressure: a.pressure + (b.pressure - a.pressure) * t,
                  altitude: a.altitude + (b.altitude - a.altitude) * t,
                  azimuth: b.azimuth)
        }

        /// Quadratic Bézier from a through control c to b.
        static func curve(_ a: Point, _ c: Point, _ b: Point, _ t: Float) -> Point {
            mix(mix(a, c, t), mix(c, b, t), t)
        }
    }

    /// Strokes pass through the midpoints between samples, with the samples as curve
    /// controls: sparse input (fast flicks, the simulator) comes out round instead of polygonal.
    mutating func add(_ sample: InputSample) -> [Stamp] {
        lastRaw = sample
        let p = Point(position: filter.filter(sample.location, time: sample.time), pressure: sample.pressure,
                      altitude: sample.altitude, azimuth: sample.azimuth)
        guard let start = last, let c = control else {
            last = p
            control = p
            let s = stamp(at: p.position, pressure: p.pressure, altitude: p.altitude, azimuth: p.azimuth)
            bounds.include(s)
            return [s]
        }
        let end = Point.mix(c, p, 0.5)
        let approx = simd_distance(start.position, c.position) + simd_distance(c.position, end.position)
        let pieces = max(1, min(64, Int(approx / 3)))
        var stamps: [Stamp] = []
        for i in 1...pieces {
            stamps += walk(to: Point.curve(start, c, end, Float(i) / Float(pieces)))
        }
        control = p
        return stamps
    }

    /// Closes the smoothing lag so the stroke ends exactly where the pen lifted.
    mutating func finish() -> [Stamp] {
        guard let raw = lastRaw, last != nil else { return [] }
        var stamps: [Stamp] = []
        if let c = control { stamps += walk(to: c) }
        let end = Point(position: raw.location, pressure: raw.pressure, altitude: raw.altitude, azimuth: raw.azimuth)
        if let last, simd_distance(last.position, end.position) > 0.5 { stamps += walk(to: end) }
        control = nil
        return stamps
    }

    /// Lays evenly spaced stamps along a straight piece from `last` to `to`.
    private mutating func walk(to target: Point) -> [Stamp] {
        guard let previous = last else { last = target; return [] }
        var stamps: [Stamp] = []
        let delta = target.position - previous.position
        let distance = simd_length(delta)
        length += distance
        func spacing(at t: Float) -> Float {
            let pressure = previous.pressure + (target.pressure - previous.pressure) * t
            return max(0.6, size(pressure: pressure, altitude: target.altitude) * Float(preset.spacing))
        }
        // `residual` = distance already travelled since the last stamp.
        var lastStampOffset = -residual
        var offset = lastStampOffset + spacing(at: 0)
        while offset <= distance, distance > 0 {
            let t = offset / distance
            let q = Point.mix(previous, target, t)
            let s = stamp(at: q.position, pressure: q.pressure, altitude: q.altitude, azimuth: q.azimuth)
            bounds.include(s)
            stamps.append(s)
            lastStampOffset = offset
            offset = lastStampOffset + spacing(at: t)
        }
        residual = distance - lastStampOffset
        last = target
        return stamps
    }

    /// Stamps for predicted samples, without changing the builder's state.
    func predict(_ samples: [InputSample]) -> [Stamp] {
        guard !samples.isEmpty else { return [] }
        var copy = self
        // Run the prediction all the way to its last point, so the live line has no lag.
        return samples.flatMap { copy.add($0) } + copy.finish()
    }

    private func tilt(_ altitude: Float) -> Float {
        // 0 when upright, 1 when flat on the glass.
        min(1, max(0, 1 - altitude / (.pi / 2)))
    }

    private func size(pressure: Float, altitude: Float) -> Float {
        Self.stampSize(preset: preset, baseSize: baseSize, pressure: pressure, tilt: tilt(altitude))
    }

    /// A stamp's diameter in working pixels (shared with the brush preview, so it can't drift).
    static func stampSize(preset: BrushPreset, baseSize: Float, pressure: Float, tilt t: Float) -> Float {
        let p = powf(max(0.02, pressure), Float(preset.pressureBleed))
        let pressureFactor = 1 - Float(preset.pressureSize) + Float(preset.pressureSize) * p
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

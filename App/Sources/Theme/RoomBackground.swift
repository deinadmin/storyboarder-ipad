import SwiftUI

/// The room the boards live in. At dim 0 it's a warm paper desk; as dim rises the lights go
/// down, a slow mesh-gradient glow tinted by the current board drifts in, and a vignette closes.
struct RoomBackground: View {
    var dim: Double
    var tint: Color = Theme.tally
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ambientPaused) private var ambientPaused

    @Environment(\.colorScheme) private var scheme
    /// Dark mode always rests on the dark stage; light mode on warm paper.
    private var level: Double { scheme == .dark ? max(dim, 0.86) : dim }

    var body: some View {
        let dim = level
        return ZStack {
            Theme.paper
            PaperGrain()
                .opacity(0.5 * (1 - dim))
            Theme.stage
                .opacity(dim)
            if dim > 0.01 {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || ambientPaused || !AppSettings.shared.animatedBackground)) { context in
                    AmbientMesh(time: context.date.timeIntervalSinceReferenceDate, tint: tint)
                }
                .opacity(dim * 0.55)
                .blendMode(.plusLighter)
            }
            RadialGradient(colors: [.clear, .black.opacity(0.55)], center: .center, startRadius: 200, endRadius: 1100)
                .opacity(dim)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// A slow, breathing 3×3 mesh. Points drift on Lissajous paths; colors come from the board tint.
private struct AmbientMesh: View {
    var time: Double
    var tint: Color

    var body: some View {
        let t = time / 12
        func wobble(_ phase: Double, _ amp: Float = 0.08) -> Float { Float(sin(t * 2 * .pi + phase)) * amp }
        let points: [SIMD2<Float>] = [
            [0, 0], [0.5 + wobble(0.3), 0], [1, 0],
            [0, 0.5 + wobble(1.1)], [0.5 + wobble(2.0, 0.15), 0.5 + wobble(0.7, 0.12)], [1, 0.5 + wobble(2.6)],
            [0, 1], [0.5 + wobble(1.7), 1], [1, 1],
        ]
        let deep = Color(red: 0.05, green: 0.05, blue: 0.09)
        let warm = Color(red: 0.32, green: 0.16, blue: 0.10)
        let cool = Color(red: 0.08, green: 0.14, blue: 0.28)
        return MeshGradient(width: 3, height: 3, points: points, colors: [
            cool, deep, warm.opacity(0.7),
            deep, tint.opacity(0.75), deep,
            warm.opacity(0.6), deep, cool,
        ])
    }
}

/// Fine paper tooth, generated once.
struct PaperGrain: View {
    private static let image: Image = {
        let size = 192
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        var rng = SystemRandomNumberGenerator()
        for i in 0..<(size * size) {
            let v = UInt8.random(in: 0...255, using: &rng)
            let a = UInt8.random(in: 0...28, using: &rng)
            // premultiplied
            let c = UInt8(Int(v) * Int(a) / 255)
            bytes[i * 4] = c; bytes[i * 4 + 1] = c; bytes[i * 4 + 2] = c; bytes[i * 4 + 3] = a
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cg = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return Image(decorative: cg, scale: 2)
    }()

    var body: some View {
        Rectangle().fill(.image(Self.image, scale: 1)).blendMode(.multiply)
    }
}

#Preview("Room") {
    @Previewable @State var dim = 0.0
    RoomBackground(dim: dim)
        .overlay { Slider(value: $dim).frame(width: 300) }
}

extension EnvironmentValues {
    /// Stops the ambient background animation, e.g. while a full-screen cover hides it.
    @Entry var ambientPaused = false
}

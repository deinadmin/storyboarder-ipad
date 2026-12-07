import Foundation
import StoryboardKit

/// An sRGB color (straight alpha not included).
public nonisolated struct RGB: Hashable, Codable, Sendable {
    public var r: Double, g: Double, b: Double

    public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    public init(hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }

    public var simd: SIMD3<Float> { SIMD3(Float(r), Float(g), Float(b)) }
}

/// The desktop's seven tools. Each draws on a fixed layer, except the eraser.
public nonisolated enum Tool: String, CaseIterable, Codable, Sendable, Identifiable {
    case lightPencil = "light-pencil"
    case brush
    case tone
    case pencil
    case pen
    case notePen = "note-pen"
    case eraser

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lightPencil: "Light Pencil"
        case .brush: "Brush"
        case .tone: "Tone"
        case .pencil: "Pencil"
        case .pen: "Pen"
        case .notePen: "Note Pen"
        case .eraser: "Eraser"
        }
    }

    /// nil for the eraser, which erases every visible layer.
    public var targetLayer: LayerKey? {
        switch self {
        case .lightPencil: .reference
        case .brush: .fill
        case .tone: .tone
        case .pencil: .pencil
        case .pen: .ink
        case .notePen: .notes
        case .eraser: nil
        }
    }

    /// Defaults from desktop `shared/reducers/toolbar.js`.
    public var defaults: ToolSettings {
        switch self {
        case .lightPencil: ToolSettings(color: RGB(hex: 0x90CBF9), size: 20, opacity: 0.25, palette: [0xCFCFCF, 0x9FA8DA, 0x90CBF9].map(RGB.init(hex:)))
        case .brush: ToolSettings(color: RGB(hex: 0x90CBF9), size: 26, opacity: 0.7, palette: [0x4DABF5, 0x607D8B, 0x9E9E9E].map(RGB.init(hex:)))
        case .tone: ToolSettings(color: RGB(hex: 0x162A3F), size: 50, opacity: 0.15, palette: [0x162A3F, 0x162A3F, 0x162A3F].map(RGB.init(hex:)))
        case .pencil: ToolSettings(color: RGB(hex: 0x121212), size: 4, opacity: 0.45, palette: [0x373737, 0x223131, 0x121212].map(RGB.init(hex:)))
        case .pen: ToolSettings(color: RGB(hex: 0x000000), size: 2, opacity: 0.9, palette: [0x373737, 0x223131, 0x000000].map(RGB.init(hex:)))
        case .notePen: ToolSettings(color: RGB(hex: 0xF44336), size: 8, opacity: 0.9, palette: [0x4CAF50, 0xFF9800, 0xF44336].map(RGB.init(hex:)))
        case .eraser: ToolSettings(color: RGB(hex: 0xFFFFFF), size: 26, opacity: 1, palette: [])
        }
    }

    public static let sizeRange: ClosedRange<Double> = 1...256

    /// Desktop size stepping: ±0.25 below 2, ±1 below 5, ×1.2 / ×0.8 above.
    public static func stepSize(_ size: Double, up: Bool) -> Double {
        let next: Double
        if size < 2 { next = size + (up ? 0.25 : -0.25) }
        else if size < 5 { next = size + (up ? 1 : -1) }
        else { next = up ? size * 1.2 : size * 0.8 }
        return min(max(next, sizeRange.lowerBound), sizeRange.upperBound)
    }
}

public nonisolated struct ToolSettings: Hashable, Codable, Sendable {
    public var color: RGB
    /// Diameter in desktop canvas pixels (900 px long side).
    public var size: Double
    public var opacity: Double
    public var palette: [RGB]
}

/// Parameters from desktop `data/brushes/brushes.json`.
public nonisolated struct BrushPreset: Decodable, Sendable {
    public var name: String
    public var brushImage: String
    public var grainImage: String
    public var pressureOpacity: Double
    public var pressureSize: Double
    public var scale: Double
    public var tiltOpacity: Double
    public var tiltSize: Double
    public var movement: Double
    public var pressureBleed: Double
    public var spacing: Double

    enum CodingKeys: String, CodingKey {
        case name, brushImage, grainImage, pressureOpacity, pressureSize, scale, tiltOpacity, tiltSize, movement, pressureBleed, spacing
        case sizecale // typo in the desktop's "pen" preset
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        // The desktop eraser's ring-shaped tip leaves a ghost where a stroke ends; erase with a solid tip.
        brushImage = name == "eraser" ? "brushhard" : try c.decode(String.self, forKey: .brushImage)
        grainImage = try c.decode(String.self, forKey: .grainImage)
        pressureOpacity = try c.decodeIfPresent(Double.self, forKey: .pressureOpacity) ?? 0
        pressureSize = try c.decodeIfPresent(Double.self, forKey: .pressureSize) ?? 0
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? c.decodeIfPresent(Double.self, forKey: .sizecale) ?? 1
        tiltOpacity = try c.decodeIfPresent(Double.self, forKey: .tiltOpacity) ?? 0
        tiltSize = try c.decodeIfPresent(Double.self, forKey: .tiltSize) ?? 0
        movement = try c.decodeIfPresent(Double.self, forKey: .movement) ?? 1
        pressureBleed = try c.decodeIfPresent(Double.self, forKey: .pressureBleed) ?? 1
        spacing = try c.decodeIfPresent(Double.self, forKey: .spacing) ?? 0.1
    }

    /// How much paper tooth shows through. Tuned by eye against desktop strokes.
    public var grainAmount: Double {
        switch name {
        case "pencil", "light-pencil": 0.85
        case "tone": 0.55
        case "pen": 0.12
        case "eraser": 0
        default: 0.3
        }
    }

    public static func loadAll() -> [String: BrushPreset] {
        guard let url = Bundle.module.url(forResource: "brushes", withExtension: "json", subdirectory: "Brushes"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([BrushPreset].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: list.map { ($0.name, $0) })
    }
}

import SwiftUI

/// The visual language: a warm paper studio that dims into a screening room.
enum Theme {
    static let paper = Color(red: 0.953, green: 0.937, blue: 0.902)      // #F3EFE6
    static let paperShade = Color(red: 0.902, green: 0.878, blue: 0.831)
    static let stage = Color(red: 0.043, green: 0.047, blue: 0.063)      // #0B0C10
    static let ink = Color(red: 0.13, green: 0.12, blue: 0.11)
    static let tally = Color(red: 0.957, green: 0.420, blue: 0.263)      // record-light orange
    static let onionPrev = Color(red: 0.35, green: 0.55, blue: 1.0)
    static let onionNext = Color(red: 1.0, green: 0.35, blue: 0.35)

    static func title(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .serif) }
    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight, design: .monospaced) }

    static let morph = Animation.spring(response: 0.55, dampingFraction: 0.86)
    static let snap = Animation.spring(response: 0.32, dampingFraction: 0.78)
    static let lights = Animation.easeInOut(duration: 0.9)
    /// Side panels opening and closing in Draw. The canvas refits the board on the very same
    /// spring (see `CanvasHost`), so board and panel move in lockstep.
    static let panelSpring = (response: 0.38, dampingFraction: 0.9)
    static let panel = Animation.spring(response: panelSpring.response, dampingFraction: panelSpring.dampingFraction)
}

/// Dims the room between the resting look (0: light paper in light mode, dark stage in dark
/// mode) and the always-dark screening room (1).
enum RoomLevel {
    static let studio = 0.0
    static let overview = 0.0
    static let library = 0.0
    static let screening = 1.0
}

extension Color {
    init(rgb: (r: Double, g: Double, b: Double)) { self.init(red: rgb.r, green: rgb.g, blue: rgb.b) }
}

extension View {
    /// Text/chrome color that reads on the room at a given dim level.
    func roomForeground(_ dim: Double) -> some View {
        foregroundStyle(dim > 0.5 ? Color.white : Color.primary)
    }
}

/// Scene colors by location, stepping round the hue wheel like desktop's `assignColors`
/// (a 59° step from green), softened for the paper and dark rooms.
enum SceneColor {
    static func hue(_ locationIndex: Int) -> Double {
        (120 + 36 + 59 * Double(locationIndex + 1)).truncatingRemainder(dividingBy: 360) / 360
    }

    static func color(_ locationIndex: Int) -> Color {
        Color(hue: hue(locationIndex), saturation: 0.46, brightness: 0.78)
    }

    static func gradient(_ locationIndex: Int) -> LinearGradient {
        LinearGradient(colors: [Color(hue: hue(locationIndex), saturation: 0.40, brightness: 0.86),
                                Color(hue: hue(locationIndex) + 0.03, saturation: 0.58, brightness: 0.64)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

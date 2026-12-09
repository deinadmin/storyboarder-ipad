import SwiftUI

/// Where the board sits in each mode. Draw, Boards and Play all place the *same* board, so a mode
/// change is one picture flying between these rectangles (see `WorkspaceView`).
enum BoardLayout {
    static let coordinateSpace = "workspace"

    static func stageInsets(inspector: Bool, script: Bool) -> EdgeInsets {
        var i = EdgeInsets(top: 96, leading: 124, bottom: 136, trailing: 112)
        if inspector { i.trailing = 366 }
        if script { i.trailing = 386 }
        return i
    }

    static func stage(in size: CGSize, aspect: Double, inspector: Bool, script: Bool) -> CGRect {
        let i = stageInsets(inspector: inspector, script: script)
        return fit(CGRect(origin: .zero, size: size).inset(by: UIEdgeInsets(top: i.top, left: i.leading, bottom: i.bottom, right: i.trailing)), aspect)
    }

    /// Letterboxed, centred, with room underneath for the caption.
    static func screening(in size: CGSize, aspect: Double) -> CGRect {
        fit(CGRect(origin: .zero, size: size).inset(by: UIEdgeInsets(top: 40, left: 60, bottom: 130, right: 60)), aspect)
    }

    static func fit(_ avail: CGRect, _ aspect: Double) -> CGRect {
        var w = avail.width, h = w / aspect
        if h > avail.height { h = avail.height; w = h * aspect }
        return CGRect(x: avail.midX - w / 2, y: avail.midY - h / 2, width: w, height: h)
    }
}

/// The picture in flight between two modes.
struct FlyingBoard: Equatable {
    var rect: CGRect
    var radius: CGFloat
}

/// Frames of the overview's cards, in workspace coordinates (kept out of SwiftUI state so
/// scrolling doesn't redraw the workspace).
final class CardFrames {
    var value: [String: CGRect] = [:]
}

struct CardFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension Animation {
    /// The one spring every board flight uses: quick, no overshoot to speak of.
    /// (`-slowFlight` on the command line slows it down for inspecting frames.)
    static let flight: Animation = {
        let spring = Animation.spring(response: 0.46, dampingFraction: 0.88)
        return ProcessInfo.processInfo.arguments.contains("-slowFlight") ? spring.speed(0.12) : spring
    }()
}

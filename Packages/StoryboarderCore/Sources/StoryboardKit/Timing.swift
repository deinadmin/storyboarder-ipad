import Foundation

public enum Timing {
    /// Port of desktop `updateSceneTiming`: assigns `number`, `shot` and cumulative `time`.
    public static func renumber(_ file: inout ProjectFile) {
        let hasShots = file.boards.contains { $0.newShot }
        var currentShot = 0
        var subShot = 0
        var currentTime = 0.0

        for i in file.boards.indices {
            let boardNumber = i + 1
            let shot: String
            if hasShots {
                if file.boards[i].newShot || currentShot == 0 {
                    currentShot += 1
                    subShot = 0
                } else {
                    subShot += 1
                }
                var letter = String(UnicodeScalar(UInt8(65 + subShot % 26)))
                let suffix = Int((Double(subShot) / 25).rounded(.up))
                if suffix - 1 > 0 { letter += String(suffix) }
                shot = "\(currentShot)\(letter)"
            } else {
                shot = "\(boardNumber)A"
            }
            file.boards[i].raw["number"] = .number(Double(boardNumber))
            file.boards[i].raw["shot"] = .string(shot)
            file.boards[i].raw["time"] = .number(currentTime)
            currentTime += file.duration(of: file.boards[i])
        }
    }

    /// "12B" → 12
    public static func shotNumber(_ shot: String) -> Int {
        Int(shot.prefix { $0.isNumber }) ?? 0
    }

    /// "0:05" / "1:02:03" style, like the desktop's msToTime.
    public static func format(ms: Double) -> String {
        let total = Int((ms / 1000).rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "2.5s"
    public static func shortSeconds(ms: Double) -> String {
        let s = ms / 1000
        if s == s.rounded() { return "\(Int(s))s" }
        return String(format: "%.1fs", s)
    }
}

public enum Geometry {
    /// Desktop `boardFileImageSize`: long side is 900 px.
    public static func canvasSize(aspectRatio ar: Double) -> (width: Int, height: Int) {
        ar >= 1 ? (Int((900 * ar).rounded()), 900) : (900, Int((900 / ar).rounded()))
    }

    /// Desktop thumbnail size: `[floor(60 * AR) * 2, 120]`.
    public static func thumbnailSize(aspectRatio ar: Double) -> (width: Int, height: Int) {
        (Int((60 * ar).rounded(.down)) * 2, 120)
    }

    public static let presetAspectRatios: [(name: String, value: Double)] = [
        ("Ultrawide", 2.39), ("Doublewide", 2.0), ("Wide", 1.85), ("HD", 16.0 / 9.0),
        ("Old", 4.0 / 3.0), ("Square", 1.0), ("Vertical", 9.0 / 16.0),
    ]
}

/// Ports of the filename helpers in desktop `models/board.js`.
public enum Filenames {
    private static func replacingPNG(_ url: String, with suffix: String) -> String {
        guard let r = url.range(of: ".png") else { return url + suffix }
        return url.replacingCharacters(in: r, with: suffix)
    }

    public static func layer(boardURL: String, _ key: LayerKey) -> String { replacingPNG(boardURL, with: "-\(key.rawValue).png") }
    public static func thumbnail(boardURL: String) -> String { replacingPNG(boardURL, with: "-thumbnail.png") }
    public static func posterframe(boardURL: String) -> String { replacingPNG(boardURL, with: "-posterframe.jpg") }
    public static func link(boardURL: String) -> String { replacingPNG(boardURL, with: ".psd") }
    public static func layerThumbnail(boardURL: String, _ key: LayerKey) -> String { replacingPNG(boardURL, with: "-\(key.rawValue)-thumbnail.jpg") }
    public static func cameraPlot(boardURL: String) -> String { replacingPNG(boardURL, with: "-camera-plot.png") }

    public static func export(index: Int, basename: String) -> String {
        "\(basename)-board-" + String(format: "%05d", index + 1) + ".png"
    }

    public static func audio(uid: String, now: Date = .now) -> String {
        "\(uid)-audio-\(Int64(now.timeIntervalSince1970 * 1000)).wav"
    }
}

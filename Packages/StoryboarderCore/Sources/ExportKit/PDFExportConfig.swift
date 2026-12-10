import Foundation

/// Desktop's Print / Export PDF settings (`windows/print-project`), key for key, so the same
/// presets and remembered settings mean the same thing. `hideWatermark` is iPad-only.
public struct PDFExportConfig: Codable, Equatable, Sendable {
    public enum PaperSize: String, Codable, CaseIterable, Sendable {
        case a4, letter
        /// Points, long side first (desktop `specs.paperSize`).
        var points: (Double, Double) {
            switch self {
            case .a4: (841.89, 595.28)
            case .letter: (792.0, 612.0)
            }
        }
    }
    public enum Orientation: String, Codable, CaseIterable, Sendable { case landscape, portrait }
    /// Where board text goes: `column` = below the image, `row` = to its right.
    public enum Direction: String, Codable, CaseIterable, Sendable { case column, row }
    public enum TimeDisplay: String, Codable, CaseIterable, Sendable { case none, duration, sceneTime }
    /// `full` = "Image & Text" borders, `minimal` = "Image Only".
    public enum BorderStyle: String, Codable, CaseIterable, Sendable { case minimal, full }

    public struct Header: Codable, Equatable, Sendable {
        public struct Stats: Codable, Equatable, Sendable {
            public var boards = true
            public var shots = true
            public var sceneDuration = true
            public var aspectRatio = true
            public var dateExported = true
            public init() {}
        }
        public var stats = Stats()
        public init() {}
    }

    public var paperSizeKey: PaperSize = .a4
    public var orientation: Orientation = .landscape
    /// Columns across × rows down (desktop's `gridDim`).
    public var gridDim: [Int] = [3, 5]
    public var direction: Direction = .column
    public var enableDialogue = true
    public var enableAction = true
    public var enableNotes = true
    public var enableShotNumber = true
    public var boardTimeDisplay: TimeDisplay = .duration
    public var boardTextSize = 7
    public var boardBorderStyle: BorderStyle = .minimal
    public var header = Header()
    /// Leaves off the "Storyboarder by \\ wonder unit" line at the bottom right of every page.
    public var hideWatermark = false

    public init() {}

    /// Desktop `specs`: grid 1–10 each way, text 6–16 pt.
    public static let gridRange = 1...10
    public static let textSizeRange = 6...16

    public var columns: Int { gridDim.first ?? 1 }
    public var rows: Int { gridDim.count > 1 ? gridDim[1] : 1 }
    public var boardsPerPage: Int { max(1, columns * rows) }

    /// The page in points, oriented (desktop `getPaperSize`).
    public var pageSize: CGSize {
        let (long, short) = paperSizeKey.points
        return orientation == .landscape ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
    }

    // Missing keys decode to their defaults, so remembered settings survive new options.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PDFExportConfig()
        paperSizeKey = try c.decodeIfPresent(PaperSize.self, forKey: .paperSizeKey) ?? d.paperSizeKey
        orientation = try c.decodeIfPresent(Orientation.self, forKey: .orientation) ?? d.orientation
        gridDim = try c.decodeIfPresent([Int].self, forKey: .gridDim) ?? d.gridDim
        direction = try c.decodeIfPresent(Direction.self, forKey: .direction) ?? d.direction
        enableDialogue = try c.decodeIfPresent(Bool.self, forKey: .enableDialogue) ?? d.enableDialogue
        enableAction = try c.decodeIfPresent(Bool.self, forKey: .enableAction) ?? d.enableAction
        enableNotes = try c.decodeIfPresent(Bool.self, forKey: .enableNotes) ?? d.enableNotes
        enableShotNumber = try c.decodeIfPresent(Bool.self, forKey: .enableShotNumber) ?? d.enableShotNumber
        boardTimeDisplay = try c.decodeIfPresent(TimeDisplay.self, forKey: .boardTimeDisplay) ?? d.boardTimeDisplay
        boardTextSize = try c.decodeIfPresent(Int.self, forKey: .boardTextSize) ?? d.boardTextSize
        boardBorderStyle = try c.decodeIfPresent(BorderStyle.self, forKey: .boardBorderStyle) ?? d.boardBorderStyle
        header = try c.decodeIfPresent(Header.self, forKey: .header) ?? d.header
        hideWatermark = try c.decodeIfPresent(Bool.self, forKey: .hideWatermark) ?? d.hideWatermark
        if gridDim.count != 2 { gridDim = d.gridDim }
        gridDim = gridDim.map { min(max($0, Self.gridRange.lowerBound), Self.gridRange.upperBound) }
        boardTextSize = min(max(boardTextSize, Self.textSizeRange.lowerBound), Self.textSizeRange.upperBound)
    }

    // MARK: Presets

    /// The part of the settings a preset sets (desktop `toPresetMemento`: everything but paper
    /// size; and here, the watermark).
    struct Layout: Equatable {
        var orientation: Orientation
        var gridDim: [Int]
        var direction: Direction
        var enableDialogue, enableAction, enableNotes, enableShotNumber: Bool
        var boardTimeDisplay: TimeDisplay
        var boardTextSize: Int
        var boardBorderStyle: BorderStyle
        var header: Header
    }

    var layout: Layout {
        Layout(orientation: orientation, gridDim: gridDim, direction: direction,
               enableDialogue: enableDialogue, enableAction: enableAction, enableNotes: enableNotes,
               enableShotNumber: enableShotNumber, boardTimeDisplay: boardTimeDisplay,
               boardTextSize: boardTextSize, boardBorderStyle: boardBorderStyle, header: header)
    }

    public struct Preset: Identifiable, Sendable {
        public let id: String
        public let title: String
        let apply: @Sendable (inout PDFExportConfig) -> Void
    }

    /// Applies a preset's layout, keeping paper size and watermark.
    public mutating func apply(_ preset: Preset) { preset.apply(&self) }

    /// The preset these settings match exactly, if any (desktop shows "(Customized)" otherwise).
    public var matchingPreset: Preset? {
        Self.presets.first { preset in
            var probe = self
            preset.apply(&probe)
            return probe.layout == layout
        }
    }

    /// First run: A4 and the first preset (desktop `systemContext`).
    public static var initial: PDFExportConfig {
        var config = PDFExportConfig()
        config.apply(presets[0])
        return config
    }

    /// Desktop `presets.js`, in order, with its English titles.
    public static let presets: [Preset] = [
        preset("preset-bcdaf15", "Landscape Minimal 3×5", .landscape, [3, 5], .column, text: true, shot: true, time: .duration, border: .minimal, stats: true),
        preset("preset-ef6b965", "Landscape Minimal 3×2", .landscape, [3, 2], .column, text: true, shot: true, time: .duration, border: .minimal, stats: true),
        preset("preset-9782c3c", "Landscape 3×", .landscape, [3, 1], .column, text: true, shot: true, time: .duration, border: .full, stats: true),
        preset("preset-f0b6ef5", "Landscape Minimal 4×4", .landscape, [4, 4], .column, text: true, shot: true, time: .duration, border: .minimal, stats: true),
        preset("preset-97bdefb", "Landscape Minimal 1×", .landscape, [1, 1], .column, text: true, shot: true, time: .duration, border: .minimal, stats: true),
        preset("preset-07fa6ed", "Landscape Solo 1×", .landscape, [1, 1], .column, text: true, shot: true, time: .none, border: .minimal, stats: false),
        preset("preset-3c3532b", "Landscape Thumbs 2×2", .landscape, [2, 2], .column, text: false, shot: false, time: .none, border: .minimal, stats: true),
        preset("preset-7415d88", "Landscape Thumbs 3×3", .landscape, [3, 3], .column, text: false, shot: false, time: .none, border: .minimal, stats: true),
        preset("preset-110b5e4", "Landscape Thumbs 6×5", .landscape, [6, 5], .column, text: false, shot: false, time: .none, border: .minimal, stats: true),
        preset("preset-8949e51", "Hey-oh!", .portrait, [1, 5], .row, text: true, shot: true, time: .duration, border: .full, stats: true),
        preset("preset-4feebf9", "Landscape Hey-oh!", .landscape, [1, 5], .row, text: true, shot: true, time: .duration, border: .full, stats: true),
        preset("preset-e32799a", "Landscape Storytime 4×2", .landscape, [4, 2], .column, text: true, shot: true, time: .none, border: .minimal, stats: false),
        preset("preset-d11d6df", "Portrait Storytime 4×3", .portrait, [4, 3], .column, text: true, shot: true, time: .none, border: .minimal, stats: false),
        preset("preset-49b851f", "Landscape Pairs 2×", .landscape, [2, 1], .column, text: true, shot: true, time: .none, border: .minimal, stats: false),
        preset("preset-6df1a27", "Portrait Pairs 2×4", .portrait, [2, 4], .column, text: true, shot: true, time: .none, border: .minimal, stats: false),
    ]

    /// Every desktop preset uses 7 pt text; `text` covers dialogue, action and notes together,
    /// and `stats` the four counts (the date is always on).
    private static func preset(_ id: String, _ title: String, _ orientation: Orientation, _ grid: [Int],
                               _ direction: Direction, text: Bool, shot: Bool, time: TimeDisplay,
                               border: BorderStyle, stats: Bool) -> Preset {
        Preset(id: id, title: title) { c in
            c.orientation = orientation
            c.gridDim = grid
            c.direction = direction
            c.enableDialogue = text
            c.enableAction = text
            c.enableNotes = text
            c.enableShotNumber = shot
            c.boardTimeDisplay = time
            c.boardTextSize = 7
            c.boardBorderStyle = border
            c.header.stats.boards = stats
            c.header.stats.shots = stats
            c.header.stats.sceneDuration = stats
            c.header.stats.aspectRatio = stats
            c.header.stats.dateExported = true
        }
    }
}

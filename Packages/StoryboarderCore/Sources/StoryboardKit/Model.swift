import Foundation

/// The fixed, named raster layers of a board, in z-order (bottom → top).
public enum LayerKey: String, CaseIterable, Sendable, Hashable, Codable {
    case shotGenerator = "shot-generator"
    case reference
    case fill
    case tone
    case pencil
    case ink
    case notes

    /// Layers the iPad app can draw on (shot-generator is preserved but read-only).
    public static let drawable: [LayerKey] = [.reference, .fill, .tone, .pencil, .ink, .notes]

    public var displayName: String {
        switch self {
        case .shotGenerator: "Shot Generator"
        case .reference: "Reference"
        case .fill: "Fill"
        case .tone: "Tone"
        case .pencil: "Pencil"
        case .ink: "Ink"
        case .notes: "Notes"
        }
    }

    public static let defaultReferenceOpacity = 0.75
}

/// A layer entry (`board.layers[name]`). Unknown keys such as `thumbnail` are preserved.
public struct LayerRef: Hashable, Sendable {
    public var raw: JSONObject

    public init(raw: JSONObject) { self.raw = raw }
    public init(url: String) { raw = JSONObject([("url", .string(url))]) }

    public var url: String {
        get { raw["url"]?.stringValue ?? "" }
        set { raw["url"] = .string(newValue) }
    }

    public var opacity: Double? {
        get { raw["opacity"]?.numberValue }
        set { raw["opacity"] = newValue.map { .number($0) } }
    }
}

public struct BoardAudio: Hashable, Sendable {
    public var filename: String
    /// Milliseconds.
    public var duration: Double?

    public init(filename: String, duration: Double? = nil) {
        self.filename = filename
        self.duration = duration
    }
}

/// A board, as a typed lens over its raw JSON object so that keys the iPad app
/// doesn't understand (`sg`, `link`, …) survive a round trip untouched.
public struct Board: Identifiable, Hashable, Sendable {
    public var raw: JSONObject

    public init(raw: JSONObject) { self.raw = raw }

    public var id: String { uid }

    public var uid: String {
        get { raw["uid"]?.stringValue ?? "" }
        set { raw["uid"] = .string(newValue) }
    }

    /// Filename template (`board-<n>-<uid>.png`). Never renamed when boards move.
    public var url: String {
        get { raw["url"]?.stringValue ?? "board-\(uid).png" }
        set { raw["url"] = .string(newValue) }
    }

    public var newShot: Bool {
        get { raw["newShot"]?.boolValue ?? false }
        set { raw["newShot"] = .bool(newValue) }
    }

    public var lastEdited: Double {
        get { raw["lastEdited"]?.numberValue ?? 0 }
        set { raw["lastEdited"] = .number(newValue) }
    }

    public var number: Int { Int(raw["number"]?.numberValue ?? 0) }
    public var shot: String { raw["shot"]?.stringValue ?? "" }
    /// Start time in ms (recomputed by `Timing.renumber`).
    public var time: Double { raw["time"]?.numberValue ?? 0 }

    /// Explicit duration in ms; nil means the scene's default board timing.
    public var duration: Double? {
        get { raw["duration"]?.numberValue }
        set { raw["duration"] = newValue.map { .number($0) } }
    }

    public var dialogue: String {
        get { raw["dialogue"]?.stringValue ?? "" }
        set { setOptionalString("dialogue", newValue) }
    }

    public var action: String {
        get { raw["action"]?.stringValue ?? "" }
        set { setOptionalString("action", newValue) }
    }

    public var notes: String {
        get { raw["notes"]?.stringValue ?? "" }
        set { setOptionalString("notes", newValue) }
    }

    public var lineMileage: Double {
        get { raw["lineMileage"]?.numberValue ?? 0 }
        set { raw["lineMileage"] = .number(newValue) }
    }

    public var audio: BoardAudio? {
        get {
            guard let o = raw["audio"]?.objectValue, let f = o["filename"]?.stringValue else { return nil }
            return BoardAudio(filename: f, duration: o["duration"]?.numberValue)
        }
        set {
            guard let newValue else { raw["audio"] = nil; return }
            var o = raw["audio"]?.objectValue ?? JSONObject()
            o["filename"] = .string(newValue.filename)
            o["duration"] = newValue.duration.map { .number($0) }
            raw["audio"] = .object(o)
        }
    }

    public var layers: [LayerKey: LayerRef] {
        get {
            guard let o = raw["layers"]?.objectValue else { return [:] }
            var result: [LayerKey: LayerRef] = [:]
            for (k, v) in o.pairs {
                if let key = LayerKey(rawValue: k), let obj = v.objectValue { result[key] = LayerRef(raw: obj) }
            }
            return result
        }
    }

    /// Layer names present in the JSON that this app doesn't model (kept as-is).
    public func layer(_ key: LayerKey) -> LayerRef? {
        raw["layers"]?.objectValue?[key.rawValue]?.objectValue.map(LayerRef.init(raw:))
    }

    public mutating func setLayer(_ key: LayerKey, _ ref: LayerRef?) {
        var o = raw["layers"]?.objectValue ?? JSONObject()
        o[key.rawValue] = ref.map { .object($0.raw) }
        raw["layers"] = .object(o)
    }

    /// Ensures a layer entry exists with the canonical filename, returning it.
    @discardableResult
    public mutating func ensureLayer(_ key: LayerKey) -> LayerRef {
        if let existing = layer(key) { return existing }
        let ref = LayerRef(url: Filenames.layer(boardURL: url, key))
        setLayer(key, ref)
        return ref
    }

    public var referenceOpacity: Double {
        layer(.reference)?.opacity ?? LayerKey.defaultReferenceOpacity
    }

    /// The Shot Generator scene (`board.sg.data`), if this board has one.
    public var shotGeneratorData: JSONObject? {
        raw["sg"]?.objectValue?["data"]?.objectValue
    }

    /// Stores a Shot Generator scene the way the desktop does: `sg = {version, data}`, plus the
    /// `shot-generator` layer at full opacity with a thumbnail.
    public mutating func setShotGenerator(data: JSONObject, version: String) {
        raw["sg"] = .object(JSONObject([("version", .string(version)), ("data", .object(data))]))
        var ref = layer(.shotGenerator) ?? LayerRef(url: Filenames.layer(boardURL: url, .shotGenerator))
        ref.url = Filenames.layer(boardURL: url, .shotGenerator)
        ref.opacity = 1
        ref.raw["thumbnail"] = .string(Filenames.layerThumbnail(boardURL: url, .shotGenerator))
        setLayer(.shotGenerator, ref)
    }

    /// Sets the reference layer's opacity (only if the board has a reference layer).
    public mutating func setReferenceOpacity(_ value: Double) {
        guard var ref = layer(.reference) else { return }
        ref.opacity = value
        setLayer(.reference, ref)
    }

    private mutating func setOptionalString(_ key: String, _ value: String) {
        if value.isEmpty, raw[key] == nil { return }
        raw[key] = .string(value)
    }

    /// Creates a fresh board, using the desktop's conventions.
    public static func make(index: Int, uid: String = UID.make(), now: Date = .now) -> Board {
        var raw = JSONObject()
        raw["uid"] = .string(uid)
        raw["url"] = .string("board-\(index + 1)-\(uid).png")
        raw["newShot"] = .bool(false)
        raw["lastEdited"] = .number((now.timeIntervalSince1970 * 1000).rounded())
        raw["layers"] = .object(JSONObject())
        return Board(raw: raw)
    }
}

public enum UID {
    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")

    /// 5 uppercase base-36 characters, like desktop `util.uidGen(5)`.
    public static func make(avoiding existing: Set<String> = []) -> String {
        while true {
            let uid = String((0..<5).map { _ in alphabet.randomElement()! })
            if !existing.contains(uid) { return uid }
        }
    }
}

/// A `.storyboarder` scene file.
public struct ProjectFile: Hashable, Sendable {
    public static let currentVersion = "3.0.0"

    public var raw: JSONObject
    public var boards: [Board]

    public init(raw: JSONObject) {
        self.raw = raw
        self.boards = raw["boards"]?.arrayValue?.compactMap { $0.objectValue.map(Board.init(raw:)) } ?? []
    }

    public init(aspectRatio: Double, fps: Double = 24, defaultBoardTiming: Double = 2000) {
        var raw = JSONObject()
        raw["version"] = .string(Self.currentVersion)
        raw["aspectRatio"] = .number(aspectRatio)
        raw["fps"] = .number(fps)
        raw["defaultBoardTiming"] = .number(defaultBoardTiming)
        raw["boards"] = .array([])
        self.raw = raw
        self.boards = []
    }

    public static func decode(_ data: Data) throws -> ProjectFile {
        guard case .object(let obj) = try JSON.parse(data) else {
            throw JSONParseError(message: "root is not an object", offset: 0)
        }
        var file = ProjectFile(raw: obj)
        file.normalize()
        return file
    }

    public func encode() -> Data {
        var out = raw
        out["version"] = .string(Self.currentVersion)
        out["boards"] = .array(boards.map { .object($0.raw) })
        return JSON.serialize(.object(out))
    }

    public var version: String { raw["version"]?.stringValue ?? "" }

    public var aspectRatio: Double {
        get { raw["aspectRatio"]?.numberValue ?? 16.0 / 9.0 }
        set { raw["aspectRatio"] = .number(newValue) }
    }

    public var fps: Double {
        get { raw["fps"]?.numberValue ?? 24 }
        set { raw["fps"] = .number(newValue) }
    }

    public var defaultBoardTiming: Double {
        get { raw["defaultBoardTiming"]?.numberValue ?? 2000 }
        set { raw["defaultBoardTiming"] = .number(newValue) }
    }

    /// Fixes up string-typed numbers from old files (desktop `migrateStringDurations`)
    /// and recomputes numbering.
    public mutating func normalize() {
        if case .string = raw["aspectRatio"] { aspectRatio = aspectRatio }
        if case .string = raw["defaultBoardTiming"] { defaultBoardTiming = defaultBoardTiming }
        if case .string = raw["fps"] { fps = fps }
        for i in boards.indices {
            if case .string = boards[i].raw["duration"] {
                boards[i].duration = boards[i].duration
            }
        }
        Timing.renumber(&self)
    }

    public var canvasSize: (width: Int, height: Int) { Geometry.canvasSize(aspectRatio: aspectRatio) }

    public func duration(of board: Board) -> Double { board.duration ?? defaultBoardTiming }

    public func playbackDuration(of board: Board) -> Double {
        max(board.audio?.duration ?? 0, duration(of: board))
    }

    public var totalDuration: Double { boards.reduce(0) { $0 + duration(of: $1) } }

    public var shotCount: Int { Set(boards.map { Timing.shotNumber($0.shot) }).count }
}

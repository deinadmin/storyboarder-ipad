import Foundation
import simd
import StoryboardKit

/// A built-in or user preset: a named skeleton (pose / hand pose), or an emotion.
public struct SGPosePreset: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var keywords: String
    public var priority: Double
    public var skeleton: [String: SIMD3<Double>]
    public var isUser: Bool

    public init(id: String, name: String, keywords: String = "", priority: Double = 0, skeleton: [String: SIMD3<Double>], isUser: Bool = false) {
        self.id = id; self.name = name; self.keywords = keywords; self.priority = priority
        self.skeleton = skeleton; self.isUser = isUser
    }
}

public struct SGEmotion: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
}

/// A model in the built-in library (objects, characters, attachables).
public struct SGModelInfo: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var type: SGObjectType
    public var height: Double
    /// Attachables: where they bind, and their default offset/rotation.
    public var bindBone: String?
    public var offset: SIMD3<Double>
    public var rotation: SIMD3<Double>
    /// Characters: which body morphs the model supports.
    public var morphTargets: [String]
}

/// A saved character look (`presets.characters` on the desktop).
public struct SGCharacterPreset: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var name: String
    public var model: String
    public var height: Double
    public var headScale: Double
    public var tintColor: String
    public var morphTargets: [String: Double]

    public init(id: String, name: String, model: String, height: Double, headScale: Double, tintColor: String, morphTargets: [String: Double]) {
        self.id = id; self.name = name; self.model = model; self.height = height
        self.headScale = headScale; self.tintColor = tintColor; self.morphTargets = morphTargets
    }
}

/// The built-in libraries, read from the bundled desktop data folder.
public struct SGLibrary: Sendable {
    public var root: URL
    public var poses: [SGPosePreset]
    public var handPoses: [SGPosePreset]
    public var emotions: [SGEmotion]
    public var objects: [SGModelInfo]
    public var characters: [SGModelInfo]
    public var attachables: [SGModelInfo]

    public static let defaultPoseID = "AE56DD1E-3F6F-4A74-B247-C8A6E3EB8FC0"

    public init(root: URL) {
        self.root = root
        func json(_ path: String) -> JSONObject {
            (try? Data(contentsOf: root.appending(path: path))).flatMap { try? JSON.parse($0).objectValue } ?? JSONObject()
        }
        func presets(_ path: String, key: String) -> [SGPosePreset] {
            json(path).pairs.compactMap { id, v in
                guard let o = v.objectValue else { return nil }
                return SGPosePreset(
                    id: o["id"]?.stringValue ?? id,
                    name: o["name"]?.stringValue ?? "Pose",
                    keywords: o["keywords"]?.stringValue ?? "",
                    priority: o["priority"]?.numberValue ?? 0,
                    skeleton: SGObject.bones(o["state"]?.objectValue?[key])
                )
            }
            .sorted { $0.priority != $1.priority ? $0.priority > $1.priority : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        poses = presets("presets/poses.json", key: "skeleton")
        handPoses = presets("presets/hand-poses.json", key: "handSkeleton")
        emotions = json("presets/emotions.json").pairs.compactMap { id, v in
            v.objectValue.map { SGEmotion(id: $0["id"]?.stringValue ?? id, name: $0["name"]?.stringValue ?? "Emotion") }
        }.sorted { $0.name < $1.name }

        func models(_ path: String) -> [SGModelInfo] {
            json(path).pairs.compactMap { id, v in
                guard let o = v.objectValue else { return nil }
                let r = o["rotation"]?.objectValue
                return SGModelInfo(
                    id: id, name: o["name"]?.stringValue ?? id,
                    type: SGObjectType(rawValue: o["type"]?.stringValue ?? "object") ?? .object,
                    height: o["height"]?.numberValue ?? 1,
                    bindBone: o["bindBone"]?.stringValue,
                    offset: SIMD3(o["x"]?.numberValue ?? 0, o["y"]?.numberValue ?? 0, o["z"]?.numberValue ?? 0),
                    rotation: SIMD3(r?["x"]?.numberValue ?? 0, r?["y"]?.numberValue ?? 0, r?["z"]?.numberValue ?? 0),
                    morphTargets: []
                )
            }
        }
        objects = [SGModelInfo(id: "box", name: "Box", type: .object, height: 1, offset: .zero, rotation: .zero, morphTargets: [])]
            + models("objects/objects.json")
        attachables = models("attachables/attachables.json")
        let all3 = ["ectomorphic", "mesomorphic", "endomorphic"]
        characters = [
            ("adult-female", "Adult Female", 1.65, all3), ("adult-male", "Adult Male", 1.8, all3),
            ("teen-female", "Teen Female", 1.6, all3), ("teen-male", "Teen Male", 1.6, all3),
            ("child", "Child", 1.2, ["ectomorphic", "endomorphic"]), ("baby", "Baby", 0.75, []),
        ].map { SGModelInfo(id: $0.0, name: $0.1, type: .character, height: $0.2, offset: .zero, rotation: .zero, morphTargets: $0.3) }
    }

    public var defaultPose: SGPosePreset? { poses.first { $0.id == Self.defaultPoseID } ?? poses.first }

    // MARK: files

    /// Custom models are paths relative to the project folder (`models/objects/…glb`).
    public static func isCustom(_ model: String) -> Bool { model.contains("/") }

    public func modelURL(_ model: String, type: SGObjectType, projectFolder: URL?) -> URL? {
        if Self.isCustom(model) {
            if model.hasPrefix("/") { return URL(fileURLWithPath: model) }
            return projectFolder?.appending(path: model)
        }
        switch type {
        case .character: return root.appending(path: "dummies/gltf/\(model).glb")
        case .attachable: return root.appending(path: "attachables/\(model).glb")
        default: return model == "box" ? nil : root.appending(path: "objects/\(model).glb")
        }
    }

    public func thumbnailURL(_ model: String, type: SGObjectType) -> URL {
        switch type {
        case .character: root.appending(path: "dummies/gltf/\(model).jpg")
        case .attachable: root.appending(path: "attachables/\(model).jpg")
        default: root.appending(path: "objects/\(model).jpg")
        }
    }

    /// Image / volume / emotion files, built-in or relative to the project.
    public func imageURL(_ id: String, type: SGObjectType, projectFolder: URL?) -> URL? {
        if id.contains("/") || id.contains(".") {
            if id.hasPrefix("/") { return URL(fileURLWithPath: id) }
            return projectFolder?.appending(path: id)
        }
        switch type {
        case .volume: return root.appending(path: "volumes/\(id).jpg")
        case .image: return root.appending(path: "images/\(id).png")
        default: return root.appending(path: "emotions/\(id)-texture.png")
        }
    }

    public func emotionThumbnailURL(_ id: String) -> URL { root.appending(path: "emotions/\(id)-thumbnail.jpg") }

    public static let volumeImages = ["rain1", "rain2", "fog1", "fog2", "debris", "explosion"]
}

/// The shot framings and angles of the desktop's camera inspector.
public enum SGShotSize: String, CaseIterable, Sendable, Identifiable {
    case extremeCloseUp = "Extremely close up", veryCloseUp = "Very close up", closeUp = "Close up"
    case mediumCloseUp = "Medium close up", bust = "Bust", medium = "Medium", mediumLong = "Medium long"
    case long = "Long", extremeLong = "Extremely long", establishing = "Establishing"
    case otsLeft = "OTS Left", otsRight = "OTS Right"
    public var id: String { rawValue }

    public var abbreviation: String {
        switch self {
        case .extremeCloseUp: "ECU"; case .veryCloseUp: "VCU"; case .closeUp: "CU"; case .mediumCloseUp: "MCU"
        case .bust: "Bust"; case .medium: "MS"; case .mediumLong: "MLS"; case .long: "LS"; case .extremeLong: "ELS"
        case .establishing: "EST"; case .otsLeft: "OTS L"; case .otsRight: "OTS R"
        }
    }

    /// Bones that bound the framing, and how much to trim (bottom, top) in metres.
    public var bones: [String] {
        let head = ["Head", "Neck", "leaf"]
        let shoulders = ["RightShoulder", "LeftShoulder"]
        let legs = ["LeftUpLeg", "RightUpLeg", "LeftLeg", "RightLeg"]
        switch self {
        case .extremeCloseUp, .veryCloseUp, .closeUp: return head
        case .mediumCloseUp: return head + shoulders + ["Spine2"]
        case .bust: return head + shoulders + ["Spine1"]
        case .medium: return head + shoulders + ["Hips"]
        case .mediumLong: return head + shoulders + ["Hips"] + legs
        case .long, .extremeLong, .establishing: return head + shoulders + ["Hips"] + legs + ["leaf011", "leaf012"]
        case .otsLeft: return head + ["LeftShoulder"]
        case .otsRight: return head + ["RightShoulder"]
        }
    }

    public var yReduction: (bottom: Float, top: Float)? {
        switch self {
        case .extremeCloseUp: (0.08, 0)
        case .veryCloseUp: (0.02, 0)
        case .closeUp: (-0.02, -0.04)
        case .mediumCloseUp, .bust, .medium, .mediumLong, .long: (0, -0.04)
        default: nil
        }
    }

    /// Character height as a share of the frame (extreme long shot: a third).
    public var relativeToScreen: Float? { self == .extremeLong ? 1.0 / 3.0 : nil }
    /// Over-the-shoulder shots look from behind the character, panned sideways.
    public var backSide: Bool { self == .otsLeft || self == .otsRight }
    public var pan: Float { self == .otsLeft ? 0.5 : self == .otsRight ? -0.5 : 0 }
}

public enum SGShotAngle: String, CaseIterable, Sendable, Identifiable {
    case birdsEye = "Birds", high = "High", eye = "Eye", low = "Low", wormsEye = "Worms"
    public var id: String { rawValue }
    public var title: String {
        switch self { case .birdsEye: "Bird’s Eye"; case .high: "High"; case .eye: "Eye Level"; case .low: "Low"; case .wormsEye: "Worm’s Eye" }
    }
    /// Pitch of the view (radians); positive looks up.
    public var radians: Float {
        switch self { case .birdsEye: -30 * .pi / 180; case .high: -15 * .pi / 180; case .eye: 0; case .low: 30 * .pi / 180; case .wormsEye: 45 * .pi / 180 }
    }
}

public enum SGLens {
    /// Desktop default lenses (mm, 35mm full-frame equivalent).
    public static let presets: [Double] = [12, 16, 18, 22, 24, 28, 35, 50, 85, 100, 120, 200, 300, 500]
    /// Matches three.js `PerspectiveCamera.getFocalLength()`: a 35mm film gauge fitted to the
    /// frame's width for wide aspects, so the millimetres agree with the desktop's.
    public static func filmHeight(aspect: Double) -> Double { 35 / max(aspect, 1) }
    public static func fov(forFocalLength mm: Double, aspect: Double) -> Double {
        2 * atan(filmHeight(aspect: aspect) / (2 * mm)) * 180 / .pi
    }
    public static func focalLength(forFov fov: Double, aspect: Double) -> Double {
        filmHeight(aspect: aspect) / (2 * tan(fov * .pi / 360))
    }
}

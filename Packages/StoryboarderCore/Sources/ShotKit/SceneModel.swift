import Foundation
import simd
import StoryboardKit

/// The kinds of scene objects the desktop Shot Generator writes into `board.sg.data.sceneObjects`.
public enum SGObjectType: String, Sendable, CaseIterable, Hashable {
    case camera, character, object, light, image, volume, group, attachable
}

/// One scene object, backed by its raw JSON so fields this app doesn't model survive a round trip.
///
/// Coordinates follow the desktop: `x`/`y` lie on the ground, `z` is height. In the Y-up 3D
/// world that is `(x, z, y)`.
public struct SGObject: Identifiable, Hashable, Sendable {
    public var raw: JSONObject

    public init(raw: JSONObject) { self.raw = raw }

    public var id: String { raw["id"]?.stringValue ?? "" }
    public var type: SGObjectType { SGObjectType(rawValue: raw["type"]?.stringValue ?? "") ?? .object }

    // MARK: generic accessors

    public func number(_ key: String, _ fallback: Double = 0) -> Double { raw[key]?.numberValue ?? fallback }
    public mutating func set(_ key: String, _ value: Double) { raw[key] = .number(value) }
    public func string(_ key: String) -> String? { raw[key]?.stringValue }
    public mutating func set(_ key: String, _ value: String?) { raw[key] = value.map { .string($0) } }
    public func bool(_ key: String, _ fallback: Bool) -> Bool { raw[key]?.boolValue ?? fallback }
    public mutating func set(_ key: String, _ value: Bool) { raw[key] = .bool(value) }
    public func strings(_ key: String) -> [String] { raw[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }
    public mutating func set(_ key: String, _ value: [String]) { raw[key] = .array(value.map { .string($0) }) }

    // MARK: common

    public var name: String? {
        get { string("name") }
        set { set("name", newValue) }
    }
    public var displayName: String? { string("displayName") }

    public var x: Double { get { number("x") } set { set("x", newValue) } }
    public var y: Double { get { number("y") } set { set("y", newValue) } }
    public var z: Double { get { number("z") } set { set("z", newValue) } }

    /// The object's origin in Y-up world space.
    public var position: SIMD3<Float> {
        get { SIMD3(Float(x), Float(z), Float(y)) }
        set { x = Double(newValue.x); y = Double(newValue.z); z = Double(newValue.y) }
    }

    public var visible: Bool { get { bool("visible", true) } set { set("visible", newValue) } }
    public var locked: Bool { get { bool("locked", false) } set { set("locked", newValue) } }
    public var blocked: Bool { get { bool("blocked", false) } set { set("blocked", newValue) } }
    /// The group this object belongs to, if any.
    public var group: String? { get { string("group") } set { set("group", newValue) } }
    /// For groups: member ids.
    public var children: [String] { get { strings("children") } set { set("children", newValue) } }

    /// Objects, images and attachables store `rotation` as an XYZ Euler; everything else as a yaw.
    public var hasEulerRotation: Bool { raw["rotation"]?.objectValue != nil }

    public var eulerRotation: SIMD3<Double> {
        get {
            if let o = raw["rotation"]?.objectValue {
                return SIMD3(o["x"]?.numberValue ?? 0, o["y"]?.numberValue ?? 0, o["z"]?.numberValue ?? 0)
            }
            return SIMD3(0, raw["rotation"]?.numberValue ?? 0, 0)
        }
        set {
            raw["rotation"] = .object(JSONObject([("x", .number(newValue.x)), ("y", .number(newValue.y)), ("z", .number(newValue.z))]))
        }
    }

    /// Heading around the vertical axis, whichever way rotation is stored.
    public var yaw: Double {
        get { hasEulerRotation ? eulerRotation.y : number("rotation") }
        set {
            if hasEulerRotation { var r = eulerRotation; r.y = newValue; eulerRotation = r }
            else { set("rotation", newValue) }
        }
    }

    public var tilt: Double { get { number("tilt") } set { set("tilt", newValue) } }
    public var roll: Double { get { number("roll") } set { set("roll", newValue) } }

    /// World orientation, following each type's desktop convention.
    public var orientation: simd_quatf {
        switch type {
        case .camera, .light:
            // three.js: rotation.y = yaw, then rotateX(tilt), rotateZ(roll)
            return Euler.quat(y: yaw) * Euler.quat(x: tilt) * Euler.quat(z: roll)
        case .character, .volume:
            return Euler.quat(y: yaw)
        default:
            return Euler.xyz(eulerRotation)
        }
    }

    // MARK: sizes

    public var width: Double { get { number("width", 1) } set { set("width", newValue) } }
    public var height: Double { get { number("height", 1) } set { set("height", newValue) } }
    public var depth: Double { get { number("depth", 1) } set { set("depth", newValue) } }

    public var model: String { get { string("model") ?? "box" } set { set("model", newValue) } }
    public var tintColor: String { get { string("tintColor") ?? "#000000" } set { set("tintColor", newValue) } }

    // MARK: camera

    /// Vertical field of view in degrees.
    public var fov: Double { get { number("fov", 22.25) } set { set("fov", newValue) } }

    // MARK: character

    public var headScale: Double { get { number("headScale", 1) } set { set("headScale", newValue) } }

    public var morphTargets: [String: Double] {
        get {
            var out: [String: Double] = [:]
            for (k, v) in raw["morphTargets"]?.objectValue?.pairs ?? [] { out[k] = v.numberValue ?? 0 }
            return out
        }
        set {
            let keys = ["mesomorphic", "ectomorphic", "endomorphic"] + newValue.keys.sorted().filter { !["mesomorphic", "ectomorphic", "endomorphic"].contains($0) }
            raw["morphTargets"] = .object(JSONObject(keys.compactMap { k in newValue[k].map { (k, .number($0)) } }))
        }
    }

    /// Bone name → local XYZ Euler rotation (radians). Bones not listed keep their rest pose.
    public var skeleton: [String: SIMD3<Double>] {
        get { Self.bones(raw["skeleton"]) }
        set { raw["skeleton"] = Self.bonesJSON(newValue) }
    }

    public var handSkeleton: [String: SIMD3<Double>] {
        get { Self.bones(raw["handSkeleton"]) }
        set { raw["handSkeleton"] = Self.bonesJSON(newValue) }
    }

    public var posePresetId: String? { get { string("posePresetId") } set { set("posePresetId", newValue) } }
    public var handPosePresetId: String? { get { string("handPosePresetId") } set { set("handPosePresetId", newValue) } }
    public var characterPresetId: String? { get { string("characterPresetId") } set { set("characterPresetId", newValue) } }
    public var emotionPresetId: String? { get { string("emotionPresetId") } set { set("emotionPresetId", newValue) } }

    static func bones(_ value: JSONValue?) -> [String: SIMD3<Double>] {
        var out: [String: SIMD3<Double>] = [:]
        for (name, v) in value?.objectValue?.pairs ?? [] {
            guard let r = v.objectValue?["rotation"]?.objectValue else { continue }
            out[name] = SIMD3(r["x"]?.numberValue ?? 0, r["y"]?.numberValue ?? 0, r["z"]?.numberValue ?? 0)
        }
        return out
    }

    static func bonesJSON(_ bones: [String: SIMD3<Double>]) -> JSONValue {
        .object(JSONObject(bones.keys.sorted().map { name in
            let r = bones[name]!
            return (name, .object(JSONObject([("rotation", .object(JSONObject([
                ("x", .number(r.x)), ("y", .number(r.y)), ("z", .number(r.z)),
            ])))])))
        }))
    }

    // MARK: light

    public var intensity: Double { get { number("intensity", 0.8) } set { set("intensity", newValue) } }
    /// Spot cone angle (radians).
    public var angle: Double { get { number("angle", 1.04) } set { set("angle", newValue) } }
    public var distance: Double { get { number("distance", 5) } set { set("distance", newValue) } }
    public var penumbra: Double { get { number("penumbra", 1) } set { set("penumbra", newValue) } }
    public var decay: Double { get { number("decay", 1) } set { set("decay", newValue) } }

    // MARK: image / volume

    public var opacity: Double { get { number("opacity", 1) } set { set("opacity", newValue) } }
    public var visibleToCam: Bool { get { bool("visibleToCam", true) } set { set("visibleToCam", newValue) } }
    public var imageAttachmentIds: [String] { get { strings("imageAttachmentIds") } set { set("imageAttachmentIds", newValue) } }
    public var volumeImageAttachmentIds: [String] { get { strings("volumeImageAttachmentIds") } set { set("volumeImageAttachmentIds", newValue) } }
    public var numberOfLayers: Int { get { Int(number("numberOfLayers", 4)) } set { set("numberOfLayers", Double(newValue)) } }
    public var distanceBetweenLayers: Double { get { number("distanceBetweenLayers", 1.5) } set { set("distanceBetweenLayers", newValue) } }
    /// Volume colour, stored as a 24-bit integer.
    public var color: Int { get { Int(number("color", 0x777777)) } set { set("color", Double(newValue)) } }

    // MARK: attachable

    public var attachToId: String? { get { string("attachToId") } set { set("attachToId", newValue) } }
    public var bindBone: String? { get { string("bindBone") } set { set("bindBone", newValue) } }
    public var size: Double { get { number("size", 1) } set { set("size", newValue) } }
}

/// `board.sg.data.world`.
public struct SGWorld: Hashable, Sendable {
    public var raw: JSONObject
    public init(raw: JSONObject) { self.raw = raw }

    private func sub(_ key: String) -> JSONObject { raw[key]?.objectValue ?? JSONObject() }
    private mutating func setSub(_ key: String, _ field: String, _ value: JSONValue) {
        var o = sub(key); o[field] = value; raw[key] = .object(o)
    }

    public var ground: Bool { get { raw["ground"]?.boolValue ?? true } set { raw["ground"] = .bool(newValue) } }
    public var backgroundColor: Int { get { Int(raw["backgroundColor"]?.numberValue ?? 0xE5E5E5) } set { raw["backgroundColor"] = .number(Double(newValue)) } }

    public var roomVisible: Bool { get { sub("room")["visible"]?.boolValue ?? false } set { setSub("room", "visible", .bool(newValue)) } }
    public var roomWidth: Double { get { sub("room")["width"]?.numberValue ?? 10 } set { setSub("room", "width", .number(newValue)) } }
    public var roomLength: Double { get { sub("room")["length"]?.numberValue ?? 10 } set { setSub("room", "length", .number(newValue)) } }
    public var roomHeight: Double { get { sub("room")["height"]?.numberValue ?? 3 } set { setSub("room", "height", .number(newValue)) } }

    public var ambientIntensity: Double { get { sub("ambient")["intensity"]?.numberValue ?? 0.5 } set { setSub("ambient", "intensity", .number(newValue)) } }
    public var directionalIntensity: Double { get { sub("directional")["intensity"]?.numberValue ?? 0.5 } set { setSub("directional", "intensity", .number(newValue)) } }
    public var directionalRotation: Double { get { sub("directional")["rotation"]?.numberValue ?? -0.9 } set { setSub("directional", "rotation", .number(newValue)) } }
    public var directionalTilt: Double { get { sub("directional")["tilt"]?.numberValue ?? 0.75 } set { setSub("directional", "tilt", .number(newValue)) } }

    public var fogVisible: Bool { get { sub("fog")["visible"]?.boolValue ?? true } set { setSub("fog", "visible", .bool(newValue)) } }
    public var fogFar: Double { get { sub("fog")["far"]?.numberValue ?? 40 } set { setSub("fog", "far", .number(newValue)) } }

    public var environmentFile: String? {
        get { sub("environment")["file"]?.stringValue }
        set { setSub("environment", "file", newValue.map { .string($0) } ?? .null) }
    }
    public var environmentVisible: Bool { get { sub("environment")["visible"]?.boolValue ?? true } set { setSub("environment", "visible", .bool(newValue)) } }
    public var environmentScale: Double { get { sub("environment")["scale"]?.numberValue ?? 1 } set { setSub("environment", "scale", .number(newValue)) } }
    public var environmentRotation: Double { get { sub("environment")["rotation"]?.numberValue ?? 0 } set { setSub("environment", "rotation", .number(newValue)) } }
    public var environmentPosition: SIMD3<Double> {
        get { let e = sub("environment"); return SIMD3(e["x"]?.numberValue ?? 0, e["y"]?.numberValue ?? 0, e["z"]?.numberValue ?? 0) }
        set { setSub("environment", "x", .number(newValue.x)); setSub("environment", "y", .number(newValue.y)); setSub("environment", "z", .number(newValue.z)) }
    }
    public var environmentGrayscale: Bool { get { sub("environment")["grayscale"]?.boolValue ?? true } set { setSub("environment", "grayscale", .bool(newValue)) } }

    public var shadingMode: SGShading {
        get { SGShading(rawValue: raw["shadingMode"]?.stringValue ?? "") ?? .outline }
        set { raw["shadingMode"] = .string(newValue.rawValue) }
    }
}

public enum SGShading: String, Sendable, CaseIterable, Hashable {
    case outline = "Outline", wireframe = "Wireframe", flat = "Flat", depth = "Depth"
}

/// `board.sg.data`: the whole Shot Generator scene of a board.
public struct SGScene: Hashable, Sendable {
    public var world: SGWorld
    /// Insertion order is kept so the outliner and the JSON stay stable.
    public var order: [String]
    public var objects: [String: SGObject]
    public var activeCamera: String
    /// Other keys under `data` (kept as-is).
    public var extra: JSONObject

    public init(world: SGWorld, objects: [SGObject], activeCamera: String, extra: JSONObject = JSONObject()) {
        self.world = world
        self.order = objects.map(\.id)
        self.objects = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.activeCamera = activeCamera
        self.extra = extra
    }

    public var all: [SGObject] { order.compactMap { objects[$0] } }
    public subscript(id: String) -> SGObject? {
        get { objects[id] }
        set {
            if let newValue {
                if objects[id] == nil { order.append(id) }
                objects[id] = newValue
            } else {
                objects[id] = nil
                order.removeAll { $0 == id }
            }
        }
    }

    public var cameras: [SGObject] { all.filter { $0.type == .camera } }
    public var characters: [SGObject] { all.filter { $0.type == .character } }

    public init(data: JSONObject) {
        world = SGWorld(raw: data["world"]?.objectValue ?? SGScene.defaultWorld)
        var objs: [SGObject] = []
        for (_, v) in data["sceneObjects"]?.objectValue?.pairs ?? [] {
            if let o = v.objectValue { objs.append(SGObject(raw: o)) }
        }
        order = objs.map(\.id)
        objects = Dictionary(objs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        activeCamera = data["activeCamera"]?.stringValue ?? objs.first(where: { $0.type == .camera })?.id ?? ""
        var rest = data
        rest["world"] = nil; rest["sceneObjects"] = nil; rest["activeCamera"] = nil
        extra = rest
        if cameras.isEmpty {
            let cam = SGScene.makeCamera()
            self[cam.id] = cam
            activeCamera = cam.id
        }
    }

    public var data: JSONObject {
        var o = JSONObject([
            ("world", .object(world.raw)),
            ("sceneObjects", .object(JSONObject(all.map { ($0.id, .object($0.raw)) }))),
            ("activeCamera", .string(activeCamera)),
        ])
        for (k, v) in extra.pairs where o[k] == nil { o[k] = v }
        return o
    }

    // MARK: defaults (mirroring the desktop's initialScene / scene-object-creators)

    public static var defaultWorld: JSONObject {
        let json = """
        {"ground":true,"backgroundColor":15066597,"room":{"visible":false,"width":10,"length":10,"height":3},
         "environment":{"x":0,"y":0,"z":0,"rotation":0,"scale":1,"visible":true,"grayscale":true},
         "ambient":{"intensity":0.5},"directional":{"intensity":0.5,"rotation":-0.9,"tilt":0.75},
         "fog":{"visible":true,"far":40},"shadingMode":"Outline"}
        """
        return (try? JSON.parse(Data(json.utf8)).objectValue) ?? JSONObject()
    }

    public static func empty() -> SGScene {
        let cam = makeCamera()
        return SGScene(world: SGWorld(raw: defaultWorld), objects: [cam], activeCamera: cam.id)
    }

    public static func newID() -> String { UUID().uuidString }

    public static func makeCamera(id: String = newID(), x: Double = 0, y: Double = 6, z: Double = 1, yaw: Double = 0, fov: Double = 22.25) -> SGObject {
        SGObject(raw: JSONObject([
            ("id", .string(id)), ("type", .string("camera")), ("fov", .number(fov)),
            ("x", .number(x)), ("y", .number(y)), ("z", .number(z)),
            ("rotation", .number(yaw)), ("tilt", .number(0)), ("roll", .number(0)),
        ]))
    }

    public static func makeObject(id: String = newID(), model: String, x: Double, y: Double, z: Double = 0, yaw: Double = 0, size: Double = 1) -> SGObject {
        var o = SGObject(raw: JSONObject([
            ("id", .string(id)), ("type", .string("object")), ("model", .string(model)),
            ("tintColor", .string("#000000")),
            ("width", .number(size)), ("height", .number(size)), ("depth", .number(size)),
            ("x", .number(x)), ("y", .number(y)), ("z", .number(z)),
            ("visible", .bool(true)),
        ]))
        o.eulerRotation = SIMD3(0, yaw, 0)
        return o
    }

    public static func makeCharacter(id: String = newID(), model: String = "adult-male", height: Double = 1.8, x: Double, y: Double, yaw: Double = 0, skeleton: [String: SIMD3<Double>] = [:], posePresetId: String? = nil) -> SGObject {
        var o = SGObject(raw: JSONObject([
            ("id", .string(id)), ("type", .string("character")),
            ("height", .number(height)), ("model", .string(model)),
            ("x", .number(x)), ("y", .number(y)), ("z", .number(0)), ("rotation", .number(yaw)),
            ("headScale", .number(1)), ("tintColor", .string("#000000")),
            ("visible", .bool(true)),
        ]))
        o.morphTargets = ["mesomorphic": 0, "ectomorphic": 0, "endomorphic": 0]
        o.skeleton = skeleton
        o.posePresetId = posePresetId
        return o
    }

    public static func makeLight(id: String = newID(), x: Double, y: Double, yaw: Double = 0) -> SGObject {
        SGObject(raw: JSONObject([
            ("id", .string(id)), ("type", .string("light")),
            ("x", .number(x)), ("y", .number(y)), ("z", .number(2)),
            ("rotation", .number(yaw)), ("tilt", .number(0)), ("roll", .number(0)),
            ("intensity", .number(0.8)), ("visible", .bool(true)),
            ("angle", .number(1.04)), ("distance", .number(5)), ("penumbra", .number(1)), ("decay", .number(1)),
        ]))
    }

    public static func makeVolume(id: String = newID(), x: Double, y: Double, yaw: Double = 0) -> SGObject {
        var o = SGObject(raw: JSONObject([
            ("id", .string(id)), ("type", .string("volume")),
            ("x", .number(x)), ("y", .number(y)), ("z", .number(0)),
            ("width", .number(5)), ("height", .number(5)), ("depth", .number(5)),
            ("rotation", .number(yaw)), ("visible", .bool(true)), ("opacity", .number(0.3)),
            ("color", .number(Double(0x777777))), ("numberOfLayers", .number(4)), ("distanceBetweenLayers", .number(1.5)),
        ]))
        o.volumeImageAttachmentIds = ["rain2", "rain1"]
        return o
    }

    public static func makeImage(id: String = newID(), path: String, x: Double, y: Double, yaw: Double = 0) -> SGObject {
        var o = SGObject(raw: JSONObject([
            ("id", .string(id)), ("type", .string("image")), ("tintColor", .string("#000000")),
            ("height", .number(1)), ("x", .number(x)), ("y", .number(y)), ("z", .number(1)),
            ("visible", .bool(true)), ("opacity", .number(1)), ("visibleToCam", .bool(true)),
        ]))
        o.eulerRotation = SIMD3(0, yaw, 0)
        o.imageAttachmentIds = [path]
        return o
    }

    public static func makeAttachable(id: String = newID(), model: String, to character: String, bone: String, offset: SIMD3<Double>, rotation: SIMD3<Double>) -> SGObject {
        var o = SGObject(raw: JSONObject([
            ("id", .string(id)), ("type", .string("attachable")), ("model", .string(model)),
            ("attachToId", .string(character)), ("bindBone", .string(bone)),
            ("x", .number(offset.x)), ("y", .number(offset.y)), ("z", .number(offset.z)),
            ("size", .number(1)), ("visible", .bool(true)),
        ]))
        o.eulerRotation = rotation
        return o
    }
}

/// three.js Euler helpers.
public enum Euler {
    public static func quat(x: Double) -> simd_quatf { simd_quatf(angle: Float(x), axis: [1, 0, 0]) }
    public static func quat(y: Double) -> simd_quatf { simd_quatf(angle: Float(y), axis: [0, 1, 0]) }
    public static func quat(z: Double) -> simd_quatf { simd_quatf(angle: Float(z), axis: [0, 0, 1]) }

    /// three.js order 'XYZ': q = qx · qy · qz.
    public static func xyz(_ e: SIMD3<Double>) -> simd_quatf { quat(x: e.x) * quat(y: e.y) * quat(z: e.z) }

    /// Inverse of `xyz` (three.js `Euler.setFromRotationMatrix`, order XYZ).
    public static func xyz(from q: simd_quatf) -> SIMD3<Double> {
        let m = simd_float3x3(q)
        // three.js reads te[] column-major: m11 = m[0][0], m12 = m[1][0], m13 = m[2][0] ...
        let m11 = m[0][0], m12 = m[1][0], m13 = m[2][0]
        let m22 = m[1][1], m23 = m[2][1], m32 = m[1][2], m33 = m[2][2]
        let y = asin(max(-1, min(1, m13)))
        let x: Float, z: Float
        if abs(m13) < 0.9999999 {
            x = atan2(-m23, m33); z = atan2(-m12, m11)
        } else {
            x = atan2(m32, m22); z = 0
        }
        return SIMD3(Double(x), Double(y), Double(z))
    }

    /// three.js order 'YXZ' (used for cameras and lights): returns (yaw, tilt, roll).
    public static func yxz(from q: simd_quatf) -> (yaw: Double, tilt: Double, roll: Double) {
        let m = simd_float3x3(q)
        let m11 = m[0][0], m12 = m[1][0], m13 = m[2][0]
        let m21 = m[0][1], m22 = m[1][1], m23 = m[2][1], m33 = m[2][2]
        _ = m12
        let x = asin(-max(-1, min(1, m23)))
        let y: Float, z: Float
        if abs(m23) < 0.9999999 {
            y = atan2(m13, m33); z = atan2(m21, m22)
        } else {
            y = atan2(-m[0][2], m11); z = 0
        }
        return (Double(y), Double(x), Double(z))
    }
}
